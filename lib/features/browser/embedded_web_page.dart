import 'dart:async' show Timer, unawaited;
import 'dart:convert' show jsonDecode, jsonEncode;

import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../widgets/moli_spinner.dart';
import 'browser_url.dart';

/// 抽屉内嵌网页（batch177）：段评/短评页在阅读器抽屉里打开，
/// 不跳整页浏览器。带扩展登录 Cookie，外部 scheme 不放行。
/// 平台 WebView 不可用（云端测试）时显示地址占位，不崩。
class EmbeddedWebPage extends StatefulWidget {
  const EmbeddedWebPage({
    super.key,
    this.url,
    this.cookies,
    this.html,
    this.onBridge,
    this.onPlusBridgeRequest,
    this.onBridgeRequest,
    this.onConsole,
    this.onDynamicImages,
    this.imageSrcReplacements = const {},
    this.spinnerOffsetY = 0,
  });

  /// 加载圈纵向偏移（batch223）：扩展+网页在避开悬浮头
  /// 的区域里渲染，其中心比整屏中心低半个顶部留白；
  /// 调用方传负偏移把圈拉回整屏中心，与页面出来前
  /// 软件那圈同位置，接力不往下跳。

  /// 网页图懒加载（batch201）：原 src -> 已取图/解密的 data URI。
  /// 页面先渲染，图片逐张就绪后 JS 换 src，不整页重载、不丢
  /// 滚动位置。扩展+加密图（声明 imageDecrypt）走这条。
  final Map<String, String> imageSrcReplacements;

  /// 网页地址；与 [html] 二选一。
  final String? url;
  final String? cookies;

  /// 扩展自己控制的 HTML 内容（抽屉容器只负责渲染）。
  final String? html;

  /// 网页内 `moli://` 链接的回调（扩展+自有网页点条目/搜索/页签
  /// 回软件处理，不真的导航）。未传时 moli:// 一律拦截不放行。
  final void Function(Uri uri)? onBridge;

  /// MoliPlusBridge（batch231）：非空才给网页注入
  /// `window.MoliPlusBridge.request({...})` Promise 桥，
  /// 筛选/搜索/加载更多局部 append/replace 不整页重载。
  /// 只扩展+自有网页传；段评抽屉/普通网页不传、无此桥。
  final Future<Map<String, dynamic>> Function(Map<String, dynamic> request)?
  onPlusBridgeRequest;

  /// 普通扩展 HTML 区域桥（batch252）：与扩展+同通道，
  /// 网页侧 `window.MoliBridge.request({action,...})`，
  /// MoliPlusBridge 为兼容别名。非空才注入。
  final Future<Map<String, dynamic>> Function(Map<String, dynamic> request)?
  onBridgeRequest;

  /// 网页 console 回传（batch253）：console.log/info/warn/
  /// error/debug 与 window error/unhandledrejection 转给
  /// 宿主进扩展调试日志。非空才注入包装。
  final void Function(String level, String message)? onConsole;

  /// 动态图片发现（batch253）：MutationObserver 盯 img
  /// 新增/src 变化（含 {data} 后网页 JS 自己渲染、动态
  /// 创建的 img），新 http(s) src 批量回调宿主取图+解密
  /// 后经 imageSrcReplacements 换 src。非空才注入观察。
  final void Function(List<String> urls)? onDynamicImages;
  final double spinnerOffsetY;

  @override
  State<EmbeddedWebPage> createState() => EmbeddedWebPageState();
}

class EmbeddedWebPageState extends State<EmbeddedWebPage> {
  WebViewController? _controller;
  bool _loading = true;
  String? _error;

  /// batch207 掉帧修复：换图只发增量。旧实现每张图就绪都把
  /// 全部已就绪 data URI 重新 JSON 编码经平台通道发一遍，
  /// 60 张图总流量 O(n²)（平均 100KB/张约 240MB 脚本），
  /// WebView 每收一遍还要全页 querySelectorAll 重排——滚动
  /// 中图片陆续就绪时逐帧掉帧。现只发未应用的条目，分片
  /// 串行发送；页面未 finished 前只排队不标记已应用（DOM
  /// 会被 loadHtmlString 换掉，提前标记会漏换图）。
  final _appliedSrcs = <String>{};
  bool _pageReady = false;
  bool _applying = false;
  int _pageGen = 0;

