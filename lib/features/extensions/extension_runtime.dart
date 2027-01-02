import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:fast_gbk/fast_gbk.dart';

import '../../core/app_theme.dart';
import 'extension_ecosystem.dart';
import 'extension_http.dart';
import 'extension_models.dart';
import 'extension_worker.dart';
import 'system_proxy.dart';

/// 扩展宿主回调：存储与 UI 由上层注入，运行时本身不碰数据库/界面。
typedef ExtensionStorageLoad = Future<Map<String, dynamic>> Function();
typedef ExtensionStorageSave = Future<void> Function(Map<String, dynamic>);
typedef ExtensionUiHandler = Future<dynamic> Function(
  String action,
  Map<String, dynamic> payload,
);

class ExtensionLogEntry {
  const ExtensionLogEntry(this.time, this.extensionId, this.message);
  final DateTime time;
  final String extensionId;
  final String message;
  @override
  String toString() => '[${time.toIso8601String()}] $extensionId · $message';
}

/// 调试期捕获的一条 HTTP 原始响应（batch257）：终端调试逐
/// 阶段打印，定位「站点返回了什么、扩展解析出了什么」。
/// 只在调试开启捕获时记录，Cookie 头值脱敏不进日志。
class ExtensionRawResponse {
  const ExtensionRawResponse({
    required this.method,
    required this.url,
    required this.status,
    required this.headers,
    required this.bodyExcerpt,
    required this.bodyBytes,
    required this.truncated,
  });
  final String method;
  final String url;
  final int status;

  /// 响应头（小写名 -> 值串，set-cookie 只留名脱敏）。
  final Map<String, String> headers;
  final String bodyExcerpt;
  final int bodyBytes;
  final bool truncated;
}

/// 一个扩展一个 QuickJS 作用域（batch116 起跑在后台 isolate，
/// batch117 改全部扩展共用一个后台 isolate、每扩展独立
/// session，见 extension_worker.dart）：脚本解析/执行、同步
/// 宿主纯计算与响应体解码不占主线程，JS 在 worker 线程串行
/// （多 runtime 跨线程并发执行实测互相污染）；主 isolate 只
/// 代理平台能力（原生 OkHttp 通道/系统代理、storage/Cookie
/// jar 落盘、UI 动作）。Cookie/storage 按扩展隔离，诊断日志
/// 不静默（函数名、耗时、返回条数、异常原文、HTTP 状态）。
///
/// 活跃 session 全局上限 [maxActiveWorkers]（每 session
/// QuickJS 堆上限仍 256MiB）：超限先 LRU 回收空闲 session，
/// 全忙时排队等槽位；闲置 [idleRecycle] 后回收，下次调用
/// 重新加载脚本（storage/Cookie 已落盘，JS 内存态重置）。
class ExtensionRuntime {
  ExtensionRuntime(
    this.extension, {
    required this.loadStorage,
    required this.saveStorage,
    this.uiHandler,
    this.allowNetwork = true,
    this.onLog,
    this.executionTimeoutMs = 300000,
    this.callTimeout = const Duration(minutes: 10),
    this.emitTimeout = const Duration(minutes: 2),
  });

  /// 同时活跃的扩展 session 上限。batch117 由 3 提至 8：聚合
  /// 搜索全扩展并发扇出，session 多数时间在等网络不吃 CPU，
  /// 上限 3 会把慢源串成波浪、其余扩展长时间排队转圈。每
  /// session QuickJS 堆上限仍 256MiB（天花板非预分配），超限
  /// LRU 回收空闲 session，闲置回收不变。非 const 供测试注入。
  static int maxActiveWorkers = 8;

  /// 槽位排队等待上限（batch117）：全忙时排队等待有界，超时
  /// 明确报错而不是无限转圈；正常排队在 worker 变空闲时即被
  /// 唤醒（见 _wakeSlotWaiters 调用点），不会等到超时。
  static Duration slotWaitTimeout = const Duration(seconds: 120);

  /// worker 闲置回收时长（有 JS 定时器时不回收，见 _scheduleIdle）。
  static Duration idleRecycle = const Duration(minutes: 3);

  /// 当前活跃 worker 数（测试/诊断）。
  static int get debugActiveWorkers => _liveWorkers.length;

  static final Set<ExtensionRuntime> _liveWorkers = {};
  static final List<Completer<void>> _slotWaiters = [];

  /// 共享后台 worker isolate（batch117 单 isolate 多 session）。
  static Isolate? _sharedIsolate;
  static SendPort? _sharedPort;
  static ReceivePort? _sharedMainPort;
  static ReceivePort? _sharedExitPort;
  static ReceivePort? _sharedErrorPort;
  static Future<void>? _sharedSpawnFuture;

  /// 已加载/加载中的 session 按扩展 id 路由 worker 消息。
  static final Map<String, ExtensionRuntime> _sessions = {};
  static int _probeSeq = 0;

  /// 单段 JS 执行 CPU 上限（QuickJS interrupt）：宽松防挂死，
  /// 与网络等待分离——fetch 等待不计入，正常长请求不误杀。
  final int executionTimeoutMs;

  /// call/emit 整体等待上限（既有定版值，不收紧）：超时熔断
  /// 销毁 worker isolate 并明确报错，下次调用重新加载。
  final Duration callTimeout;
  final Duration emitTimeout;

  /// 当前扩展声明：同脚本复用运行时时由 store 刷新为最新
  /// InstalledExtension（config 展示字段可能已更新）；脚本
  /// 变化则 store 直接 dispose 重建，不走刷新。
  InstalledExtension extension;
  final ExtensionStorageLoad loadStorage;
  final ExtensionStorageSave saveStorage;

  /// UI 动作处理器：运行时被多份 ExtensionStore 共享时，
  /// 由带 handler 的 store 刷新绑定（batch124），避免先创建
  /// 的无 handler store 把 UI 动作永久堵死。
  ExtensionUiHandler? uiHandler;

  /// batch275：moli.clearCache 宿主回调（store 注入，
  /// 清本扩展某本书缓存留进度）。
  Future<Map<String, dynamic>> Function(String? bookId)? clearCacheHandler;

  /// 导入提取阶段为 false：只读 config 与函数表，禁网络。
  final bool allowNetwork;
  void Function(ExtensionLogEntry)? onLog;

  /// 扩展未自带 UA 时的默认 UA（prelude 里 navigator.userAgent 同值）。
  static const defaultUserAgent =
      'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/126.0 Mobile Safari/537.36';

  bool _loaded = false;
  Completer<void>? _loadCompleter;
  bool _loading = false;
  Future<void>? _loadFuture;
  bool _disposed = false;
  DateTime _lastUsed = DateTime.now();
  int _jsTimerCount = 0;
  int _hostInFlight = 0;
  Timer? _idleTimer;

  /// 运行时按钮缓存：worker 在加载/call/emit 完成时回传快照，
  /// build 只读缓存，绝不在主线程 JS 求值。
  List<ExtensionButton>? _buttonsCache;
  int _callSeq = 0;
  final _pendingCalls = <int, Completer<dynamic>>{};
  final _pendingQueries = <int, Completer<dynamic>>{};
  Map<String, dynamic>? _storageCache;
  final List<ExtensionLogEntry> logs = [];

