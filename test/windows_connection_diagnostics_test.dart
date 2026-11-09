import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:niran/platform/windows/windows_connection_diagnostics.dart';

void main() {
  test(
    'unbound TUN leaves direct evidence unknown without sending a request',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      var requests = 0;
      server.listen((request) {
        requests++;
        unawaited(request.response.close());
      });
      final result =
          await WindowsConnectionDiagnostics(
            target: Uri.parse('http://127.0.0.1:${server.port}/generate_204'),
          ).check(
            state: 'connected',
            canCheckDirect: false,
            readCore: () async => false,
            httpProxyPort: 0,
            isCurrent: () => true,
          );
      expect((result['rows']! as List).first, {
        'name': 'network',
        'status': 'unknown',
        'detail': 'direct_unknown',
      });
      expect((result['rows']! as List)[1], {
        'name': 'core',
        'status': 'fail',
        'detail': 'core_missing',
      });
      expect(requests, 0);
    },
  );

  test('direct check accepts only the expected 204 response', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    var status = 204;
    server.listen((request) {
      request.response.statusCode = status;
      unawaited(request.response.close());
    });
    final diagnostics = WindowsConnectionDiagnostics(
      target: Uri.parse('http://127.0.0.1:${server.port}/generate_204'),
    );
    Future<Map<String, Object?>> check({bool tun = false}) => diagnostics.check(
      state: 'disconnected',
      canCheckDirect: !tun,
      checkTunRoute: tun,
      readCore: () async => throw StateError('unexpected core query'),
      httpProxyPort: 0,
      isCurrent: () => true,
    );

    var rows = (await check())['rows']! as List;
    expect(rows.first['detail'], 'direct_https_ok');
    status = 200;
    rows = (await check())['rows']! as List;
    expect(rows.first['detail'], 'direct_https_failed');
    rows = (await check(tun: true))['rows']! as List;
    expect(rows.first['detail'], 'tun_route_failed');
    status = 204;
    rows = (await check(tun: true))['rows']! as List;
    expect(rows.first['detail'], 'tun_route_ok');
  });

  test('TUN route check allows a slow successful HTTPS response', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      await Future<void>.delayed(const Duration(milliseconds: 350));
      request.response.statusCode = HttpStatus.noContent;
      await request.response.close();
    });
    final diagnostics = WindowsConnectionDiagnostics(
      target: Uri.parse('http://127.0.0.1:${server.port}/generate_204'),
      deadline: const Duration(milliseconds: 150),
    );
    Future<Object?> check({required bool tun}) async {
      final result = await diagnostics.check(
        state: 'disconnected',
        canCheckDirect: !tun,
        checkTunRoute: tun,
        readCore: () async => false,
        httpProxyPort: 0,
        isCurrent: () => true,
      );
      return (result['rows'] as List).first['detail'];
    }

    expect(await check(tun: true), 'tun_route_ok');
    expect(await check(tun: false), 'timeout');
  });

  test('proxy TCP reports CONNECT rejection and skips HTTPS', () async {
    final proxy = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(proxy.close);
    final request = Completer<String>();
    proxy.listen((socket) {
      addTearDown(socket.destroy);
      socket.listen((bytes) {
        if (!request.isCompleted) request.complete(String.fromCharCodes(bytes));
        socket.write('HTTP/1.1 502 Bad Gateway\r\n\r\n');
      });
    });

    final result = await WindowsConnectionDiagnostics().check(
      state: 'connected',
      canCheckDirect: false,
      readCore: () async => true,
      httpProxyPort: proxy.port,
      isCurrent: () => true,
    );
    expect(await request.future, startsWith('CONNECT www.google.com:443 '));
    final rows = result['rows']! as List;
    expect(rows[2]['detail'], 'tcp_failed');
    expect(rows[3]['detail'], 'tcp_unavailable');
  });

  test('CONNECT ending before a status line reports EOF', () async {
    final proxy = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(proxy.close);
    proxy.listen((socket) {
      addTearDown(socket.destroy);
      socket.listen((_) {
        unawaited(socket.close());
      });
    });
    final result = await WindowsConnectionDiagnostics().check(
      state: 'connected',
      canCheckDirect: false,
      readCore: () async => true,
      httpProxyPort: proxy.port,
      isCurrent: () => true,
    );
    final rows = result['rows']! as List;
    expect(rows[2]['detail'], 'unexpected_eof');
    expect(rows[3]['detail'], 'tcp_unavailable');
  });

  test('cancelling during CONNECT closes only the probe socket', () async {
    final proxy = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(proxy.close);
    final received = Completer<void>();
    final closed = Completer<void>();
    proxy.listen((socket) {
      addTearDown(socket.destroy);
      socket.listen((_) {
        if (!received.isCompleted) received.complete();
      }, onDone: closed.complete);
    });
    final diagnostics = WindowsConnectionDiagnostics();
    final pending = diagnostics.check(
      requestId: 'local-proxy',
      state: 'connected',
      canCheckDirect: false,
      readCore: () async => true,
      httpProxyPort: proxy.port,
      isCurrent: () => true,
    );
    await received.future.timeout(const Duration(seconds: 2));
    diagnostics.cancel(requestId: 'local-proxy');
    expect(await pending, {'cancelled': true, 'rows': []});
    await closed.future.timeout(const Duration(seconds: 2));
  });

  test('cancel is request scoped and retry discards stale evidence', () async {
    final diagnostics = WindowsConnectionDiagnostics();
    final stalled = Completer<bool?>();
    final pending = diagnostics.check(
      requestId: 'old',
      state: 'connected',
      canCheckDirect: false,
      readCore: () => stalled.future,
      httpProxyPort: 0,
      isCurrent: () => true,
    );
    diagnostics.cancel(requestId: 'someone-else');
    var completed = false;
    unawaited(pending.then((_) => completed = true));
    await Future<void>.delayed(Duration.zero);
    expect(completed, isFalse);

    diagnostics.cancel(requestId: 'old');
    expect(await pending, {'cancelled': true, 'rows': []});
    final retry = await diagnostics.check(
      requestId: 'new',
      state: 'connected',
      canCheckDirect: false,
      readCore: () async => true,
      httpProxyPort: 0,
      isCurrent: () => false,
    );
    expect(retry, {'stale': true, 'rows': []});
    stalled.complete(true);
  });
}