  /// batch218：页面已渲染但加载圈一直转的兜底。扩展+网页
  /// 里图片直连慢/挂死的图床时，Android WebView 的
  /// onPageFinished 会等子资源迟迟不回调（内容早已可见），
  /// 旧实现加载圈只靠它收起、换图与下拉脚本也只靠它
  /// 放行，于是圈一直转、图不换。现进度到 80 先收圈，
  /// 加载后 4 秒仍无 finished 按已就绪处理（收圈+换图），页面在底下继续加载不受影响。
  Timer? _readyFallback;

  @override
  void initState() {
    super.initState();
    final uri = widget.url == null ? null : Uri.tryParse(widget.url!);
    if (widget.html == null &&
        (uri == null || !MoliBrowserUrl.isLoadable(uri))) {
      _error = '网址无效：${widget.url}';
      _loading = false;
      return;
    }
    try {
      _controller = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..setNavigationDelegate(
          NavigationDelegate(
            onProgress: (progress) {
              // 内容已基本渲染先收圈，不等挂死的子资源。
              if (mounted &&
                  _loading &&
                  embeddedProgressHidesSpinner(progress)) {
                setState(() => _loading = false);
              }
            },
            onPageFinished: (_) => _markPageReady(_pageGen),
            onWebResourceError: (error) {
              if (!mounted || error.isForMainFrame == false) return;
              setState(() {
                _loading = false;
                _error = error.description;
              });
            },
            onNavigationRequest: (request) {
              final target = Uri.tryParse(request.url);
              if (target != null && target.scheme == 'moli') {
                widget.onBridge?.call(target);
                return NavigationDecision.prevent;
              }
              return target != null && MoliBrowserUrl.isLoadable(target)
                  ? NavigationDecision.navigate
                  : NavigationDecision.prevent;
            },
          ),
        );
      if (widget.onPlusBridgeRequest != null ||
          widget.onBridgeRequest != null) {
        _controller!.addJavaScriptChannel(
          'MoliPlusBridge',
          onMessageReceived: (message) =>
              unawaited(_handlePlusBridge(message.message)),
        );
      }
      if (widget.onConsole != null) {
        _controller!.addJavaScriptChannel(
          'MoliConsole',
          onMessageReceived: (message) {
            final parsed = embeddedConsoleMessage(message.message);
            if (parsed != null) {
              widget.onConsole?.call(parsed.level, parsed.message);
            }
          },
        );
      }
      if (widget.onDynamicImages != null) {
        _controller!.addJavaScriptChannel(
          'MoliImageObserver',
          onMessageReceived: (message) {
            final urls = embeddedDynamicImageUrls(message.message);
            if (urls.isNotEmpty) widget.onDynamicImages?.call(urls);
          },
        );
      }
    } catch (_) {
      _controller = null;
      _loading = false;
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_load(uri));
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // batch276：WebView 默认白底，深色模式/网页未绘制前
    // 整块白闪；底色对齐页面 surface（同内置浏览器）。
    _controller?.setBackgroundColor(Theme.of(context).colorScheme.surface);
  }

  String _htmlForLoad(String html) {
    var out =
        widget.onPlusBridgeRequest == null && widget.onBridgeRequest == null
        ? html
        : embeddedPlusBridgeHtml(html);
    if (widget.onConsole != null || widget.onDynamicImages != null) {
      out = embeddedInjectScript(
        out,
        embeddedConsoleObserverScript(
          console: widget.onConsole != null,
          images: widget.onDynamicImages != null,
        ),
      );
    }
    return out;
  }

