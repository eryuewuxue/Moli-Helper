// ignore_for_file: invalid_assignment, throw_of_invalid_type, argument_type_not_assignable
/*
 * @Description: wrapper
 * @Author: ekibun
 * @Date: 2020-09-19 22:07:47
 * @LastEditors: ekibun
 * @LastEditTime: 2020-12-02 11:14:03
 */
part of './quickjs_runtime2.dart';

/// 安全读对象字符串字段：getter 抛错时清掉新设的待处理异常并
/// 返回 null，不让毒 getter 把原始异常解析打崩（batch123）。
String? _safeStringField(
  Pointer<JSContext> ctx,
  Pointer<JSValue> obj,
  String name,
) {
  final prop = _jsGetPropertyValue(ctx, obj, name);
  try {
    if (jsIsException(prop) != 0) {
      jsClearPendingException(ctx);
      return null;
    }
    if (jsValueGetTag(prop) != JSTag.STRING) return null;
    return jsTryToCString(ctx, prop);
  } finally {
    jsFreeValue(ctx, prop);
  }
}

/// 安全把 JS Error 转 JSError：只读 name/message/stack 数据字段，
/// 不走 JS_ToCString（它调用 Error.prototype.toString，message
/// getter 抛错/栈溢出/OOM 时返回 NULL，旧实现就此报出
/// 「JSValue cannot convert to string」假异常且毒化 ctx，
/// batch123）。
JSError _safeJSError(Pointer<JSContext> ctx, Pointer<JSValue> val) {
  final name = _safeStringField(ctx, val, 'name');
  final message = _safeStringField(ctx, val, 'message');
  final stack = _safeStringField(ctx, val, 'stack');
  final text = (message != null && message.isNotEmpty)
      ? ((name != null && name.isNotEmpty && name != 'Error')
            ? '$name: $message'
            : message)
      : ((name != null && name.isNotEmpty)
            ? name
            : (jsTryToCString(ctx, val) ?? 'JS 异常（无法读取错误信息）'));
  return JSError(text, stack ?? '');
}

dynamic _parseJSException(Pointer<JSContext> ctx, [Pointer<JSValue>? perr]) {
  final e = perr ?? jsGetException(ctx);
  var err;
  try {
    final tag = jsValueGetTag(e);
    if (tag == JSTag.OBJECT && jsIsError(ctx, e) != 0) {
      err = _safeJSError(ctx, e);
    } else if (tag == JSTag.STRING) {
      err = JSError(jsTryToCString(ctx, e) ?? 'JS 异常（无法读取错误信息）', '');
    } else if (tag == JSTag.OBJECT) {
      // 非 Error 对象：优先读 message 字段，不调用用户 toString。
      final message = _safeStringField(ctx, e, 'message');
      err = JSError(
        (message != null && message.isNotEmpty)
            ? message
            : 'JS 异常（扩展抛出了非 Error 对象）',
        '',
      );
    } else {
      // Symbol/BigInt/undefined 等：描述类型，不冒充解析失败。
      final dart = _jsToDart(ctx, e);
      err = JSError(
        dart == null
            ? 'JS 异常（扩展抛出了 ${tag == JSTag.SYMBOL ? 'Symbol' : '空值'}）'
            : '$dart',
        '',
      );
    }
  } catch (exception) {
    jsClearPendingException(ctx);
    err = JSError('JS 异常（无法读取错误信息）', '');
  }
  if (perr == null) jsFreeValue(ctx, e);
  return err;
}

void _definePropertyValue(
  Pointer<JSContext> ctx,
  Pointer<JSValue> obj,
  dynamic key,
  dynamic val, {
  Map<dynamic, Pointer<JSValue>>? cache,
}) {
  final jsAtomVal = _dartToJs(ctx, key, cache: cache);
  final jsAtom = jsValueToAtom(ctx, jsAtomVal);
  jsDefinePropertyValue(
    ctx,
    obj,
    jsAtom,
    _dartToJs(ctx, val, cache: cache),
    JSProp.C_W_E,
  );
  jsFreeAtom(ctx, jsAtom);
  jsFreeValue(ctx, jsAtomVal);
}