  /// 调试原始响应捕获（batch257）：深度计数，>0 时每次 HTTP
  /// 响应记一条 [rawResponses]；平时零开销不记正文。
  int _rawCaptureDepth = 0;
  final List<ExtensionRawResponse> rawResponses = [];

  void beginRawCapture() {
    if (_rawCaptureDepth == 0) rawResponses.clear();
    _rawCaptureDepth++;
  }

  void endRawCapture() {
    if (_rawCaptureDepth > 0) _rawCaptureDepth--;
  }

  bool get capturingRaw => _rawCaptureDepth > 0;

  bool get _busy =>
      _loading ||
      _pendingCalls.isNotEmpty ||
      _pendingQueries.isNotEmpty ||
      _hostInFlight > 0;

  /// worker 是否已加载（测试/诊断）。
  bool get debugWorkerLoaded => _loaded;

  /// 是否已 dispose（共享注册表复用前判活，batch124）。
  bool get isDisposed => _disposed;

  /// localStorage 增量落盘串行队列，避免并发 sync 互相覆盖。
  Future<void> _localStorageQueue = Future.value();

  /// 等待 localStorage 等异步持久化落盘（dispose 前/测试用）。
  Future<void> flushStorage() => _localStorageQueue;

  /// 初始化扩展前的运行时关停（batch235）：先封死一切 storage
  /// 写回，再 dispose 拆 session（JS 内存态重置、在途 call
  /// 明确报错），最后等排队中的 localStorage 同步跑完——它们
  /// 只改内存缓存、落盘被封，不会把旧 Cookie/localStorage/
  /// moli 存储在上层删库之后写回。在途宿主调用（fetch 收
  /// Set-Cookie、storage.set 等）同理，晚到一律不落盘。
  /// 本实例关停后不可复用，上层须从注册表摘除，下次调用
  /// 新建运行时从空存储重新加载脚本。
  bool _storageWritesBlocked = false;

  /// 已发出、未落盘完成的 storage 写（初始化关停时等它们
  /// 全部落完，上层再删库，防晚到写回盖掉删除）。
  final Set<Future<void>> _inFlightPersists = {};

  Future<void> shutdownForReset() async {
    _storageWritesBlocked = true;
    dispose();
    await Future.wait([_localStorageQueue, ..._inFlightPersists]);
    _storageCache = null;
  }

  /// 本扩展在某 URL 站点的 Cookie 头串（openUrl 打开网页时
  /// 预置进内置浏览器，带扩展登录态）。无则 null。
  Future<String?> cookieHeaderForUrl(String url) async {
    final store = await _storage();
    final jar = (store['__cookies'] as Map?) ?? const {};
    return cookieForHost(jar, cookieHostKey(url));
  }

  /// 官网登录 Cookie 回读同步（batch247）：内置浏览器在
  /// [url] 站点登录后，把 WebView 当前 Cookie 头串按名合并
  /// 进本扩展 jar 并落盘，后续 fetch/getCookie 立即带新
  /// 登录态。只合并更新、不整串替换：扩展预置的其它 Cookie
  /// 不被冲掉；网页里删掉的 Cookie 不在此清除（初始化扩展
  /// 或扩展自己 setCookie 处理）。无变化不落盘。
  Future<void> syncBrowserCookies(
    Uri url,
    String cookieHeader, {
    String source = '官网登录',
  }) async {
    final incoming = cookieHeader.trim();
    if (incoming.isEmpty || url.host.isEmpty) return;
    final store = await _storage();
    final jar =
        (store['__cookies'] as Map?)?.cast<String, dynamic>() ??
        <String, dynamic>{};
    final host = cookieHostKey(url.toString());
    final existing = cookieForHost(jar, host);
    final merged = mergeCookies(existing, incoming);
    if (merged == existing) return;
    jar[host] = merged;
    jar.removeWhere(
      (key, _) => key.contains('://') && cookieHostKey(key) == host,
    );
    store['__cookies'] = jar;
    await _persistStorage();
    _log('$source Cookie 已同步到扩展：$host');
  }

  /// 扩展+/HTML 区域网页 console 回传（batch253）：进本扩展
  /// 调试日志（终端页可见），与扩展 JS console 同一处。
  /// level: log/info/warn/error/debug；消息封顶防刷屏撑爆。
  void addWebLog(String level, String message) {
    final text = message.length > 2000
        ? '${message.substring(0, 2000)}…'
        : message;
    _log('[网页 console.$level] $text');
  }

  /// 网页桥持久存储（batch253）：与扩展 JS moli.storage
  /// 同一份 ext_storage（同 key 互通），跨页/重启保留，
  /// 不依赖 WebView localStorage 的 baseUrl。初始化扩展
  /// 时随 ext_storage 一并清。
  Future<dynamic> storageGet(String key, [dynamic defaultValue]) async {
    final store = await _storage();
    return store[key] ?? defaultValue;
  }

  Future<void> storageSet(String key, dynamic value) async {
    final store = await _storage();
    store[key] = value;
    if (jsonEncode(store).length > 10 * 1024 * 1024) {
      throw const ExtensionException('扩展存储超过 10MB 上限');
    }
    await _persistStorage();
  }

  Future<void> storageRemove(String key) async {
    final store = await _storage();
    store.remove(key);
    await _persistStorage();
  }

  String get id => extension.config.id;

  final List<ExtensionLogEntry> _pendingLogNotify = [];
  Timer? _logFlushTimer;

  void _log(String message) {
    final entry = ExtensionLogEntry(DateTime.now(), id, message);
    logs.add(entry);
    if (logs.length > 500) logs.removeRange(0, logs.length - 500);
    // onLog 通知 50ms 合并：扩展 console.log 刷屏时逐行
    // setState（终端面板）会拖慢主线程；logs 列表本身即时。
    _pendingLogNotify.add(entry);
    _logFlushTimer ??= Zone.root.run(
      () => Timer(const Duration(milliseconds: 50), _flushLogNotify),
    );
  }

  void _flushLogNotify() {
    _logFlushTimer?.cancel();
    _logFlushTimer = null;
    if (_pendingLogNotify.isEmpty) return;
    final pending = List.of(_pendingLogNotify);
    _pendingLogNotify.clear();
    for (final entry in pending) {
      onLog?.call(entry);
    }
  }

  Future<Map<String, dynamic>> _storage() async =>
      _storageCache ??= await loadStorage();

  Future<void> _persistStorage() async {
    // 初始化关停后封写回（batch235）：排队/在途的旧状态
    // 绝不落盘复活已清的存储。
    if (_storageWritesBlocked) return;
    final cache = _storageCache;
    if (cache == null) return;
    final write = saveStorage(cache);
    _inFlightPersists.add(write);
    try {
      await write;
    } finally {
      _inFlightPersists.remove(write);
    }
  }