  /// 宿主事件推送（batch253）：MoliBridge.on(name, cb) 与
  /// CustomEvent(name) 同收，如 shelfChange 同步宝藏按钮。
  Future<void> dispatchBridgeEvent(
    String name,
    Map<String, dynamic> payload,
  ) async {
    final controller = _controller;
    if (controller == null || !_pageReady) return;
    try {
      await controller.runJavaScript(embeddedBridgeEventScript(name, payload));
    } catch (_) {}
  }

  /// MoliPlusBridge 请求（batch231）：校验后交扩展+处理，
  /// 结果经 Promise 回网页；ok=false 时网页侧 reject。
  Future<void> _handlePlusBridge(String message) async {
    final parsed = embeddedPlusBridgeRequest(message);
    final id = parsed?.id ?? '';
    Map<String, dynamic> payload;
    if (parsed == null) {
      payload = {'ok': false, 'error': 'MoliPlusBridge 请求无效'};
    } else {
      try {
        payload = await (widget.onPlusBridgeRequest ?? widget.onBridgeRequest)!(
          parsed.request,
        );
      } catch (e) {
        payload = {'ok': false, 'error': '$e'};
      }
      // 旧 postMessage(fn/args/reqId) 写法（batch232）：结果
      // 带回原 reqId，网页侧无 Promise 时走回调/事件派发。
      if (parsed.reqId != null) payload = {...payload, 'reqId': parsed.reqId};
    }
    if (!mounted || _controller == null || id.isEmpty) return;
    try {
      await _controller!.runJavaScript(
        embeddedPlusBridgeResolveScript(id, payload),
      );
    } catch (_) {
      // 页面已换掉时回调无处可去，丢弃。
    }
  }

  /// 局部片段插入（batch231）：append 追加到 target 末尾，
  /// replace 换 target 内容；不 loadHtmlString、不丢滚动
  /// 与输入状态。target 不存在返回 false（调用方不提交
  /// 页码/筛选状态）。片段里的图清掉已应用标记，换图
  /// 通道会对新节点重换（缓存命中直接换、未取的取完换）。
  Future<bool> applyPlusFragment({
    String? appendHtml,
    String? replaceHtml,
    required String target,
  }) async {
    final controller = _controller;
    if (controller == null || !_pageReady) return false;
    final fragment = appendHtml ?? replaceHtml ?? '';
    try {
      final raw = await controller.runJavaScriptReturningResult(
        embeddedPlusFragmentScript(
          appendHtml: appendHtml,
          replaceHtml: replaceHtml,
          target: target,
        ),
      );
      final ok = raw == true || raw == 'true' || raw == 1 || raw == '"true"';
      if (!ok) return false;
    } catch (_) {
      return false;
    }
    for (final url in embeddedFragmentImageUrls(fragment)) {
      _appliedSrcs.remove(url);
    }
    _applyImageReplacements();
    return true;
  }

  /// 页面就绪统一出口：finished 回调与超时兜底都走这里，
  /// 收圈、放行换图。重复调用无害。
  void _markPageReady(int gen) {
    if (gen != _pageGen) return;
    _readyFallback?.cancel();
    _readyFallback = null;
    _pageReady = true;
    if (mounted && _loading) setState(() => _loading = false);
    // URL 直载页没有 loadHtmlString 注入点，就绪后补注入
    // 桥/console/动态图观察（脚本自带防重复标记，HTML 页
    // 已注入时无副作用）。
    final controller = _controller;
    if (controller != null &&
        (widget.onConsole != null ||
            widget.onDynamicImages != null ||
            widget.onPlusBridgeRequest != null ||
            widget.onBridgeRequest != null)) {
      unawaited(() async {
        try {
          if (widget.onPlusBridgeRequest != null ||
              widget.onBridgeRequest != null) {
            await controller.runJavaScript(embeddedPlusBridgeScript());
          }
          if (widget.onConsole != null || widget.onDynamicImages != null) {
            await controller.runJavaScript(
              embeddedConsoleObserverScript(
                console: widget.onConsole != null,
                images: widget.onDynamicImages != null,
              ),
            );
          }
        } catch (_) {}
      }());
    }
    _applyImageReplacements();
  }