Pointer<JSValue> _jsGetPropertyValue(
  Pointer<JSContext> ctx,
  Pointer<JSValue> obj,
  dynamic key, {
  Map<dynamic, Pointer<JSValue>>? cache,
}) {
  final jsAtomVal = _dartToJs(ctx, key, cache: cache);
  final jsAtom = jsValueToAtom(ctx, jsAtomVal);
  final jsProp = jsGetProperty(ctx, obj, jsAtom);
  jsFreeAtom(ctx, jsAtom);
  jsFreeValue(ctx, jsAtomVal);
  return jsProp;
}

Pointer<JSValue> _dartToJs(Pointer<JSContext> ctx, dynamic val,
    {Map<dynamic, Pointer<JSValue>>? cache}) {
  if (val == null) return jsUNDEFINED();
  if (val is Error) return _dartToJs(ctx, JSError(val, val.stackTrace));
  if (val is Exception) return _dartToJs(ctx, JSError(val));
  if (val is JSError) {
    final ret = jsNewError(ctx);
    _definePropertyValue(ctx, ret, "name", "");
    _definePropertyValue(ctx, ret, "message", val.message);
    _definePropertyValue(ctx, ret, "stack", val.stack);
    return ret;
  }
  if (val is _JSObject) return jsDupValue(ctx, val._val!);
  if (val is Future) {
    final resolvingFunc = malloc<Uint8>(sizeOfJSValue * 2).cast<JSValue>();
    final resolvingFunc2 =
        Pointer<JSValue>.fromAddress(resolvingFunc.address + sizeOfJSValue);
    final ret = jsNewPromiseCapability(ctx, resolvingFunc);
    final _JSFunction res = _jsToDart(ctx, resolvingFunc);
    final _JSFunction rej = _jsToDart(ctx, resolvingFunc2);
    jsFreeValue(ctx, resolvingFunc, free: false);
    jsFreeValue(ctx, resolvingFunc2, free: false);
    malloc.free(resolvingFunc);
    final refRes = _DartObject(ctx, res);
    final refRej = _DartObject(ctx, rej);
    res.free();
    rej.free();
    val.then((value) {
      res.invoke([value]);
    }, onError: (e) {
      rej.invoke([e]);
    }).whenComplete(() {
      refRes.free();
      refRej.free();
    });
    return ret;
  }
  if (cache == null) cache = Map();
  if (val is bool) return jsNewBool(ctx, val ? 1 : 0);
  if (val is int) return jsNewInt64(ctx, val);
  if (val is double) return jsNewFloat64(ctx, val);
  if (val is String) return jsNewString(ctx, val);
  if (val is Uint8List) {
    final ptr = malloc<Uint8>(val.length);
    final byteList = ptr.asTypedList(val.length);
    byteList.setAll(0, val);
    final ret = jsNewArrayBufferCopy(ctx, ptr, val.length);
    malloc.free(ptr);
    return ret;
  }
  if (cache.containsKey(val)) {
    return jsDupValue(ctx, cache[val]!);
  }
  if (val is List) {
    final ret = jsNewArray(ctx);
    cache[val] = ret;
    for (int i = 0; i < val.length; ++i) {
      _definePropertyValue(ctx, ret, i, val[i], cache: cache);
    }
    return ret;
  }
  if (val is Map) {
    final ret = jsNewObject(ctx);
    cache[val] = ret;
    for (MapEntry<dynamic, dynamic> entry in val.entries) {
      _definePropertyValue(ctx, ret, entry.key, entry.value, cache: cache);
    }
    return ret;
  }
  // wrap Function to JSInvokable
  final valWrap = JSInvokable._wrap(val);
  final dartObjectClassId =
      runtimeOpaques[jsGetRuntime(ctx)]?.dartObjectClassId ?? 0;
  if (dartObjectClassId == 0) return jsUNDEFINED();
  final dartObject = jsNewObjectClass(
    ctx,
    dartObjectClassId,
    identityHashCode(_DartObject(ctx, valWrap)),
  );
  if (valWrap is JSInvokable) {
    final ret = jsNewCFunction(ctx, dartObject);
    jsFreeValue(ctx, dartObject);
    return ret;
  }
  return dartObject;
}

