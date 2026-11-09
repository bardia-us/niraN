import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'windows_real_delay.dart';

typedef _Row = Map<String, Object?>;

/// Independent read-only evidence for Home and Feedback. Only the probe's
/// sockets are owned here, so cancel and retry cannot affect a live Core.
final class WindowsConnectionDiagnostics {
  WindowsConnectionDiagnostics({
    Uri? target,
    this.deadline = const Duration(seconds: 3),
  }) : _target = target ?? Uri.https('www.google.com', '/generate_204');

  final Uri _target;
  final Duration deadline;
  static const _tunRouteDeadline = Duration(seconds: 10);
  _CheckOperation? _active;
  static const _cancelled = <String, Object?>{
    'cancelled': true,
    'rows': <_Row>[],
  };

  Future<Map<String, Object?>> check({
    String? requestId,
    required String state,
    required bool canCheckDirect,
    bool checkTunRoute = false,
    required Future<bool?> Function() readCore,
    required int httpProxyPort,
    required bool Function() isCurrent,
  }) async {
    cancel();
    final run = _CheckOperation(requestId);
    _active = run;
    try {
      return await Future.any([
        _check(
          run,
          state: state,
          canCheckDirect: canCheckDirect,
          checkTunRoute: checkTunRoute,
          readCore: readCore,
          proxyPort: httpProxyPort,
          isCurrent: isCurrent,
        ),
        run.cancelled.future.then((_) => _cancelled),
      ]);
    } finally {
      if (identical(_active, run)) _active = null;
      if (!run.cancelled.isCompleted) run.cancel();
    }
  }

  void cancel({String? requestId}) {
    final active = _active;
    if (active == null || (requestId != null && active.id != requestId)) {
      return;
    }
    _active = null;
    active.cancel();
  }

  Future<Map<String, Object?>> _check(
    _CheckOperation run, {
    required String state,
    required bool canCheckDirect,
    bool checkTunRoute = false,
    required Future<bool?> Function() readCore,
    required int proxyPort,
    required bool Function() isCurrent,
  }) async {
    const stale = <String, Object?>{'stale': true, 'rows': <_Row>[]};
    if (!isCurrent()) return stale;
    final network = checkTunRoute || canCheckDirect
        ? _https(run, timeout: checkTunRoute ? _tunRouteDeadline : null).then(
            (row) => checkTunRoute
                ? {
                    ...row,
                    "detail": row["status"] == "pass"
                        ? "tun_route_ok"
                        : "tun_route_failed",
                  }
                : row,
          )
        : Future.value(_row('network', 'unknown', 'direct_unknown'));
    final core = await _core(state, readCore);
    if (run.cancelled.isCompleted) return _cancelled;
    if (!isCurrent()) return stale;

    var tcp = _row('tcp', 'unknown', 'not_tested');
    var https = _row('https', 'unknown', 'not_tested');
    if (core['status'] == 'pass') {
      if (proxyPort < 1 || proxyPort > 65535) {
        tcp = _row('tcp', 'unknown', 'no_probe_input');
        https = _row('https', 'unknown', 'no_probe_input');
      } else {
        tcp = await _tcp(run, proxyPort);
        if (run.cancelled.isCompleted) return _cancelled;
        if (!isCurrent()) return stale;
        https = tcp['status'] == 'pass'
            ? await _https(run, proxyPort: proxyPort)
            : _row('https', 'unknown', 'tcp_unavailable');
      }
    }
    final direct = await network;
    if (run.cancelled.isCompleted) return _cancelled;
    if (!isCurrent()) return stale;
    return {
      'rows': [direct, core, tcp, https],
    };
  }

  Future<_Row> _core(String state, Future<bool?> Function() readCore) async {
    if (state == 'error') return _row('core', 'fail', 'core_error');
    if (state != 'connected') {
      return _row(
        'core',
        'unknown',
        state == 'disconnected' ? 'disconnected' : 'busy',
      );
    }
    bool? running;
    try {
      running = await readCore().timeout(deadline);
    } on Object {
      // The host query is advisory; an unavailable response does not mean stopped.
    }
    return switch (running) {
      true => _row('core', 'pass', 'core_running'),
      false => _row('core', 'fail', 'core_missing'),
      null => _row('core', 'unknown', 'core_unknown'),
    };
  }