  void _armReadyFallback(int gen) {
    _readyFallback?.cancel();
    _readyFallback = Timer(embeddedReadyFallbackDelay, () {
      if (mounted) _markPageReady(gen);
    });
  }

  @override
  void dispose() {
    _readyFallback?.cancel();
    super.dispose();
  }

  @override
  void didUpdateWidget(EmbeddedWebPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.html != null && widget.html != oldWidget.html) {
      // html 变了整页重载（旧实现不重载会一直显示上一页）。
      _pageGen++;
      _pageReady = false;
      _loading = true;
      _appliedSrcs.clear();
      _armReadyFallback(_pageGen);
      unawaited(
        _controller
            ?.loadHtmlString(_htmlForLoad(widget.html!), baseUrl: widget.url)
            .catchError((_) {}),
      );
    } else if (widget.imageSrcReplacements != oldWidget.imageSrcReplacements) {
      _applyImageReplacements();
    }
  }

  void _applyImageReplacements() {
    if (!_pageReady || _applying || _controller == null) return;
    _applying = true;
    final gen = _pageGen;
    unawaited(() async {
      try {
        while (mounted && gen == _pageGen && _pageReady) {
          final delta = embeddedImageSwapDelta(
            _appliedSrcs,
            widget.imageSrcReplacements,
          );
          if (delta.isEmpty) break;
          // 分片串行：一片最多 6 张，避免单条脚本过大卡住
          // WebView 主线程一帧以上。
          final chunk = Map.fromEntries(delta.entries.take(6));
          await _controller!.runJavaScript(embeddedImageSwapScript(chunk));
          if (gen != _pageGen) break;
          _appliedSrcs.addAll(chunk.keys);
        }
      } catch (_) {
        // 换图失败保留原 src，下一批增量时重试未应用条目。
      } finally {
        _applying = false;
      }
    }());
  }

  Future<void> _load(Uri? uri) async {
    final raw = widget.cookies?.trim() ?? '';
    if (raw.isNotEmpty && uri != null && uri.host.isNotEmpty) {
      try {
        final manager = WebViewCookieManager();
        // 预置挂死不挡打开：3 秒上限，超时直接加载页面。
        await Future.wait([
          for (final part in raw.split(';'))
            if (part.trim().indexOf('=') > 0)
              manager.setCookie(
                WebViewCookie(
                  name: part
                      .trim()
                      .substring(0, part.trim().indexOf('='))
                      .trim(),
                  value: part
                      .trim()
                      .substring(part.trim().indexOf('=') + 1)
                      .trim(),
                  domain: uri.host,
                  path: '/',
                ),
              ),
        ]).timeout(const Duration(seconds: 3));
      } catch (_) {
        // Cookie 预置失败不挡打开，页面内可重新登录。
      }
    }
    if (!mounted) return;
    _armReadyFallback(_pageGen);
    if (widget.html != null) {
      await _controller?.loadHtmlString(
        _htmlForLoad(widget.html!),
        baseUrl: widget.url,
      );
    } else if (uri != null) {
      await _controller?.loadRequest(uri);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            _error!,
            style: TextStyle(color: scheme.onSurfaceVariant),
          ),
        ),
      );
    }
    final controller = _controller;
    if (controller == null) {
      // 云端无平台 WebView：占位显示地址，真机正常加载网页。
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            widget.url ?? '扩展抽屉内容',
            key: const ValueKey('embedded-web-placeholder'),
            style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
          ),
        ),
      );
    }
    return Stack(
      children: [
        WebViewWidget(controller: controller),
        if (_loading)
          Center(
            child: Transform.translate(
              offset: Offset(0, widget.spinnerOffsetY),
              child: const MoliSpinner(),
            ),
          ),
      ],
    );
  }
}

/// 加载后无 onPageFinished 的就绪兜底延时（batch218）。
const embeddedReadyFallbackDelay = Duration(seconds: 4);

/// 进度到此先收加载圈（内容已渲染，子资源可能挂死）。
bool embeddedProgressHidesSpinner(int progress) => progress >= 80;

