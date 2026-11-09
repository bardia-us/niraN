import 'dart:async';
import 'dart:io';
import 'dart:math';

typedef DelayHttpProbe =
    Future<int> Function(Uri target, int proxyPort, Duration timeout);
typedef DelayTrace = void Function(String phase, int elapsedMs, String detail);

const _delayTimeout = -1;
const _delayEof = -3;
const _delayTls = -4;
const _delayFailed = -5;

String windowsDelayStatus(int delay) => switch (delay) {
  _delayEof => 'latencyEof',
  _delayTls => 'latencyTls',
  _delayFailed => 'failed',
  _ when delay > 0 => 'success',
  _ => 'timeout',
};

int _delayError(Object error) {
  if (error is TimeoutException) return _delayTimeout;
  if (isWindowsEarlyClose(error)) return _delayEof;
  return error is HandshakeException ? _delayTls : _delayFailed;
}

bool isWindowsEarlyClose(Object error) {
  final message = switch (error) {
    HttpException(:final message) => message.toLowerCase(),
    HandshakeException(:final message) => message.toLowerCase(),
    _ => '',
  };
  return message.contains('unexpected eof') ||
      message.contains('connection closed before') ||
      message.contains('connection terminated during handshake') ||
      message.trim() == 'eof';
}

/// Retry application traffic while the already-owned Aether path warms up.
Future<int> measureWindowsAetherWhenReady({
  required Future<int> Function(Duration timeout) probe,
  required bool Function() isCurrent,
  required Future<void> cancelled,
  Duration retryPause = const Duration(milliseconds: 400),
}) async {
  const budget = Duration(seconds: 30);
  const maxAttempt = Duration(seconds: 4);
  final watch = Stopwatch()..start();
  final stop = cancelled.then<int>((_) => -2);
  var failure = _delayTimeout;
  while (isCurrent()) {
    final remaining = budget - watch.elapsed;
    if (remaining <= Duration.zero) break;
    final limit = remaining < maxAttempt ? remaining : maxAttempt;
    final result = await Future.any([
      probe(limit).timeout(limit, onTimeout: () => -1),
      stop,
    ]);
    if (!isCurrent() || result == -2) break;
    if (result > 0) return result;
    if (result != _delayTimeout) failure = result;
    final pause = budget - watch.elapsed;
    if (pause <= Duration.zero) break;
    final next = await Future.any([
      Future<int>.delayed(pause < retryPause ? pause : retryPause, () => -1),
      stop,
    ]);
    if (next == -2) break;
  }
  return isCurrent() ? failure : _delayTimeout;
}

/// Give a newly started TUN path one more attempt after an initial timeout.
Future<int> measureWindowsTunStartupDelay({
  required Future<int> Function() probe,
  required bool Function() isCurrent,
  required Future<void> cancelled,
  Duration retryPause = const Duration(milliseconds: 400),
}) async {
  final first = await probe();
  if (first != _delayTimeout || !isCurrent()) return first;
  final shouldRetry = await Future.any([
    Future<bool>.delayed(retryPause, () => true),
    cancelled.then((_) => false),
  ]);
  if (!shouldRetry || !isCurrent()) return first;
  return probe();
}

/// Measures stable proxy latency through one dedicated local Xray proxy.
/// The median of one cold and two warm header timings avoids both cold-start
/// inflation and the artificial near-zero minimum produced by reused sessions.
Future<int> measureWindowsRealDelay({
  required Uri target,
  required int proxyPort,
  required Duration timeout,
  DelayHttpProbe? probe,
  DelayTrace? trace,
  bool exactSuccess = false,
  Future<void>? cancelled,
}) async {
  final total = Stopwatch()..start();
  try {
    trace?.call('dns', total.elapsedMilliseconds, 'delegated_to_xray');
    trace?.call('http_start', total.elapsedMilliseconds, 'three_samples');
    final delay =
        await (probe != null
                ? probe(target, proxyPort, timeout)
                : _probeWithHttpClient(
                    target,
                    proxyPort,
                    timeout,
                    trace,
                    exactSuccess,
                    cancelled,
                  ))
            .timeout(timeout + const Duration(milliseconds: 250));
    trace?.call(
      delay > 0 ? 'complete' : 'failed',
      total.elapsedMilliseconds,
      delay > 0 ? 'ok' : windowsDelayStatus(delay),
    );
    return delay > 0
        ? max(1, delay)
        : delay == 0
        ? _delayFailed
        : delay;
  } on TimeoutException {
    trace?.call('timeout', total.elapsedMilliseconds, 'deadline');
    return -1;
  } on Object catch (error) {
    final result = _delayError(error);
    trace?.call(
      'failed',
      total.elapsedMilliseconds,
      windowsDelayStatus(result),
    );
    return result;
  }
}