dynamic _jsToDart(Pointer<JSContext> ctx, Pointer<JSValue> val,
    {Map<int, dynamic>? cache}) {
  if (cache == null) cache = Map();
  final tag = jsValueGetTag(val);
  if (jsTagIsFloat64(tag) != 0) {
    return jsToFloat64(ctx, val);
  }
  switch (tag) {
    case JSTag.BOOL:
      return jsToBool(ctx, val) != 0;
    case JSTag.INT:
      return jsToInt64(ctx, val);
    case JSTag.STRING:
      return jsToCString(ctx, val);
    case JSTag.OBJECT:
      final rt = jsGetRuntime(ctx);
      final dartObjectClassId = runtimeOpaques[rt]?.dartObjectClassId;
      if (dartObjectClassId != null) {
        final dartObject = _DartObject.fromAddress(
            rt, jsGetObjectOpaque(val, dartObjectClassId));
        if (dartObject != null) return dartObject._obj;
      }
      final psize = malloc<IntPtr>();
      final buf = jsGetArrayBuffer(ctx, psize, val);
      final size = psize.value;
      malloc.free(psize);
      if (buf.address != 0) {
        return Uint8List.fromList(buf.asTypedList(size));
      }
      final valptr = jsValueGetPtr(val);
      if (cache.containsKey(valptr)) {
        return cache[valptr];
      }
      if (jsIsFunction(ctx, val) != 0) {
        return _JSFunction(ctx, val);
      } else if (jsIsError(ctx, val) != 0) {
        return _safeJSError(ctx, val);
      } else if (jsIsPromise(ctx, val) != 0) {
        final jsPromiseThen = _jsGetPropertyValue(ctx, val, 'then');
        final _JSFunction promiseThen =
            _jsToDart(ctx, jsPromiseThen, cache: cache);
        jsFreeValue(ctx, jsPromiseThen);
        final completer = Completer();
        completer.future.catchError((e) {});
        final jsPromise = _JSObject(ctx, val);
        final jsRet = promiseThen._invoke([
          (v) {
            JSRef.dupRecursive(v);
            if (!completer.isCompleted) completer.complete(v);
          },
          (e) {
            JSRef.dupRecursive(e);
            if (!completer.isCompleted) completer.completeError(e);
          },
        ], jsPromise);
        jsPromise.free();
        promiseThen.free();
        final isException = jsIsException(jsRet) != 0;
        jsFreeValue(ctx, jsRet);
        if (isException) throw _parseJSException(ctx);
        return completer.future;
      } else if (jsIsArray(ctx, val) != 0) {
        final jslength = _jsGetPropertyValue(ctx, val, 'length');
        final length = jsToInt64(ctx, jslength);
        final ret = [];
        cache[valptr] = ret;
        for (var i = 0; i < length; ++i) {
          final jsProp = _jsGetPropertyValue(ctx, val, i);
          ret.add(_jsToDart(ctx, jsProp, cache: cache));
          jsFreeValue(ctx, jsProp);
        }
        return ret;
      } else {
        final ptab = malloc<Pointer<JSPropertyEnum>>();
        final plen = malloc<Uint32>();
        if (jsGetOwnPropertyNames(ctx, ptab, plen, val, -1) != 0) {
          malloc.free(plen);
          malloc.free(ptab);
          return null;
        }
        final len = plen.value;
        malloc.free(plen);
        final ret = Map();
        cache[valptr] = ret;
        for (var i = 0; i < len; ++i) {
          final jsAtom = jsPropertyEnumGetAtom(ptab.value, i);
          final jsAtomValue = jsAtomToValue(ctx, jsAtom);
          final jsProp = jsGetProperty(ctx, val, jsAtom);
          ret[_jsToDart(ctx, jsAtomValue, cache: cache)] =
              _jsToDart(ctx, jsProp, cache: cache);
          jsFreeValue(ctx, jsAtomValue);
          jsFreeValue(ctx, jsProp);
          jsFreeAtom(ctx, jsAtom);
        }
        jsFree(ctx, ptab.value);
        malloc.free(ptab);
        return ret;
      }
    default:
  }
  return null;
}