/// 生成换图脚本：按原 src 找 img，换成已解密 data URI 并
/// 恢复显示（扩展页给未就绪图加了 onerror 隐藏）。纯函数，
/// 可单测。map 经 JSON 编码进脚本，不拼用户字符串。
String embeddedImageSwapScript(Map<String, String> replacements) {
  final encoded = jsonEncode(replacements);
  return '(function(){var m=$encoded;'
      'Object.keys(m).forEach(function(src){'
      'var sel=window.CSS&&CSS.escape?CSS.escape(src):null;'
      'var imgs=sel?document.querySelectorAll("img[src=\\""+sel+"\\"]")'
      ':document.querySelectorAll("img");'
      'imgs.forEach(function(im){'
      'if(im.getAttribute("src")===src){'
      'im.removeAttribute("onerror");'
      'im.style.opacity="1";im.src=m[src];}});});})();';
}

/// 未应用增量（batch207）：已换过的 src 不再重发。纯函数。
Map<String, String> embeddedImageSwapDelta(
  Set<String> appliedSrcs,
  Map<String, String> replacements,
) => {
  for (final e in replacements.entries)
    if (!appliedSrcs.contains(e.key)) e.key: e.value,
};

/// 脚本插入 HTML（batch253）：插 `</head>` 前保证页面脚本
/// 调用前就绪；无 head 插 `<body>` 后，再无放最前。
String embeddedInjectScript(String html, String js) {
  final script = '<script>$js</script>';
  final headEnd = RegExp(r'</head\s*>', caseSensitive: false).firstMatch(html);
  if (headEnd != null) {
    return html.replaceRange(headEnd.start, headEnd.start, script);
  }
  final bodyStart = RegExp(
    r'<body[^>]*>',
    caseSensitive: false,
  ).firstMatch(html);
  if (bodyStart != null) {
    return html.replaceRange(bodyStart.end, bodyStart.end, script);
  }
  return '$script$html';
}