Future<int> _probeWithHttpClient(
  Uri target,
  int proxyPort,
  Duration timeout,
  DelayTrace? trace,
  bool exactSuccess,
  Future<void>? cancelled,
) async {
  final client = HttpClient()
    ..connectionTimeout = Duration(
      milliseconds: min(timeout.inMilliseconds, 3000),
    )
    ..idleTimeout = timeout
    ..findProxy = (_) => 'PROXY 127.0.0.1:$proxyPort';
  final total = Stopwatch()..start();
  final samples = <int>[];
  var failure = _delayTimeout;
  var stopped = false;
  void stop() {
    stopped = true;
    client.close(force: true);
  }

  // Only the active Aether probe supplies a cancellation signal. Closing
  // this HTTP client aborts our request while the local proxy keeps running.
  unawaited(cancelled?.then((_) => stop()));
  final deadline = exactSuccess ? Timer(timeout, stop) : null;
  try {
    for (var sample = 0; sample < 3 && !stopped; sample++) {
      final remaining = timeout - total.elapsed;
      if (remaining <= Duration.zero) break;
      // A single transient handshake must not consume the entire test window.
      // Keep enough budget for a retry, as v2rayN does for failed real-delay
      // probes, while retaining three samples for a stable median.
      final attemptsLeft = 3 - sample;
      final fairShareMs = remaining.inMilliseconds ~/ attemptsLeft;
      final attemptTimeout = Duration(
        milliseconds: min(3000, max(1200, fairShareMs)),
      );
      final connectionWatch = Stopwatch()..start();
      try {
        final request = await client.getUrl(target).timeout(attemptTimeout);
        connectionWatch.stop();
        trace?.call(
          'tcp_connection',
          total.elapsedMilliseconds,
          'sample_${sample + 1}_${connectionWatch.elapsedMilliseconds}ms',
        );
        request.followRedirects = !exactSuccess;
        final responseWatch = Stopwatch()..start();
        trace?.call(
          'proxy_request',
          total.elapsedMilliseconds,
          'sample_${sample + 1}',
        );
        final response = await request.close().timeout(attemptTimeout);
        responseWatch.stop();
        trace?.call(
          'response_headers',
          total.elapsedMilliseconds,
          'sample_${sample + 1}_status_${response.statusCode}_${responseWatch.elapsedMilliseconds}ms',
        );
        await response.drain<void>().timeout(attemptTimeout);
        trace?.call(
          'request_complete',
          total.elapsedMilliseconds,
          'sample_${sample + 1}',
        );
        final status = response.statusCode;
        if (exactSuccess
            ? status == 200 || status == 204
            : status >= 200 && status < 400) {
          samples.add(max(1, responseWatch.elapsedMilliseconds));
        } else if (failure == _delayTimeout) {
          failure = _delayFailed;
        }
      } on Object catch (error) {
        final result = _delayError(error);
        if (!stopped &&
            (failure == _delayTimeout ||
                result == _delayEof ||
                (failure == _delayFailed && result == _delayTls))) {
          failure = result;
        }
        trace?.call(
          'sample_failed',
          total.elapsedMilliseconds,
          'sample_${sample + 1}_${error.runtimeType}_budget_${attemptTimeout.inMilliseconds}ms',
        );
      }
      if (sample < 2 && !stopped) {
        final pause = timeout - total.elapsed;
        if (pause > const Duration(milliseconds: 100)) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      }
    }
    if (samples.isEmpty) return failure;
    samples.sort();
    return samples[samples.length ~/ 2];
  } finally {
    deadline?.cancel();
    client.close(force: true);
  }
}
