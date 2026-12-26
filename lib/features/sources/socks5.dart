import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Minimal SOCKS5 client (RFC 1928 + RFC 1929 username/password),
/// enough to tunnel book-source HTTP(S) through a user-configured
/// proxy (批次5 手动代理）。Dart's [HttpClient] cannot speak SOCKS,
/// so the tunnel is built here and handed to it as a ready socket
/// via `connectionFactory` (same seam the network guard uses).
///
/// Scope, deliberately: TCP CONNECT only (no UDP ASSOCIATE, no
/// BIND), no-auth or username/password auth, target sent as a
/// domain name (ATYP=3) so the proxy resolves it — that is the
/// point of a proxy for region-gated sources, and avoids leaking
/// the lookup to local DNS. IP-literal targets use ATYP 1/4.
class Socks5Exception implements Exception {
  Socks5Exception(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Opens a TCP connection to [targetHost]:[targetPort] through the
/// SOCKS5 server at [proxyHost]:[proxyPort]. The returned socket is
/// a plain tunnel: for HTTPS the caller still upgrades TLS on it.
Future<Socket> socks5Connect({
  required String proxyHost,
  required int proxyPort,
  required String targetHost,
  required int targetPort,
  String username = '',
  String password = '',
  Duration timeout = const Duration(seconds: 20),
  Future<Socket> Function(String host, int port)? connector,
}) async {
  final connect =
      connector ?? ((h, p) => Socket.connect(h, p, timeout: timeout));
  final Socket socket;
  try {
    socket = await connect(proxyHost, proxyPort).timeout(timeout);
  } on TimeoutException {
    throw Socks5Exception('连接 SOCKS5 代理超时，请检查代理地址与端口');
  } on SocketException {
    throw Socks5Exception('无法连接 SOCKS5 代理，请检查代理是否已开启');
  }
  try {
    final reader = _SocketReader(socket);
    final useAuth = username.isNotEmpty;
    // Greeting: VER=5, methods = [no-auth] or [no-auth, user/pass].
    socket.add(<int>[5, useAuth ? 2 : 1, 0, if (useAuth) 2]);
    await socket.flush();
    final greeting = await reader.read(2, timeout);
    if (greeting[0] != 5) {
      throw Socks5Exception('代理不是 SOCKS5 协议（版本 ${greeting[0]}）');
    }
    final method = greeting[1];
    if (method == 0xFF) {
      throw Socks5Exception(
        useAuth ? 'SOCKS5 代理拒绝了提供的认证方式' : 'SOCKS5 代理需要账号密码',
      );
    }
    if (method == 2) {
      if (!useAuth) throw Socks5Exception('SOCKS5 代理需要账号密码');
      final user = utf8.encode(username);
      final pass = utf8.encode(password);
      if (user.length > 255 || pass.length > 255) {
        throw Socks5Exception('SOCKS5 账号或密码过长');
      }
      socket.add(<int>[1, user.length, ...user, pass.length, ...pass]);
      await socket.flush();
      final auth = await reader.read(2, timeout);
      if (auth[1] != 0) throw Socks5Exception('SOCKS5 账号或密码不正确');
    } else if (method != 0) {
      throw Socks5Exception('SOCKS5 代理要求不支持的认证方式（$method）');
    }

    // CONNECT request.
    final request = <int>[5, 1, 0];
    final literal = InternetAddress.tryParse(targetHost);
    if (literal != null && literal.rawAddress.length == 4) {
      request
        ..add(1)
        ..addAll(literal.rawAddress);
    } else if (literal != null) {
      request
        ..add(4)
        ..addAll(literal.rawAddress);
    } else {
      final hostBytes = utf8.encode(targetHost);
      if (hostBytes.isEmpty || hostBytes.length > 255) {
        throw Socks5Exception('目标主机名不正确');
      }
      request
        ..add(3)
        ..add(hostBytes.length)
        ..addAll(hostBytes);
    }
    request
      ..add((targetPort >> 8) & 0xFF)
      ..add(targetPort & 0xFF);
    socket.add(request);
    await socket.flush();

    final head = await reader.read(4, timeout);
    if (head[0] != 5) throw Socks5Exception('SOCKS5 代理响应不正确');
    final reply = head[1];
    if (reply != 0) {
      throw Socks5Exception('SOCKS5 代理连接目标失败：${_replyText(reply)}');
    }
    final atyp = head[3];
    final int boundLength;
    if (atyp == 1) {
      boundLength = 4;
    } else if (atyp == 4) {
      boundLength = 16;
    } else if (atyp == 3) {
      boundLength = (await reader.read(1, timeout))[0];
    } else {
      throw Socks5Exception('SOCKS5 代理响应不正确');
    }
    await reader.read(boundLength + 2, timeout);
    return reader.detach();
  } catch (_) {
    socket.destroy();
    rethrow;
  }
}

String _replyText(int code) => switch (code) {
  1 => '代理内部错误',
  2 => '代理规则不允许连接该目标',
  3 => '网络不可达',
  4 => '目标主机不可达',
  5 => '目标拒绝连接',
  6 => '连接超时（TTL 过期）',
  7 => '代理不支持该命令',
  8 => '代理不支持该地址类型',
  _ => '错误码 $code',
};

/// Buffers socket bytes during the handshake, then hands over a
/// [Socket] whose stream starts with any leftover bytes. A raw
/// [Socket] stream can only be listened to once, so after we read
/// the handshake from it we must wrap it for [HttpClient].
class _SocketReader {
  _SocketReader(this._socket) {
    _subscription = _socket.listen(
      (chunk) {
        _buffer.add(chunk);
        _pump();
      },
      onError: (Object error, StackTrace stack) {
        _error = error;
        _pump();
      },
      onDone: () {
        _done = true;
        _pump();
      },
    );
  }

  final Socket _socket;
  late final StreamSubscription<Uint8List> _subscription;
  final BytesBuilder _buffer = BytesBuilder(copy: false);
  final List<({int count, Completer<Uint8List> completer})> _waiters =
      <({int count, Completer<Uint8List> completer})>[];
  Object? _error;
  bool _done = false;
  bool _detached = false;

  void _pump() {
    while (_waiters.isNotEmpty) {
      final waiter = _waiters.first;
      if (_buffer.length >= waiter.count) {
        final all = _buffer.takeBytes();
        final head = Uint8List.sublistView(all, 0, waiter.count);
        if (all.length > waiter.count) {
          _buffer.add(Uint8List.sublistView(all, waiter.count));
        }
        _waiters.removeAt(0);
        waiter.completer.complete(Uint8List.fromList(head));
      } else if (_error != null) {
        _waiters.removeAt(0);
        waiter.completer.completeError(Socks5Exception('SOCKS5 代理连接中断'));
      } else if (_done) {
        _waiters.removeAt(0);
        waiter.completer.completeError(Socks5Exception('SOCKS5 代理提前关闭了连接'));
      } else {
        return;
      }
    }
  }

  Future<Uint8List> read(int count, Duration timeout) {
    final completer = Completer<Uint8List>();
    _waiters.add((count: count, completer: completer));
    _pump();
    return completer.future.timeout(
      timeout,
      onTimeout: () => throw Socks5Exception('SOCKS5 代理握手超时'),
    );
  }

  /// Stops handshake buffering and returns the tunnel socket.
  Socket detach() {
    _detached = true;
    final leftover = _buffer.takeBytes();
    final controller = StreamController<Uint8List>();
    if (leftover.isNotEmpty) controller.add(leftover);
    _subscription.onData(controller.add);
    _subscription.onError(controller.addError);
    _subscription.onDone(controller.close);
    return _TunnelSocket(_socket, controller, _subscription);
  }

  bool get detached => _detached;
}

/// [Socket] facade over the real socket with a replaced read stream
/// (handshake leftover + forwarded bytes). Writes go straight through.
class _TunnelSocket extends Stream<Uint8List> implements Socket {
  _TunnelSocket(this._inner, this._controller, this._subscription);

  final Socket _inner;
  final StreamController<Uint8List> _controller;
  final StreamSubscription<Uint8List> _subscription;

  @override
  StreamSubscription<Uint8List> listen(
    void Function(Uint8List event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => _controller.stream.listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  InternetAddress get address => _inner.address;
  @override
  int get port => _inner.port;
  @override
  InternetAddress get remoteAddress => _inner.remoteAddress;
  @override
  int get remotePort => _inner.remotePort;

  @override
  bool setOption(SocketOption option, bool enabled) =>
      _inner.setOption(option, enabled);

  @override
  Uint8List getRawOption(RawSocketOption option) => _inner.getRawOption(option);

  @override
  void setRawOption(RawSocketOption option) => _inner.setRawOption(option);

  @override
  void destroy() {
    unawaited(_subscription.cancel());
    _inner.destroy();
    if (!_controller.isClosed) unawaited(_controller.close());
  }

  @override
  Future<Socket> close() async {
    await _inner.close();
    return this;
  }

  @override
  Future<void> get done => _inner.done;

  @override
  Encoding get encoding => _inner.encoding;
  @override
  set encoding(Encoding value) => _inner.encoding = value;

  @override
  void add(List<int> data) => _inner.add(data);
  @override
  void addError(Object error, [StackTrace? stackTrace]) =>
      _inner.addError(error, stackTrace);
  @override
  Future<void> addStream(Stream<List<int>> stream) => _inner.addStream(stream);
  @override
  Future<void> flush() => _inner.flush();
  @override
  void write(Object? object) => _inner.write(object);
  @override
  void writeAll(Iterable<dynamic> objects, [String separator = '']) =>
      _inner.writeAll(objects, separator);
  @override
  void writeCharCode(int charCode) => _inner.writeCharCode(charCode);
  @override
  void writeln([Object? object = '']) => _inner.writeln(object);
}