/// MoliBridge/MoliPlusBridge 注入脚本（batch231，batch253
/// 增强）：原生通道只有 postMessage，包成 Promise 桥：
/// request(req, {timeout, signal}) 超时/AbortSignal 取消
/// （晚到响应吞掉不误派旧回调）；ready 握手 Promise；
/// on/off 宿主事件（如 shelfChange）；storage 持久存储
/// （宿主 ext_storage）；resolveImage(s) 动态图解析。
/// 软件注入全局：本地预览/旧版不存在，扩展须判空降级。
String embeddedPlusBridgeScript() =>
    '(function(){'
    'if(window.__moliPlusResolve)return;'
    'var raw=window.MoliPlusBridge;if(!raw||!raw.postMessage)return;'
    'var pending={},swallowed={},listeners={},seq=0;'
    'window.__moliPlusResolve=function(id,payload){'
    'if(swallowed[id]){delete swallowed[id];return;}'
    'var p=pending[id];'
    'if(!p){'
    'var rid=payload&&payload.reqId!==undefined?payload.reqId:id;'
    'try{if(window.__moliPlusCallback)window.__moliPlusCallback(rid,payload);}catch(e){}'
    'try{if(window.__moliCallback)window.__moliCallback(rid,payload);}catch(e){}'
    'try{window.dispatchEvent(new MessageEvent("message",{data:payload}));}catch(e){}'
    'try{window.dispatchEvent(new CustomEvent("moliPlusBridge",{detail:payload}));}catch(e){}'
    'return;}'
    'delete pending[id];if(p.cleanup)p.cleanup();'
    'if(payload&&payload.ok===false){'
    'p.reject(new Error(payload.error||"MoliPlusBridge 请求失败"));}'
    'else{p.resolve(payload||{});}};'
    'window.__moliDispatchEvent=function(name,payload){'
    'var cbs=(listeners[name]||[]).slice();'
    'cbs.forEach(function(cb){try{cb(payload);}catch(e){}});'
    'try{window.dispatchEvent(new CustomEvent(name,{detail:payload}));}catch(e){}};'
    'function request(req,opts){return new Promise(function(resolve,reject){'
    'opts=opts||{};req=req||{};'
    'var timeout=opts.timeout!==undefined?opts.timeout:req.timeout;'
    'var signal=opts.signal||req.signal;'
    'if(signal&&signal.aborted){var ae=new Error("请求已取消");'
    'ae.name="AbortError";reject(ae);return;}'
    'var id="m"+(++seq)+"_"+Date.now();'
    'var timer=null,onAbort=null;'
    'function cleanup(){if(timer)clearTimeout(timer);'
    'if(signal&&onAbort&&signal.removeEventListener)'
    'signal.removeEventListener("abort",onAbort);}'
    'pending[id]={resolve:resolve,reject:reject,cleanup:cleanup};'
    'if(timeout>0){timer=setTimeout(function(){'
    'if(!pending[id])return;delete pending[id];swallowed[id]=1;cleanup();'
    'var te=new Error("MoliPlusBridge 请求超时");te.name="TimeoutError";'
    'reject(te);},timeout);}'
    'if(signal&&signal.addEventListener){onAbort=function(){'
    'if(!pending[id])return;delete pending[id];swallowed[id]=1;cleanup();'
    'var ae=new Error("请求已取消");ae.name="AbortError";reject(ae);};'
    'signal.addEventListener("abort",onAbort);}'
    'var body=Object.assign({},req,{id:id});delete body.signal;delete body.timeout;'
    'try{raw.postMessage(JSON.stringify(body));}'
    'catch(e){delete pending[id];cleanup();reject(e);}});}'
    'var bridge={'
    'postMessage:function(m){raw.postMessage(m);},'
    'request:request,'
    'ready:Promise.resolve({ok:true,bridge:"MoliBridge",version:1}),'
    'on:function(name,cb){(listeners[name]=listeners[name]||[]).push(cb);'
    'return function(){bridge.off(name,cb);};},'
    'off:function(name,cb){var a=listeners[name]||[];'
    'listeners[name]=a.filter(function(x){return x!==cb;});},'
    'storage:{'
    'get:function(key,def){return request({action:"storage.get",key:String(key)})'
    '.then(function(r){return r&&r.value!==undefined?r.value:'
    '(def===undefined?null:def);});},'
    'set:function(key,value){return request({action:"storage.set",'
    'key:String(key),value:value});},'
    'remove:function(key){return request({action:"storage.remove",'
    'key:String(key)});}},'
    'resolveImage:function(url){return request({action:"resolveImage",'
    'url:String(url)});},'
    'resolveImages:function(urls){return request({action:"resolveImages",'
    'urls:urls});}};'
    'window.MoliBridge=window.MoliPlusBridge=bridge;'
    'window.moli=window.moli||{};'
    'if(!window.moli.storage)window.moli.storage=bridge.storage;'
    'if(!window.moli.bridge)window.moli.bridge=bridge;'
    '})();';

/// MoliPlusBridge Promise 包装注入（batch231）：已注入不重复。
String embeddedPlusBridgeHtml(String html) {
  if (html.contains('__moliPlusResolve')) return html;
  return embeddedInjectScript(html, embeddedPlusBridgeScript());
}