  Future<_Row> _tcp(_CheckOperation run, int proxyPort) async {
    final elapsed = Stopwatch()..start();
    Socket? socket;
    void close() => socket?.destroy();

    Future<bool> connect() async {
      final local = await Socket.connect(
        InternetAddress.loopbackIPv4,
        proxyPort,
        timeout: deadline,
      );
      if (run.cancelled.isCompleted || elapsed.elapsed >= deadline) {
        local.destroy();
        throw TimeoutException('Connection check ended');
      }
      socket = local;
      final authority = '${_target.host}:${_target.port}';
      local.write('CONNECT $authority HTTP/1.1\r\nHost: $authority\r\n\r\n');
      final line = <int>[];
      await for (final chunk in local) {
        for (final byte in chunk) {
          if (byte == 10) {
            final status = ascii.decode(line, allowInvalid: true).split(' ');
            return status.length >= 2 &&
                status.first.startsWith('HTTP/1.') &&
                status[1] == '200';
          }
          line.add(byte);
          if (line.length > 1024) return false;
        }
      }
      throw const HttpException(
        'Connection closed before full header was received',
      );
    }

    run.closers.add(close);
    try {
      final accepted = await connect().timeout(deadline);
      return accepted
          ? _row('tcp', 'pass', 'tcp_ok', elapsed)
          : _row('tcp', 'fail', 'tcp_failed');
    } on TimeoutException {
      return _row('tcp', 'fail', 'timeout');
    } on SocketException {
      return _row(
        'tcp',
        'fail',
        socket == null ? 'proxy_unreachable' : 'tcp_failed',
      );
    } on Object catch (error) {
      return _row(
        'tcp',
        'fail',
        isWindowsEarlyClose(error) ? 'unexpected_eof' : 'tcp_failed',
      );
    } finally {
      run.closers.remove(close);
      close();
    }
  }

  Future<_Row> _https(
    _CheckOperation run, {
    int? proxyPort,
    Duration? timeout,
  }) async {
    final limit = timeout ?? deadline;
    final direct = proxyPort == null;
    final name = direct ? 'network' : 'https';
    final elapsed = Stopwatch()..start();
    final client = HttpClient()
      ..connectionTimeout = limit
      ..findProxy = (_) => direct ? 'DIRECT' : 'PROXY 127.0.0.1:$proxyPort';
    void close() => client.close(force: true);

    Future<int> readStatus() async {
      final request = await client.getUrl(_target);
      request.followRedirects = false;
      return (await request.close()).statusCode;
    }

    run.closers.add(close);
    try {
      final status = await readStatus().timeout(limit);
      return status == HttpStatus.noContent
          ? _row(name, 'pass', direct ? 'direct_https_ok' : 'https_ok', elapsed)
          : _row(name, 'fail', direct ? 'direct_https_failed' : 'https_failed');
    } on Object catch (error) {
      final detail = isWindowsEarlyClose(error)
          ? 'unexpected_eof'
          : switch (error) {
              TimeoutException() => 'timeout',
              HandshakeException() => 'tls_failed',
              _ => direct ? 'direct_https_failed' : 'https_failed',
            };
      return _row(name, 'fail', detail);
    } finally {
      run.closers.remove(close);
      close();
    }
  }

  static _Row _row(
    String name,
    String status,
    String detail, [
    Stopwatch? elapsed,
  ]) => {
    'name': name,
    'status': status,
    'detail': detail,
    if (elapsed != null) 'ms': elapsed.elapsedMilliseconds.clamp(1, 60000),
  };
}

final class _CheckOperation {
  _CheckOperation(this.id);

  final String? id;
  final cancelled = Completer<void>();
  final closers = <void Function()>{};

  void cancel() {
    cancelled.complete();
    for (final close in closers.toList(growable: false)) {
      close();
    }
    closers.clear();
  }
}
