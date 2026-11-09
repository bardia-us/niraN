import 'dart:async';

import 'package:flutter/material.dart';

import '../platform/nirang_native.dart';
import 'glass_dialog.dart';

String windowsConnectionCheckTitle(BuildContext context) =>
    Localizations.localeOf(context).languageCode == 'fa'
    ? 'بررسی اتصال'
    : 'Connection check';

class WindowsConnectionDiagnosticsDialog extends StatefulWidget {
  const WindowsConnectionDiagnosticsDialog({super.key});

  @override
  State<WindowsConnectionDiagnosticsDialog> createState() =>
      _WindowsConnectionDiagnosticsDialogState();
}

class _WindowsConnectionDiagnosticsDialogState
    extends State<WindowsConnectionDiagnosticsDialog> {
  static const _names = ['network', 'core', 'tcp', 'https'];
  static int _nextRequest = 0;

  final _rows = <String, Map>{};
  String? _requestId;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_check());
  }

  Future<void> _check() async {
    final id = 'home-connection-${++_nextRequest}';
    setState(() {
      _requestId = id;
      _error = null;
      _rows.clear();
    });
    try {
      final result = await NirangNative.diagnoseConnection(requestId: id);
      if (!mounted || _requestId != id) return;
      setState(() {
        if (result['stale'] == true) {
          _error = 'stale';
        } else if (result['cancelled'] == true) {
          _error = 'cancelled';
        } else if (result['rows'] case final List rows) {
          for (final row in rows) {
            if (row is Map && _names.contains(row['name'])) {
              _rows[row['name'] as String] = row;
            }
          }
        }
      });
    } on Object {
      if (mounted && _requestId == id) setState(() => _error = 'failed');
    } finally {
      if (mounted && _requestId == id) setState(() => _requestId = null);
    }
  }

  void _cancel() {
    final id = _requestId;
    if (id == null) return;
    unawaited(NirangNative.cancelConnectionDiagnosis(requestId: id));
  }

  @override
  void dispose() {
    _cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final fa = Localizations.localeOf(context).languageCode == 'fa';
    final running = _requestId != null;
    final error = switch (_error) {
      'stale' =>
        fa
            ? 'اتصال عوض شد. دوباره بررسی کن.'
            : 'The connection changed. Please retry.',
      'cancelled' => fa ? 'بررسی لغو شد.' : 'Check cancelled.',
      'failed' => fa ? 'بررسی کامل نشد.' : 'The check could not finish.',
      _ => null,
    };
    return NirangAlertDialog(
      icon: const Icon(Icons.troubleshoot_rounded),
      title: Text(windowsConnectionCheckTitle(context)),
      content: SizedBox(
        width: 390,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final name in _names)
              WindowsConnectionDiagnosticRow(
                name: name,
                row: _rows[name],
                loading: running,
              ),
            if (error != null) Text(error),
          ],
        ),
      ),
      actions: [
        SizedBox(
          width: double.infinity,
          child: OverflowBar(
            textDirection: TextDirection.ltr,
            alignment: MainAxisAlignment.spaceBetween,
            overflowAlignment: OverflowBarAlignment.end,
            overflowSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: running ? null : _check,
                icon: const Icon(Icons.refresh_rounded),
                label: Text(fa ? 'تلاش دوباره' : 'Retry'),
              ),
              TextButton(
                style: TextButton.styleFrom(
                  minimumSize: const Size(96, 48),
                  shape: const StadiumBorder(),
                ),
                onPressed: running
                    ? _cancel
                    : () => Navigator.of(context).pop(),
                child: Text(
                  running ? (fa ? 'لغو' : 'Cancel') : (fa ? 'بستن' : 'Close'),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class WindowsConnectionDiagnosticRow extends StatelessWidget {
  const WindowsConnectionDiagnosticRow({
    super.key,
    required this.name,
    this.row,
    this.loading = false,
  });

  final String name;
  final Map? row;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final fa = Localizations.localeOf(context).languageCode == 'fa';
    final theme = Theme.of(context);
    final title = switch (name) {
      'network'
          when const {
            'tun_route_ok',
            'tun_route_failed',
          }.contains(row?['detail']) =>
        fa ? 'HTTPS مسیر ویندوز با TUN' : 'Windows HTTPS with TUN active',
      'network' =>
        fa ? 'HTTPS مستقیم · بدون پروکسی' : 'Direct HTTPS · no proxy',
      'core' => fa ? 'هستهٔ اتصال' : 'Connection core',
      'tcp' => fa ? 'TCP از مسیر هسته' : 'TCP via the core',
      _ => fa ? 'HTTPS از مسیر هسته' : 'HTTPS via the core',
    };
    final (icon, color) = switch (row?['status']) {
      'pass' => (Icons.check_circle_outline_rounded, theme.colorScheme.primary),
      'fail' => (Icons.error_outline_rounded, theme.colorScheme.error),
      _ => (Icons.help_outline_rounded, theme.colorScheme.onSurfaceVariant),
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox.square(
            dimension: 24,
            child: loading
                ? const Padding(
                    padding: EdgeInsets.all(3),
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Icon(icon, color: color, size: 21),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: theme.textTheme.titleSmall),
                const SizedBox(height: 3),
                Text(
                  loading
                      ? (fa ? 'در حال بررسی…' : 'Checking…')
                      : _detail(row?['detail'], fa),
                ),
                if (row?['ms'] case final int ms)
                  Text('$ms ms', textDirection: TextDirection.ltr),
              ],
            ),
          ),
        ],
      ),
    );
  }

  static String _detail(Object? code, bool fa) {
    final (english, persian) = switch (code) {
      'direct_https_ok' => (
        'Google HTTPS responded on the Windows route without an HTTP proxy.',
        'گوگل از مسیر ویندوز و بدون پروکسی HTTP پاسخ داد.',
      ),
      'direct_https_failed' => (
        'Direct Google HTTPS failed. This check covers one destination.',
        'HTTPS مستقیم گوگل موفق نبود. این بررسی فقط یک مقصد را می‌سنجد.',
      ),
      'tun_route_ok' => (
        'Google HTTPS replied without the system proxy while TUN was active.',
        'با TUN فعال، گوگل بدون پروکسی سیستم پاسخ داد.',
      ),
      'tun_route_failed' => (
        'Google HTTPS did not respond on the Windows route with TUN active.',
        'با TUN فعال، گوگل از مسیر ویندوز پاسخ نداد.',
      ),
      'direct_unknown' => (
        'A direct physical route could not be verified.',
        'مسیر مستقیم شبکهٔ اولیه قابل تأیید نبود.',
      ),
      'core_running' => (
        'The active core is running.',
        'هستهٔ فعال در حال اجراست.',
      ),
      'core_missing' => (
        'The active core has stopped.',
        'هستهٔ فعال متوقف شده.',
      ),
      'core_error' => ('The last connection failed.', 'اتصال قبلی خطا داده.'),
      'core_unknown' => (
        'The core status is unavailable.',
        'وضعیت هسته مشخص نیست.',
      ),
      'disconnected' => (
        'Connect to check the core.',
        'برای بررسی هسته وصل شو.',
      ),
      'busy' => (
        'A connection change is in progress.',
        'اتصال در حال تغییر است.',
      ),
      'no_probe_input' => (
        'A local proxy port was unavailable.',
        'درگاه پروکسی محلی در دسترس نبود.',
      ),
      'tcp_ok' => (
        'The active proxy accepted a TCP CONNECT for Google.',
        'پروکسی فعال درخواست TCP CONNECT به گوگل را پذیرفت.',
      ),
      'tcp_failed' => (
        'The proxy did not establish CONNECT.',
        'درخواست CONNECT در پروکسی موفق نبود.',
      ),
      'tcp_unavailable' => (
        'HTTPS was skipped after the TCP check failed.',
        'چون بررسی TCP موفق نبود، HTTPS اجرا نشد.',
      ),
      'https_ok' => (
        'Google HTTPS responded with a verified certificate.',
        'گوگل با HTTPS و گواهی معتبر پاسخ داد.',
      ),
      'https_failed' => (
        'The expected Google HTTPS response did not arrive.',
        'پاسخ مورد انتظار HTTPS از گوگل نرسید.',
      ),
      'timeout' => ('The probe timed out.', 'مهلت بررسی تمام شد.'),
      'unexpected_eof' => (
        'EOF: the connection closed before the response arrived.',
        'EOF: اتصال قبل از دریافت پاسخ کامل بسته شد.',
      ),
      'tls_failed' => ('TLS verification failed.', 'تأیید TLS ناموفق بود.'),
      'proxy_unreachable' => (
        'The local proxy is unreachable.',
        'پروکسی محلی در دسترس نیست.',
      ),
      _ => ('No result.', 'نتیجه‌ای ثبت نشده.'),
    };
    return fa ? persian : english;
  }
}