/// console 回传 + 动态图片观察注入脚本（batch253）。
/// console 包装保留原输出；error/unhandledrejection 同回传。
/// 图片观察：MutationObserver 盯新增 img 与 src 变化，
/// 含 {data} 后网页 JS 渲染/动态创建的 img；新 http(s)
/// src 去重批量上报，宿主取图+解密后换 src。
String embeddedConsoleObserverScript({
  required bool console,
  required bool images,
}) =>
    '(function(){'
    'if(window.__moliConsoleObserver)return;'
    'window.__moliConsoleObserver=1;'
    '${console ? 'var ch=window.MoliConsole;'
              'function fmt(a){return Array.prototype.map.call(a,function(x){'
              'if(typeof x==="string")return x;'
              'try{var j=JSON.stringify(x);return j===undefined?String(x):j;}'
              'catch(e){return String(x);}}).join(" ").slice(0,2000);}'
              'function send(level,args){if(!ch||!ch.postMessage)return;'
              'try{ch.postMessage(JSON.stringify({level:level,'
              'message:fmt(args)}));}catch(e){}}'
              '["log","info","warn","error","debug"].forEach(function(level){'
              'var orig=console[level]?console[level].bind(console):null;'
              'console[level]=function(){send(level,arguments);'
              'if(orig)orig.apply(null,arguments);};});'
              'window.addEventListener("error",function(e){'
              'send("error",[e.message||"window error",'
              'e.filename?e.filename+":"+e.lineno:""]);});'
              'window.addEventListener("unhandledrejection",function(e){'
              'send("error",["unhandledrejection",'
              'e.reason&&e.reason.message?e.reason.message:e.reason]);});' : ''}'
    '${images ? 'var ich=window.MoliImageObserver;'
              'if(ich&&ich.postMessage){'
              'var seen={},queue=[],timer=null;'
              'function flush(){timer=null;if(!queue.length)return;'
              'var urls=queue;queue=[];'
              'try{ich.postMessage(JSON.stringify({urls:urls}));}catch(e){}}'
              'function note(im){if(!im||!im.getAttribute)return;'
              'var src=im.getAttribute("src")||"";'
              'if(!/^https?:\\/\\//i.test(src)||seen[src])return;'
              'seen[src]=1;queue.push(src);'
              'if(queue.length>=60){if(timer)clearTimeout(timer);flush();}'
              'else if(!timer)timer=setTimeout(flush,50);}'
              'function scan(root){if(!root)return;'
              'if(root.tagName==="IMG")note(root);'
              'if(root.querySelectorAll)'
              'root.querySelectorAll("img").forEach(note);}'
              'scan(document);'
              'new MutationObserver(function(muts){muts.forEach(function(m){'
              'if(m.type==="attributes")note(m.target);'
              'm.addedNodes&&m.addedNodes.forEach(scan);});})'
              '.observe(document.documentElement,'
              '{childList:true,subtree:true,attributes:true,'
              'attributeFilter:["src"]});}' : ''}'
    '})();';

/// console 回传消息解析（batch253，纯函数）：大小封顶、
/// level 白名单。
({String level, String message})? embeddedConsoleMessage(String raw) {
  if (raw.length > 8192) return null;
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return null;
    final level = '${decoded['level'] ?? 'log'}';
    if (!const {'log', 'info', 'warn', 'error', 'debug'}.contains(level)) {
      return null;
    }
    final message = '${decoded['message'] ?? ''}';
    if (message.isEmpty) return null;
    return (
      level: level,
      message: message.length > 2000 ? message.substring(0, 2000) : message,
    );
  } catch (_) {
    return null;
  }
}

/// 动态图片上报解析（batch253，纯函数）：只收 http(s)、
/// 去重、单批封顶 120。
List<String> embeddedDynamicImageUrls(String raw) {
  if (raw.length > 256 * 1024) return const [];
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map || decoded['urls'] is! List) return const [];
    final out = <String>{};
    for (final e in decoded['urls'] as List) {
      final url = '$e'.trim();
      final uri = Uri.tryParse(url);
      if (uri != null &&
          (uri.scheme == 'http' || uri.scheme == 'https') &&
          uri.host.isNotEmpty) {
        out.add(url);
      }
      if (out.length >= 120) break;
    }
    return out.toList();
  } catch (_) {
    return const [];
  }
}

/// 宿主事件推送脚本（batch253，纯函数）。
String embeddedBridgeEventScript(String name, Map<String, dynamic> payload) =>
    'window.__moliDispatchEvent&&window.__moliDispatchEvent('
    '${jsonEncode(name)},${jsonEncode(payload)});';