  /// Cookie jar 的 key 是 host（小写），不是完整 URL：旧版
  /// setCookie 以完整 URL 为 key、_http 按 host 查，cookie 永远
  /// 发不出去。入参可为完整 URL 或裸 host。
  static String cookieHostKey(String urlOrHost) {
    final input = urlOrHost.trim();
    final host = Uri.tryParse(input)?.host ?? '';
    if (host.isNotEmpty) return host.toLowerCase();
    // 裸 host（可能带端口/路径）：剥掉 scheme、路径与端口。
    var bare = input.replaceFirst(RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*://'), '');
    bare = bare.split('/').first.split('?').first;
    if (bare.startsWith('[')) {
      final end = bare.indexOf(']');
      if (end > 0) return bare.substring(0, end + 1).toLowerCase();
    }
    return bare.split(':').first.toLowerCase();
  }

  /// 读 jar 中某 host 的 cookie，兼容旧版完整 URL key。
  static String? cookieForHost(Map<dynamic, dynamic> jar, String host) {
    final direct = jar[host.toLowerCase()];
    if (direct is String && direct.isNotEmpty) return direct;
    for (final entry in jar.entries) {
      final key = '${entry.key}';
      if (key.contains('://') &&
          cookieHostKey(key) == host.toLowerCase() &&
          entry.value is String &&
          (entry.value as String).isNotEmpty) {
        return entry.value as String;
      }
    }
    return null;
  }

  /// 合并 cookie 串（新值按名覆盖旧值），避免 Set-Cookie 把
  /// setCookie 预置的 cookie（如 __cn_v）整串冲掉。
  static String mergeCookies(String? existing, String incoming) {
    final byName = <String, String>{};
    final order = <String>[];
    void addAll(String? raw) {
      if (raw == null) return;
      for (final part in raw.split(';')) {
        final pair = part.trim();
        final eq = pair.indexOf('=');
        if (eq <= 0) continue;
        final name = pair.substring(0, eq).trim();
        if (!byName.containsKey(name)) order.add(name);
        byName[name] = pair;
      }
    }

    addAll(existing);
    addAll(incoming);
    return [for (final name in order) byName[name]!].join('; ');
  }

  // ---- 后台 worker 生命周期（池/LRU/闲置回收/熔断） ----

  /// LRU 空闲 worker（无在途 call/host/query）：可回收让槽位。
  ExtensionRuntime? _idleVictim() {
    ExtensionRuntime? victim;
    for (final other in _liveWorkers) {
      if (other == this || other._busy) continue;
      if (victim == null || other._lastUsed.isBefore(victim._lastUsed)) {
        victim = other;
      }
    }
    return victim;
  }

  Future<void> _acquireSlot() async {
    if (_liveWorkers.contains(this)) return;
    final sw = Stopwatch()..start();
    var queued = false;
    while (!_liveWorkers.contains(this)) {
      if (_disposed) {
        throw ExtensionException('扩展运行时已释放', extensionId: id);
      }
      if (_liveWorkers.length < maxActiveWorkers) {
        _liveWorkers.add(this);
        break;
      }
      // LRU 回收空闲 worker：JS 内存态重置，storage/Cookie 已
      // 落盘，下次调用重新加载。
      final victim = _idleVictim();
      if (victim != null) {
        victim._log('后台 worker 被 LRU 回收（活跃上限 $maxActiveWorkers）');
        victim._teardownWorker();
        _liveWorkers.add(this);
        break;
      }
      // 全忙：排队等槽位。batch117 修复：等待者必须在 worker
      // 变空闲时被唤醒（result/host 完成处调 _wakeSlotWaiters），
      // 此前只在 worker 销毁时唤醒，聚合搜索前几个跑完后其余
      // 排队到 3 分钟闲置回收才动，界面一直加载。排队记日志，
      // 等待有界超时明确报错，不无限转圈。
      if (!queued) {
        queued = true;
        _log(
          '等待后台 worker 槽位（活跃 ${_liveWorkers.length}/'
          '$maxActiveWorkers，全忙排队）',
        );
      }
      final waiter = Completer<void>();
      _slotWaiters.add(waiter);
      var timedOut = false;
      final fuse = Zone.root.run(
        () => Timer(slotWaitTimeout, () {
          timedOut = true;
          _slotWaiters.remove(waiter);
          if (!waiter.isCompleted) waiter.complete();
        }),
      );
      await waiter.future;
      fuse.cancel();
      if (timedOut &&
          !_liveWorkers.contains(this) &&
          _liveWorkers.length >= maxActiveWorkers &&
          _idleVictim() == null) {
        throw ExtensionException(
          '等待后台 worker 槽位超时（${slotWaitTimeout.inSeconds} 秒，'
          '活跃 ${_liveWorkers.length}/$maxActiveWorkers 全忙），请稍后重试',
          extensionId: id,
        );
      }
    }
    if (queued) {
      _log('已获得后台 worker 槽位（等待 ${sw.elapsedMilliseconds}ms）');
    }
  }

  static void _wakeSlotWaiters() {
    if (_slotWaiters.isEmpty) return;
    final waiters = List.of(_slotWaiters);
    _slotWaiters.clear();
    for (final waiter in waiters) {
      if (!waiter.isCompleted) waiter.complete();
    }
  }

  void _scheduleIdleRecycle() {
    _idleTimer?.cancel();
    if (_disposed || !_loaded) return;
    // 墙钟 housekeeping：root zone 定时器，不被调用方 zone
    // （如 widget test fake-async）挂起/计入待处理断言。
    _idleTimer = Zone.root.run(
      () => Timer(idleRecycle, () {
        if (_disposed || !_loaded) return;
        if (_busy) {
          _scheduleIdleRecycle();
          return;
        }
        // JS 定时器（轮询/心跳）还活着时不回收，下一周期再看；
        // 槽位压力下的 LRU 回收不受此限（见 _acquireSlot）。
        if (_jsTimerCount > 0) {
          _scheduleIdleRecycle();
          return;
        }
        _log('后台 worker 闲置回收（${idleRecycle.inMinutes} 分钟无调用）');
        _teardownWorker();
      }),
    );
  }

  void _touch() {
    _lastUsed = DateTime.now();
    _scheduleIdleRecycle();
  }

  /// 销毁本扩展 session（回收/dispose 共用）：通知共享 worker
  /// 释放该 QuickJS runtime，在途 call 明确报错，不静默挂死；
  /// 按钮缓存保留，UI 不闪烁。共享 isolate 本身不杀。
  void _teardownWorker({String? failPendingReason}) {
    _idleTimer?.cancel();
    _idleTimer = null;
    final wasLive = _liveWorkers.remove(this);
    if (_sessions[id] == this) _sessions.remove(id);
    final hadSession = _loaded || _loading;
    _loaded = false;
    _loading = false;
    _loadFuture = null;
    _loadCompleter = null;
    _jsTimerCount = 0;
    _hostInFlight = 0;
    if (hadSession) _sharedPort?.send(['shutdown', id]);
    if (wasLive) _wakeSlotWaiters();
    if (failPendingReason != null) {
      final pending = Map.of(_pendingCalls);
      _pendingCalls.clear();
      for (final completer in pending.values) {
        if (!completer.isCompleted) {
          completer.completeError(
            ExtensionException(failPendingReason, extensionId: id),
          );
        }
      }
      final queries = Map.of(_pendingQueries);
      _pendingQueries.clear();
      for (final completer in queries.values) {
        if (!completer.isCompleted) {
          completer.completeError(
            ExtensionException(failPendingReason, extensionId: id),
          );
        }
      }
    }
  }

  /// 熔断共享 worker（call/emit 超时、worker 意外退出）：JS
  /// 段可能挂死 worker 线程，只能杀 isolate 重生；全部 session
  /// 在途调用明确报错，下次调用重新加载。正常扩展互不影响
  /// 的代价只在真挂死时付出。
  static void _fuseSharedWorker(String reason) {
    final isolate = _sharedIsolate;
    _sharedIsolate = null;
    _sharedPort = null;
    _sharedSpawnFuture = null;
    _sharedMainPort?.close();
    _sharedExitPort?.close();
    _sharedErrorPort?.close();
    _sharedMainPort = null;
    _sharedExitPort = null;
    _sharedErrorPort = null;
    final sessions = List.of(_sessions.values);
    _sessions.clear();
    for (final runtime in sessions) {
      runtime._log('共享后台 worker 熔断（$reason），下次调用重新加载');
      runtime._teardownWorker(failPendingReason: reason);
    }
    isolate?.kill(priority: Isolate.immediate);
    _wakeSlotWaiters();
  }

  static Future<void> _ensureSharedWorker() {
    if (_sharedPort != null) return Future.value();
    return _sharedSpawnFuture ??= _spawnSharedWorker().whenComplete(() {
      _sharedSpawnFuture = null;
    });
  }

  static Future<void> _spawnSharedWorker() async {
    final mainPort = ReceivePort();
    final exitPort = ReceivePort();
    final errorPort = ReceivePort();
    _sharedMainPort = mainPort;
    _sharedExitPort = exitPort;
    _sharedErrorPort = errorPort;
    final ready = Completer<SendPort>();
    ready.future.ignore();
    mainPort.listen((message) {
      if (message is List && message.isNotEmpty && message[0] == 'ready') {
        if (!ready.isCompleted) ready.complete(message[1] as SendPort);
        return;
      }
      _dispatchWorkerMessage(message);
    });
    exitPort.listen((_) {
      if (_sharedIsolate != null) {
        _fuseSharedWorker('扩展后台 worker 意外退出');
      }
    });
    errorPort.listen((error) {
      for (final runtime in List.of(_sessions.values)) {
        runtime._log('后台 worker 未捕获异常：$error');
      }
    });
    try {
      _sharedIsolate = await Isolate.spawn(
        extensionWorkerMain,
        mainPort.sendPort,
        onExit: exitPort.sendPort,
        onError: errorPort.sendPort,
        debugName: 'moli-ext-worker',
      );
      final readyFuse = Zone.root.run(
        () => Timer(const Duration(seconds: 30), () {
          if (!ready.isCompleted) {
            ready.completeError(const ExtensionException('扩展后台 worker 启动超时'));
          }
        }),
      );
      try {
        _sharedPort = await ready.future;
      } finally {
        readyFuse.cancel();
      }
    } catch (e) {
      _fuseSharedWorker('扩展后台 worker 启动失败：$e');
      rethrow;
    }
  }

  /// worker 消息按 extensionId 路由到对应 session 运行时。
  static void _dispatchWorkerMessage(dynamic message) {
    if (message is! List || message.length < 2) return;
    final runtime = _sessions['${message[1]}'];
    if (runtime == null) {
      if (message[0] == 'fatal') {
        // session 已回收的迟到异常无处归属，忽略不打扰其它扩展。
        return;
      }
      return;
    }
    runtime._onWorkerMessage(message);
  }

  void _onWorkerMessage(List message) {
    switch (message[0]) {
      case 'loaded':
        _updateButtons(message[4]);
        final completer = _loadCompleter;
        if (completer == null || completer.isCompleted) return;
        if (message[2] == true) {
          completer.complete();
        } else {
          completer.completeError(
            ExtensionException('${message[3]}', extensionId: id),
          );
        }
      case 'log':
        _log('${message[2]}');
      case 'timers':
        _jsTimerCount = (message[2] as num).toInt();
      case 'result':
        final completer = _pendingCalls.remove(message[2] as int);
        _updateButtons(message[5]);
        _touch();
        if (completer != null && !completer.isCompleted) {
          if (message[3] == true) {
            completer.complete(message[4]);
          } else {
            completer.completeError(
              ExtensionException('${message[4]}', extensionId: id),
            );
          }
        }
        // 本 session 可能刚变空闲：唤醒槽位等待者重新评估
        // （batch117，此前只在销毁时唤醒，排队者挂到闲置回收）。
        if (!_busy) _wakeSlotWaiters();
      case 'queryResult':
        final completer = _pendingQueries.remove(message[2] as int);
        if (completer != null && !completer.isCompleted) {
          if (message[3] == true) {
            completer.complete(message[4]);
          } else {
            completer.completeError(
              ExtensionException('${message[4]}', extensionId: id),
            );
          }
        }
        if (!_busy) _wakeSlotWaiters();
      case 'host':
        unawaited(
          _handleHostCall(
            message[3] as String,
            message[4] as String,
            message[2] as int,
          ),
        );
      case 'fatal':
        _log('后台 worker 异常：${message[2]}');
    }
  }

  void _updateButtons(Object? raw) {
    if (raw is! List) return;
    _buttonsCache = [
      for (final b in raw)
        if (b is Map) ExtensionButton.fromJson(b.cast<String, dynamic>()),
    ];
  }

  /// 异步确保脚本已在共享 worker 加载（先预载 storage 种子）。
  /// 并发调用共享同一次加载；加载失败明确报错并释放槽位。
  Future<void> ensureLoaded() {
    if (_loaded) return Future.value();
    return _loadFuture ??= _loadWorker().whenComplete(() {
      _loadFuture = null;
    });
  }

  Future<void> _loadWorker() async {
    if (_disposed) {
      throw ExtensionException('扩展运行时已释放', extensionId: id);
    }
    _loading = true;
    try {
      await _storage();
      await _acquireSlot();
      if (_disposed) {
        throw ExtensionException('扩展运行时已释放', extensionId: id);
      }
      final existing = _sessions[id];
      if (existing != null && existing != this) {
        existing._teardownWorker(failPendingReason: '扩展运行时已被新实例替换');
      }
      _sessions[id] = this;
      await _ensureSharedWorker();
      if (_disposed) {
        throw ExtensionException('扩展运行时已释放', extensionId: id);
      }
      final loaded = Completer<void>();
      loaded.future.ignore();
      _loadCompleter = loaded;
      final seed = _storageCache?['__localStorage'];
      _sharedPort!.send([
        'load',
        id,
        extension.script,
        allowNetwork,
        seed is Map ? seed.cast<String, dynamic>() : <String, dynamic>{},
        executionTimeoutMs,
        // moli.env.appVersion 真实注入（batch254）：此前 prelude
        // 里恒为空串，名存实亡；版本号以 MoliAppInfo 为准。
        MoliAppInfo.versionLabel,
      ]);
      // 加载看门狗：顶层死循环先被 QuickJS interrupt（CPU 上限）
      // 打断报错；看门狗只兜 interrupt 失效，宽松不误杀大脚本解析。
      final loadFuse = Zone.root.run(
        () => Timer(
          Duration(milliseconds: executionTimeoutMs) +
              const Duration(seconds: 60),
          () {
            if (!loaded.isCompleted) {
              loaded.completeError(
                ExtensionException('扩展脚本加载超时（已熔断后台 worker）', extensionId: id),
              );
            }
          },
        ),
      );
      try {
        await loaded.future;
      } finally {
        loadFuse.cancel();
        if (_loadCompleter == loaded) _loadCompleter = null;
      }
      if (_disposed) {
        throw ExtensionException('扩展运行时已释放', extensionId: id);
      }
      _loaded = true;
      _touch();
      _log(
        '扩展已加载 ${extension.config.version.isEmpty ? '未标版本' : 'v${extension.config.version}'}（后台 isolate）',
      );
    } catch (e) {
      _teardownWorker();
      rethrow;
    } finally {
      _loading = false;
    }
  }

  /// 主 isolate 代理宿主调用：fetch（原生 OkHttp/系统代理/
  /// Cookie jar）、storage/localStorage 落盘、UI 动作。纯计算
  /// 类（crypto/archive）已在 worker 内完成，不到这里。
  Future<void> _handleHostCall(
    String name,
    String payloadJson,
    int callId,
  ) async {
    _hostInFlight++;
    Object? value;
    var ok = true;
    try {
      final payload = (jsonDecode(payloadJson) as Map).cast<String, dynamic>();
      value = await _dispatchHost(name, payload);
    } catch (e) {
      ok = false;
      value = '$e';
      _log('宿主调用 $name 失败：$e');
    } finally {
      _hostInFlight--;
      // fire-and-forget 宿主调用（如 localStorage.sync）可能在
      // call 结果之后才完成，此时变空闲也要唤醒槽位等待者。
      if (!_busy) _wakeSlotWaiters();
    }
    final port = _sharedPort;
    if (port == null) return;
    _touch();
    try {
      port.send(['hostResult', id, callId, ok, value]);
    } on ArgumentError {
      // 值不可跨 isolate 发送（如 UI handler 返回了非 JSON 对象）：
      // 退回 JSON 字符串，worker 侧按普通值解析。
      try {
        port.send([
          'hostResult',
          id,
          callId,
          ok,
          jsonDecode(jsonEncode(value)),
        ]);
      } catch (e) {
        port.send(['hostResult', id, callId, false, '宿主结果不可序列化：$e']);
      }
    }
  }

  Future<dynamic> _dispatchHost(
    String name,
    Map<String, dynamic> payload,
  ) async {
    switch (name) {
      case 'http':
        if (!allowNetwork) {
          throw const ExtensionException('导入校验阶段禁止网络请求');
        }
        ExtensionEcosystem.requirePermission(extension.config, 'network');
        return _http(payload);
      case 'ws.request':
        if (!allowNetwork) {
          throw const ExtensionException('导入校验阶段禁止网络请求');
        }
        ExtensionEcosystem.requirePermission(extension.config, 'network');
        return _wsRequest(payload);
      case 'http.setCookie':
        ExtensionEcosystem.requirePermission(extension.config, 'cookie');
        final uri = Uri.tryParse('${payload['url']}');
        await syncBrowserCookies(
          uri != null && uri.host.isNotEmpty
              ? uri
              : Uri.https(cookieHostKey('${payload['url']}'), '/'),
          '${payload['cookie']}',
          source: 'setCookie',
        );
        return true;
      case 'http.getCookie':
        ExtensionEcosystem.requirePermission(extension.config, 'cookie');
        final store = await _storage();
        final jar = (store['__cookies'] as Map?) ?? const {};
        return cookieForHost(jar, cookieHostKey('${payload['url']}')) ?? '';
      case 'localStorage.sync':
        ExtensionEcosystem.requirePermission(extension.config, 'storage');
        // 增量落盘：串行排队，按 set/remove/clear 应用到
        // __localStorage，不整表覆盖（未预载种子时也不丢旧键）。
        final sync = _localStorageQueue.then((_) async {
          final store = await _storage();
          final data =
              (store['__localStorage'] as Map?)?.cast<String, dynamic>() ??
              <String, dynamic>{};
          if (payload['clear'] == true) data.clear();
          final set = (payload['set'] as Map?) ?? const {};
          set.forEach((k, v) => data['$k'] = '$v');
          final remove = (payload['remove'] as List?) ?? const [];
          for (final k in remove) {
            data.remove('$k');
          }
          store['__localStorage'] = data;
          await _persistStorage();
        });
        _localStorageQueue = sync.catchError((Object e) {
          _log('localStorage 持久化失败：$e');
        });
        await sync;
        return true;
      case 'storage.get':
        ExtensionEcosystem.requirePermission(extension.config, 'storage');
        final store = await _storage();
        return store['${payload['key']}'] ?? payload['default'];
      case 'storage.set':
        ExtensionEcosystem.requirePermission(extension.config, 'storage');
        final store = await _storage();
        store['${payload['key']}'] = payload['value'];
        final size = jsonEncode(store).length;
        if (size > 10 * 1024 * 1024) {
          throw const ExtensionException('扩展存储超过 10MB 上限');
        }
        await _persistStorage();
        return true;
      case 'cache.clearBook':
        final handler = clearCacheHandler;
        if (handler == null) {
          throw const ExtensionException('当前环境不支持 moli.clearCache');
        }
        final raw = '${payload['bookId'] ?? payload['itemId'] ?? ''}'.trim();
        return handler(raw.isEmpty ? null : raw);
      case 'storage.remove':
        ExtensionEcosystem.requirePermission(extension.config, 'storage');
        final store = await _storage();
        store.remove('${payload['key']}');
        await _persistStorage();
        return true;
      default:
        if (name.startsWith('ui.')) {
          if (name == 'ui.copyText') {
            ExtensionEcosystem.requirePermission(extension.config, 'clipboard');
          }
          final handler = uiHandler;
          if (handler == null) {
            throw ExtensionException('当前环境不支持 $name');
          }
          if (name == 'ui.openUrl') {
            // 未显式给 cookies 时带上本扩展在目标站点的
            // Cookie jar，内置浏览器打开即扩展登录态。
            final explicit = '${payload['cookies'] ?? payload['cookie'] ?? ''}'
                .trim();
            final jar = await cookieHeaderForUrl('${payload['url'] ?? ''}');
            payload = {
              ...payload,
              if (jar != null && jar.isNotEmpty)
                'cookies': mergeCookies(jar, explicit),
              // 官网登录后 Cookie 回读进本扩展 jar（batch247）：
              // 内部回调不经 JS，界面层取走传给内置浏览器。
              '__cookieSink': syncBrowserCookies,
            };
          }
          return handler(name, payload);
        }
        throw ExtensionException('未知宿主调用 $name');
    }
  }

  /// 宿主直取字节（漫画页/验证码）：Dart 侧直接走原生 OkHttp
  /// 通道拿 Uint8List，不经 QuickJS、不拼 base64 字符串——旧
  /// __moliFetchBase64 每图要 JS 拼二进制串+btoa+JSON 回传+
  /// Dart 解码，数 MB 字符串在主线程/JS 线程反复拷贝，是条漫
  /// 滚动中出图一顿的主因。Cookie/UA/代理与扩展 fetch 同一套。
  Future<List<int>> fetchBytes(
    String url, {
    Map<String, String> headers = const {},
  }) async {
    if (!allowNetwork) {
      throw const ExtensionException('导入校验阶段禁止网络请求');
    }
    final r = await _performHttp({
      'method': 'GET',
      'url': url,
      'options': {'headers': headers},
    });
    if (r.response.status < 200 || r.response.status >= 300) {
      throw ExtensionException('图片请求失败 HTTP ${r.response.status} $url');
    }
    return r.response.bodyBytes;
  }

  /// JS fetch 的主侧代理：只做网络与 Cookie jar，响应体字节经
  /// TransferableTypedData 零拷贝给 worker 解码（charset/base64
  /// 不压主线程）。返回形态由 worker 还原为既有契约。
  /// moli.wsRequest（batch301）：一次性 WebSocket，系统代理
  /// 路由与 fetch 一致；回帧整包返回 JS。
  Future<Map<String, dynamic>> _wsRequest(
    Map<String, dynamic> payload,
  ) async {
    final url = Uri.parse('${payload['url']}');
    if (url.scheme != 'ws' && url.scheme != 'wss') {
      throw ExtensionException('wsRequest 只支持 ws/wss 地址：$url');
    }
    ExtensionRateLimiter.check(id, extension.config.rateLimit);
    await SystemProxy.ensureFresh();
    final route = SystemProxy.routeFor(url);
    final proxy = proxyFromDirective(route.directive);
    final headers = <String, String>{};
    ((payload['headers'] as Map?) ?? const {}).forEach((k, v) {
      headers['$k'] = '$v';
    });
    final timeoutMs = ((payload['timeoutMs'] as num?)?.toInt() ?? 60000)
        .clamp(1000, 300000);
    final frames = await ExtensionHttp.wsRequest(
      ExtensionWsRequest(
        url: url,
        headers: headers,
        messages: [
          for (final m in (payload['messages'] as List? ?? const [])) '$m',
        ],
        stopIncludes: payload['stopIncludes']?.toString(),
        timeoutMs: timeoutMs,
        proxyHost: proxy?.host,
        proxyPort: proxy?.port,
      ),
    );
    return {'frames': [for (final f in frames) f.toJson()]};
  }

  Future<Map<String, dynamic>> _http(Map<String, dynamic> payload) async {
    final r = await _performHttp(payload);
    final response = r.response;
    final options =
        (payload['options'] as Map?)?.cast<String, dynamic>() ??
        const <String, dynamic>{};
    return {
      '__moliHttpRaw': true,
      'status': response.status,
      'statusText': response.statusText,
      'headers': {
        for (final entry in response.headers.entries)
          entry.key: entry.value.join(', '),
      },
      'contentType': response.header('content-type') ?? '',
      'bodyBytes': TransferableTypedData.fromList([
        response.bodyBytes is Uint8List
            ? response.bodyBytes as Uint8List
            : Uint8List.fromList(response.bodyBytes),
      ]),
      'wantBytes': options['wantBytes'] == true,
      'url': r.finalUrl.toString(),
      'redirected': response.redirected,
    };
  }

  Future<
    ({
      ExtensionHttpResponse response,
      Uri finalUrl,
      Uri url,
      String method,
      String userAgent,
      ProxyRoute route,
      Stopwatch sw,
      List<String> cookieNames,
    })
  >
  _performHttp(Map<String, dynamic> payload) async {
    final method = '${payload['method'] ?? 'GET'}'.toUpperCase();
    final url = Uri.parse('${payload['url']}');
    final options =
        (payload['options'] as Map?)?.cast<String, dynamic>() ??
        const <String, dynamic>{};
    ExtensionRateLimiter.check(id, extension.config.rateLimit);
    // 超时分级（batch255）：显式 options.timeout 优先，其次
    // config.timeoutMs，缺省 120 秒（旧 300 秒太宽）；上限 300 秒。
    final timeoutMs =
        ((options['timeout'] as num?)?.toInt() ??
                extension.config.timeoutMs ??
                120000)
            .clamp(1000, 300000);
    // 系统代理：请求前节流刷新（Clash 系统代理模式等），路由同时
    // 给原生通道（proxyHost/proxyPort）与 Dart 回退（findProxy）。
    await SystemProxy.ensureFresh();
    final route = SystemProxy.routeFor(url);
    final proxy = proxyFromDirective(route.directive);
    final sw = Stopwatch()..start();

    // 组装请求头：扩展显式头优先；UA 缺省补浏览器 UA（Dart
    // HttpClient 预置 Dart/x.y UA，站点按 UA 拦 403，旧代码
    // 「UA 为空才设」永不触发）。Cookie jar 按扩展隔离、host
    // 维度，显式 Cookie 头按名优先，jar 补齐不覆盖。
    final headers = <String, String>{};
    ((options['headers'] as Map?) ?? const {}).forEach((k, v) {
      headers['$k'] = '$v';
    });
    String? headerValue(String name) {
      for (final entry in headers.entries) {
        if (entry.key.toLowerCase() == name) return entry.value;
      }
      return null;
    }

    final userAgent = headerValue('user-agent') ?? defaultUserAgent;
    if (headerValue('user-agent') == null) {
      headers['User-Agent'] = userAgent;
    }
    final store = await _storage();
    final jar = (store['__cookies'] as Map?) ?? const {};
    // 单次请求 Cookie 控制（batch253）：options.cookies=false
    // 不带 jar、响应 Set-Cookie 也不入 jar（显式 Cookie 头
    // 照常发）；cookies 为字符串时作为本次显式 Cookie 串
    // 按名优先合并。缺省带 jar 且收 Set-Cookie（旧行为）。
    final cookiesOption = options['cookies'] ?? options['cookie'];
    final useJar =
        cookiesOption != false &&
        ExtensionEcosystem.permissionAllowed(extension.config, 'cookie');
    final explicitCookie = cookiesOption is String && cookiesOption.isNotEmpty
        ? mergeCookies(headerValue('cookie') ?? '', cookiesOption)
        : (headerValue('cookie') ?? '');
    final mergedCookie = mergeCookies(
      useJar ? cookieForHost(jar, url.host) : null,
      explicitCookie,
    );
    var cookieNames = const <String>[];
    if (mergedCookie.isNotEmpty) {
      headers.removeWhere((k, _) => k.toLowerCase() == 'cookie');
      headers['Cookie'] = mergedCookie;
      cookieNames = [
        for (final part in mergedCookie.split(';'))
          part.trim().split('=').first.trim(),
      ];
    }

    // 请求体：form / bodyBase64 / body 三选一，与旧实现一致。
    List<int>? bodyBytes;
    final form = options['form'];
    final bodyBase64 = options['bodyBase64'];
    final body = options['body'];
    if (form is Map) {
      final encoded = form.entries
          .map(
            (e) =>
                '${Uri.encodeQueryComponent('${e.key}')}=${Uri.encodeQueryComponent('${e.value}')}',
          )
          .join('&');
      headers.removeWhere((k, _) => k.toLowerCase() == 'content-type');
      headers['Content-Type'] =
          'application/x-www-form-urlencoded; charset=utf-8';
      bodyBytes = utf8.encode(encoded);
    } else if (bodyBase64 is String && bodyBase64.isNotEmpty) {
      bodyBytes = base64Decode(bodyBase64);
    } else if (body != null) {
      bodyBytes = utf8.encode('$body');
    }

    final request = ExtensionHttpRequest(
      method: method,
      url: url,
      headers: headers,
      bodyBytes: bodyBytes,
      timeoutMs: timeoutMs,
      followRedirects: options['followRedirects'] != false,
      proxyHost: proxy?.host,
      proxyPort: proxy?.port,
      proxyType: proxy == null ? null : 'http',
    );
    try {
      // Android 优先原生 OkHttp（TLS 指纹与 Legado 一致；Dart
      // HttpClient 指纹被爱下等站点 WAF 拦 403，真机实测）。
      // 通道不可用（云端/桌面）回退 Dart；原生网络错误不回退，
      // 避免重复请求掩盖真实失败。
      ExtensionHttpResponse response;
      try {
        response = await ExtensionHttp.requestViaNative(request);
      } on ExtensionHttpUnavailable {
        response = await ExtensionHttp.requestViaDart(
          request,
          defaultUserAgent: defaultUserAgent,
        );
      }
      final bytes = response.bodyBytes;
      final finalUrl = response.url.host.isEmpty ? url : response.url;
      // 收 Set-Cookie 进 jar（按名合并，不冲掉预置 cookie）
      final pairs = response.setCookies
          .map((c) => c.split(';').first.trim())
          .where((c) => c.contains('='))
          .toList();
      if (pairs.isNotEmpty && useJar) {
        final mutableJar =
            (store['__cookies'] as Map?)?.cast<String, dynamic>() ??
            <String, dynamic>{};
        final host = finalUrl.host.toLowerCase();
        mutableJar[host] = mergeCookies(
          cookieForHost(mutableJar, host),
          pairs.join('; '),
        );
        mutableJar.removeWhere(
          (key, _) => key.contains('://') && cookieHostKey(key) == host,
        );
        store['__cookies'] = mutableJar;
        await _persistStorage();
      }
      _log(
        'HTTP $method ${url.host}${url.path} → ${response.status} '
        '（${bytes.length} 字节，${sw.elapsedMilliseconds}ms，'
        '${response.engine}，${route.description}，UA: $userAgent'
        '${cookieNames.isEmpty ? '' : '，cookie: ${cookieNames.join(',')}'}）',
      );
      if (capturingRaw) {
        // 调试原始响应（batch257）：按响应 charset 解码摘录
        // 前 4000 字，set-cookie 只留名脱敏。
        final contentType = response.header('content-type') ?? '';
        final charset = RegExp(
          r'charset=([\w-]+)',
          caseSensitive: false,
        ).firstMatch(contentType)?.group(1)?.toLowerCase();
        final decoded =
            (charset != null &&
                (charset.contains('gbk') ||
                    charset.contains('gb2312') ||
                    charset.contains('gb18030')))
            ? gbk.decode(bytes, allowMalformed: true)
            : utf8.decode(bytes, allowMalformed: true);
        const cap = 4000;
        rawResponses.add(
          ExtensionRawResponse(
            method: method,
            url: finalUrl.toString(),
            status: response.status,
            headers: {
              for (final e in response.headers.entries)
                e.key: e.key == 'set-cookie'
                    ? e.value
                          .map((c) => '${c.split('=').first.trim()}=…')
                          .join('; ')
                    : e.value.join(', '),
            },
            bodyExcerpt: decoded.length > cap
                ? decoded.substring(0, cap)
                : decoded,
            bodyBytes: bytes.length,
            truncated: decoded.length > cap,
          ),
        );
        if (rawResponses.length > 50) {
          rawResponses.removeRange(0, rawResponses.length - 50);
        }
      }
      return (
        response: response,
        finalUrl: finalUrl,
        url: url,
        method: method,
        userAgent: userAgent,
        route: route,
        sw: sw,
        cookieNames: cookieNames,
      );
    } on TimeoutException {
      throw ExtensionException(
        'HTTP $method ${url.host}${url.path} 超时（${timeoutMs}ms，'
        '${route.description}，UA: $userAgent）',
      );
    } on ExtensionHttpException catch (e) {
      throw ExtensionException(
        'HTTP $method ${url.host}${url.path} 网络失败'
        '（${route.description}，UA: $userAgent）：${e.message}',
      );
    } catch (e) {
      if (e is ExtensionException) rethrow;
      throw ExtensionException(
        'HTTP $method ${url.host}${url.path} 网络失败'
        '（${route.description}，UA: $userAgent）：$e',
      );
    }
  }

  /// 调用扩展函数，返回 JSON 归一化后的值。JS 在后台 worker
  /// 执行，主线程只发消息收结果；超时熔断销毁 worker。
  /// 超时用 root zone 墙钟 Timer 手动熔断，不用 Future.timeout
  /// （跨 zone 错误传播会被 fake-async 测试区误报未处理）。
  Future<dynamic> call(String functionName, List<dynamic> args) async {
    try {
      return await _callOnce(functionName, args);
    } on ExtensionException catch (e) {
      // worker session 缺失（batch128）：本运行时以为已加载，
      // 但 session 已被更新 dispose/回收拆掉，worker 直接回
      // 「扩展运行时未加载」——JS 根本没执行，重载重试一次
      // 无重复副作用。更新源后首次点详情/目录/正文不再先
      // 失败一次。其它错误（JS 已执行）不重试，原文抛出。
      if (_disposed || !e.message.contains('扩展运行时未加载')) rethrow;
      _log('$functionName 命中已拆 session，自动重载重试一次');
      _teardownWorker();
      return _callOnce(functionName, args);
    }
  }

  Future<dynamic> _callOnce(String functionName, List<dynamic> args) async {
    // 先登记在途再加载（batch117）：_busy 在加载与发送间隙
    // 保持为真，槽位等待者不会把刚加载/刚变空闲的本 worker
    // LRU 抢占掉，导致发送时 worker 已没了。
    final callId = ++_callSeq;
    final completer = Completer<dynamic>();
    // 加载失败/dispose 时 completer 可能在被 await 前被报错，
    // ignore 防未处理异常；后续 await 仍能收到结果/错误。
    completer.future.ignore();
    _pendingCalls[callId] = completer;
    final sw = Stopwatch()..start();
    _touch();
    var timedOut = false;
    final fuse = Zone.root.run(
      () => Timer(callTimeout, () {
        timedOut = true;
        _pendingCalls.remove(callId);
        _log(
          '$functionName 超时（已等 ${callTimeout.inMinutes} 分钟），'
          '已熔断销毁后台 worker，下次调用重新加载',
        );
        _fuseSharedWorker('$functionName 超时熔断');
        if (!completer.isCompleted) {
          completer.completeError(
            ExtensionException(
              '$functionName 超时（已等 ${callTimeout.inMinutes} 分钟，'
              '已熔断后台 worker）',
              extensionId: id,
              functionName: functionName,
            ),
          );
        }
      }),
    );
    try {
      await ensureLoaded();
      if (!timedOut) _sendCall(callId, 'call', functionName, args);
      final value = await completer.future;
      final count = value is List
          ? '${value.length} 条'
          : value is String
          ? '${value.length} 字符'
          : '完成';
      _log('$functionName → $count（${sw.elapsedMilliseconds}ms）');
      return value;
    } catch (e) {
      _pendingCalls.remove(callId);
      if (!timedOut) _log('$functionName 失败：$e');
      rethrow;
    } finally {
      fuse.cancel();
    }
  }

  void _sendCall(int callId, String kind, String name, List<dynamic> args) {
    final port = _sharedPort;
    if (port == null) {
      final completer = _pendingCalls.remove(callId);
      completer?.completeError(
        ExtensionException('扩展后台 worker 不可用', extensionId: id),
      );
      return;
    }
    // args JSON 编码在 worker 做；不可发送的参数退回主侧编码。
    try {
      port.send(['call', id, callId, kind, name, args, false]);
    } on ArgumentError {
      port.send(['call', id, callId, kind, name, jsonEncode(args), true]);
    }
  }

  /// 广播事件给扩展 handler，返回 handler 指令（可为 null）。
  Future<dynamic> emit(String event, Map<String, dynamic> ctx) async {
    // 先登记在途再加载，防槽位等待者抢占（同 call，batch117）。
    final callId = ++_callSeq;
    final completer = Completer<dynamic>();
    // 加载失败/dispose 时 completer 可能在被 await 前被报错，
    // ignore 防未处理异常；后续 await 仍能收到结果/错误。
    completer.future.ignore();
    _pendingCalls[callId] = completer;
    _touch();
    var timedOut = false;
    final fuse = Zone.root.run(
      () => Timer(emitTimeout, () {
        timedOut = true;
        _pendingCalls.remove(callId);
        _log(
          '事件 $event 超时（已等 ${emitTimeout.inMinutes} 分钟），'
          '已熔断销毁后台 worker',
        );
        _fuseSharedWorker('事件 $event 超时熔断');
        if (!completer.isCompleted) {
          completer.completeError(
            ExtensionException('事件 $event 超时', extensionId: id),
          );
        }
      }),
    );
    try {
      await ensureLoaded();
      if (!timedOut) _sendCall(callId, 'emit', event, [ctx]);
      return await completer.future;
    } catch (e) {
      _pendingCalls.remove(callId);
      if (!timedOut) _log('事件 $event 处理失败：$e');
      return null;
    } finally {
      fuse.cancel();
    }
  }

  /// 运行时注册的按钮（moli.ui.addButton）：只读 worker 回传
  /// 的缓存快照，未加载时为空，绝不在 build 里求值 JS。
  List<ExtensionButton> runtimeButtons() => _buttonsCache ?? const [];

  List<ExtensionButton> get buttons => [
    ...extension.config.buttons,
    ...runtimeButtons(),
  ];

  void dispose() {
    _disposed = true;
    _flushLogNotify();
    _teardownWorker(failPendingReason: '扩展运行时已释放');
    _buttonsCache = null;
  }

  /// 导入校验：后台 worker 沙盒执行脚本顶层，提取 config 与
  /// 函数表，不冻 UI。网络禁用；失败抛带 JS 异常原文的
  /// FormatException。占一个 worker 槽位，用完即销毁。
  static Future<ExtensionConfig> extractConfig(
    String script, {
    int executionTimeoutMs = 300000,
  }) async {
    // 注：widget test 里须在 runAsync 内调用（fake-async 区
    // 无法投递 isolate 消息，直接 await 会挂死）。
    final probe = InstalledExtension(
      config: ExtensionConfig(
        id: '__probe_${++_probeSeq}__',
        name: 'probe',
        version: '0',
        type: 'book',
      ),
      script: script,
    );
    final runtime = ExtensionRuntime(
      probe,
      loadStorage: () async => {},
      saveStorage: (_) async {},
      allowNetwork: false,
      executionTimeoutMs: executionTimeoutMs,
    );
    // 先登记查询再加载：_busy 含 pendingQueries，槽位等待者
    // 不会抢占刚加载的探针 worker（batch117）。
    final reqId = ++runtime._callSeq;
    final completer = Completer<dynamic>();
    completer.future.ignore();
    runtime._pendingQueries[reqId] = completer;
    try {
      await runtime.ensureLoaded();
      _sharedPort!.send(['query', runtime.id, reqId, 'config']);
      final decoded = (await completer.future.timeout(
        Duration(milliseconds: executionTimeoutMs) +
            const Duration(seconds: 60),
      ) as Map).cast<String, dynamic>();
      return _configFromDecoded(decoded);
    } on ExtensionException catch (e) {
      throw FormatException(e.message);
    } finally {
      // 加载失败时查询从未发出：先注销登记再 dispose，避免
      // teardown 给无人监听的 completer 报错成未处理异常。
      runtime._pendingQueries.remove(reqId);
      runtime.dispose();
    }
  }

  static ExtensionConfig _configFromDecoded(Map<String, dynamic> decoded) {
    final rawConfig = decoded['config'];
    if (rawConfig is! Map) {
      throw const FormatException('扩展缺少顶层 var config = {...} 声明');
    }
    final config = ExtensionConfig.fromJson(rawConfig.cast<String, dynamic>());
    final fns = (decoded['fns'] as Map).cast<String, dynamic>();
    final required = switch (config.type) {
      'book' ||
      'comic' ||
      'audio' ||
      'video' ||
      'aggregate' => ['search', 'getChapters', 'getContent'],
      'tts' => ['synthesize'],
      _ => ['search', 'getEpisodes', 'getPlayUrl'],
    };
    if (config.categories.isNotEmpty) required.add('explore');
    final missing = [
      for (final f in required)
        if (fns[f] != 'function') f,
    ];
    if (missing.isNotEmpty) {
      throw FormatException('扩展 ${config.name} 缺少必填函数：${missing.join('、')}');
    }
    return config;
  }
}