/// MoliPlusBridge 请求校验（batch231，batch232 扩宝藏与
/// 旧写法）：消息大小封顶，action 必填，keyword/values/
/// page 类型收紧。旧 postMessage(fn/args/reqId) 归一：
/// id 取 reqId、action 取 fn，args 原样透传给处理方解析
/// （宝藏查询/加入/移除）。item/data/op/itemId 透传。纯函数。
({String id, dynamic reqId, Map<String, dynamic> request})?
embeddedPlusBridgeRequest(String message) {
  if (message.length > 256 * 1024) return null;
  try {
    final decoded = jsonDecode(message);
    if (decoded is! Map) return null;
    final map = decoded.cast<String, dynamic>();
    final reqId = map['reqId'];
    final id = '${map['id'] ?? reqId ?? ''}';
    final fn = '${map['fn'] ?? ''}'.trim();
    var action = '${map['action'] ?? ''}'.trim();
    if (action.isEmpty) action = fn;
    if (id.isEmpty || id.length > 64) return null;
    if (action.isEmpty || action.length > 128) return null;
    if (fn.length > 128) return null;
    final keyword = '${map['keyword'] ?? ''}';
    if (keyword.length > 500) return null;
    final values = map['values'];
    if (values != null && values is! Map) return null;
    final page = map['page'];
    if (page != null && page is! num) return null;
    final args = map['args'];
    if (args != null && args is! List) return null;
    final op = '${map['op'] ?? ''}'.trim();
    if (op.length > 32) return null;
    final item = map['item'] ?? map['data'];
    if (item != null && item is! Map && item is! String) return null;
    final itemId = map['itemId'] ?? map['item_id'];
    if (itemId != null && itemId is! String && itemId is! num) return null;
    return (
      id: id,
      reqId: reqId,
      request: {
        'action': action,
        'keyword': keyword,
        if (fn.isNotEmpty) 'fn': fn,
        if (args is List) 'args': args,
        if (op.isNotEmpty) 'op': op,
        if (item != null) 'item': item,
        if (itemId != null) 'itemId': '$itemId',
        if (values is Map) 'values': values.cast<String, dynamic>(),
        if (page is num) 'page': page.toInt(),
        // 普通扩展 HTML 桥透传（batch252）。
        if (map['buttonId'] != null) 'buttonId': '${map['buttonId']}',
        if (map['place'] != null) 'place': '${map['place']}',
        if (map['data'] != null && map['data'] is! String) 'data': map['data'],
        if (map['value'] != null) 'value': map['value'],
        if (map['url'] != null) 'url': '${map['url']}',
        if (map['text'] != null) 'text': '${map['text']}',
        if (map['message'] != null) 'message': '${map['message']}',
        if (map['chapter'] != null) 'chapter': map['chapter'],
        // batch253：storage / resolveImage(s) 透传。
        if (map['key'] != null) 'key': '${map['key']}',
        if (map['urls'] is List)
          'urls': [for (final e in (map['urls'] as List).take(120)) '$e'],
      },
    );
  } catch (_) {
    return null;
  }
}

/// Promise 回调脚本（batch231）。payload 经 JSON 编码。
String embeddedPlusBridgeResolveScript(
  String id,
  Map<String, dynamic> payload,
) =>
    'window.__moliPlusResolve&&window.__moliPlusResolve('
    '${jsonEncode(id)},${jsonEncode(payload)});';

/// 局部片段插入脚本（batch231）：append/replace 二选一，
/// 返回 true/false 表示 target 是否存在。纯函数。
String embeddedPlusFragmentScript({
  String? appendHtml,
  String? replaceHtml,
  required String target,
}) {
  final fragment = appendHtml ?? replaceHtml ?? '';
  final append = appendHtml != null;
  return '(function(){var t=document.querySelector(${jsonEncode(target)});'
      'if(!t)return false;'
      '${append ? 't.insertAdjacentHTML("beforeend",${jsonEncode(fragment)});' : 't.innerHTML=${jsonEncode(fragment)};'}'
      'return true;})()';
}

/// 片段内图片地址（batch231）：插入后清已应用标记重换图。
List<String> embeddedFragmentImageUrls(String fragment) {
  final pattern = RegExp(
    r"""<img[^>]+src\s*=\s*["'](https?://[^"']+)["']""",
    caseSensitive: false,
  );
  return {for (final m in pattern.allMatches(fragment)) m.group(1)!}.toList();
}
