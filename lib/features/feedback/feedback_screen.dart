import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/diagnostics.dart';
import '../../core/platform/nirang_native.dart';
import '../../core/ui_lag_capture.dart';
import '../../core/widgets/detail_page_header.dart';
import '../../core/widgets/live_liquid_glass.dart';
import '../vpn/app_controller.dart';

const feedbackRoute = '/feedback';

String feedbackLabel(BuildContext context) =>
    Localizations.localeOf(context).languageCode == 'fa'
    ? 'ارسال بازخورد و گزارش مشکل'
    : 'Send feedback or report an issue';

void openFeedback() {
  if (NirangDiagnostics.currentRoute != feedbackRoute) {
    nirangNavigatorKey.currentState?.pushNamed(feedbackRoute);
  }
}

class FeedbackScreen extends ConsumerStatefulWidget {
  const FeedbackScreen({super.key});

  @override
  ConsumerState<FeedbackScreen> createState() => _FeedbackScreenState();
}

class _FeedbackScreenState extends ConsumerState<FeedbackScreen> {
  static String _draft = '';
  static Map<String, Object?>? _diagnostics;
  static String? _lastPayload, _lastId;
  static final _capture = UiLagCapture.instance;

  late final _message = TextEditingController(text: _draft);
  String? _requestId, _attachmentId, _error;
  bool _sending = false, _sent = false;
  bool get _busy => _sending || _requestId != null;

  String _s(String en, String fa) =>
      Localizations.localeOf(context).languageCode == 'fa' ? fa : en;

  static String _newId() {
    final random = Random.secure();
    final bytes = List.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final h = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '${h.substring(0, 8)}-${h.substring(8, 12)}-'
        '${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}';
  }

  @override
  void dispose() {
    final id = _requestId;
    if (id != null) NirangNative.cancelConnectionDiagnosis(requestId: id);
    _message.dispose();
    super.dispose();
  }

  Future<void> _diagnose() async {
    final state = ref.read(appControllerProvider).asData?.value;
    final requestId = _newId();
    setState(() {
      _error = null;
      _requestId = requestId;
      _sent = false;
    });
    try {
      final version = await NirangNative.feedbackAppVersion();
      if (!mounted) return;
      final response = await NirangNative.diagnoseConnection(
        requestId: requestId,
      );
      if (!mounted || response['cancelled'] == true) return;
      final rows = (response['rows'] as List?)?.whereType<Map>().toList() ?? [];
      const states = {
        'disconnected',
        'preparing',
        'connecting',
        'connected',
        'restarting',
        'switching',
        'reconnecting',
        'stopping',
        'error',
      };
      final connection = state?.connection.state ?? 'disconnected';
      _diagnostics = {
        'metadata': {
          'app': 'niraN ${version.isEmpty ? 'unknown' : version}',
          'state': states.contains(connection) ? connection : 'error',
          'network': 'other',
        },
        'rows': [
          for (final row in rows)
            {
              'name': row['name'],
              'detail': row['detail'],
              'status': row['status'],
              'ms': row['ms'],
            },
        ],
        'stale': response['stale'] == true,
      };
    } on Object {
      if (mounted) {
        _error = _s('Connection check failed.', 'بررسی اتصال انجام نشد.');
      }
    } finally {
      if (mounted) setState(() => _requestId = null);
    }
  }

  void _startCapture() {
    final state = ref.read(appControllerProvider).asData?.value;
    _capture.start(
      view: View.of(context),
      performanceMode: state?.settings.performanceMode ?? false,
      glassReady: liveGlassReady,
    );
    if (_capture.active) Navigator.pop(context);
  }

  Map<String, Object?> _content() => {
    'message': _message.text.trim(),
    if (_diagnostics != null) 'diagnostics': _diagnostics,
    if (_capture.result != null) 'ui_metrics': _capture.result,
  };

  Future<void> _send() async {
    final server = ref.read(appControllerProvider).asData?.value.selectedServer;
    final report = _content();
    final attachmentId = server?.id == _attachmentId ? _attachmentId : null;
    if (utf8.encode(_message.text.trim()).length > 4000) {
      setState(
        () => _error = _s(
          'The message exceeds 4,000 bytes. Shorten it and try again.',
          'پیام از ۴۰۰۰ بایت بیشتر است. کوتاه‌ترش کن و دوباره بفرست.',
        ),
      );
      return;
    }
    setState(() {
      _error = null;
      _sending = true;
    });
    try {
      if (attachmentId != null) {
        if (server == null || server.id != attachmentId) {
          throw const FormatException('Selected profile changed');
        }
        final config = await NirangNative.exportServerShareLink(server.id);
        if (config.isEmpty || utf8.encode(config).length > 65536) {
          throw const FormatException('Selected profile cannot be attached');
        }
        final protocol = server.protocol.toLowerCase();
        const kinds = {'xray', 'sing-box', 'aether'};
        report['selected_server'] = {
          'id': server.id,
          'name': server.name,
          'protocol': RegExp(r'^[a-z0-9_-]{1,32}$').hasMatch(protocol)
              ? protocol
              : 'custom',
          'core': kinds.contains(server.profileKind)
              ? server.profileKind
              : 'unknown',
        };
        report['selected_config'] = config;
      }
      final digest = sha256.convert(utf8.encode(jsonEncode(report))).toString();
      if (_lastPayload != digest || _lastId == null) {
        _lastPayload = digest;
        _lastId = _newId();
      }
      await NirangNative.submitFeedback({'report_id': _lastId, ...report});
      _lastPayload = _lastId = null;
      _diagnostics = null;
      _capture.clear();
      _draft = '';
      _attachmentId = null;
      if (mounted) {
        _message.clear();
        _sent = true;
      }
    } on Object {
      if (mounted) {
        _error = _s(
          'Could not send the report. You can retry or copy it.',
          'ارسال انجام نشد. می‌تونی دوباره تلاش کنی یا گزارش رو کپی کنی.',
        );
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final selected = ref.watch(
      appControllerProvider.select(
        (value) => value.asData?.value.selectedServer,
      ),
    );
    return PopScope(
      canPop: !_sending,
      child: Scaffold(
        appBar: DetailPageHeader(title: feedbackLabel(context)),
        body: ListenableBuilder(
          listenable: _capture,
          builder: (context, _) {
            final capturing = _capture.active || _capture.finishing;
            final canSend =
                !_busy &&
                !capturing &&
                (_message.text.trim().isNotEmpty ||
                    _diagnostics != null ||
                    _capture.result != null);
            return ListView(
              padding: const EdgeInsets.fromLTRB(24, 20, 24, 28),
              children: [
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 700),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        TextField(
                          controller: _message,
                          enabled: !_sending,
                          minLines: 4,
                          maxLines: 10,
                          maxLength: 4000,
                          decoration: InputDecoration(
                            labelText: _s('What happened?', 'چی پیش اومد؟'),
                            hintText: _s(
                              'Describe a connection problem or UI issue.',
                              'مشکل اتصال یا ظاهر و رفتار برنامه رو بنویس.',
                            ),
                            alignLabelWithHint: true,
                            border: const OutlineInputBorder(),
                          ),
                          onChanged: (value) => setState(() {
                            _draft = value;
                            _sent = false;
                          }),
                        ),
                        const SizedBox(height: 12),
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(_s('Connection check', 'بررسی اتصال')),
                          subtitle: Text(
                            _requestId != null
                                ? _s('Checking…', 'در حال بررسی…')
                                : _diagnostics == null
                                ? _s('Optional', 'اختیاری')
                                : _s('Attached', 'ضمیمه شده'),
                          ),
                          trailing: _diagnostics == null
                              ? null
                              : IconButton(
                                  tooltip: _s('Remove', 'برداشتن'),
                                  onPressed: _busy
                                      ? null
                                      : () =>
                                            setState(() => _diagnostics = null),
                                  icon: const Icon(Icons.close_rounded),
                                ),
                          onTap: _busy ? null : _diagnose,
                        ),
                        const Divider(),
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            _s('Record UI performance', 'ثبت عملکرد رابط'),
                          ),
                          subtitle: Text(
                            _capture.result == null
                                ? _s(
                                    'Use the app during the 20-second timer.',
                                    'در طول تایمر ۲۰ ثانیه‌ای با برنامه کار کن.',
                                  )
                                : _s(
                                    'Frame timing summary attached.',
                                    'خلاصهٔ زمان فریم ضمیمه شده.',
                                  ),
                          ),
                          trailing: _capture.result == null
                              ? null
                              : IconButton(
                                  tooltip: _s('Remove', 'برداشتن'),
                                  onPressed: _busy ? null : _capture.clear,
                                  icon: const Icon(Icons.close_rounded),
                                ),
                          onTap: _busy || capturing ? null : _startCapture,
                        ),
                        if (selected != null &&
                            selected.origin == 'subscription' &&
                            !selected.isAether &&
                            (selected.isCustom ||
                                const {
                                  'vless',
                                  'trojan',
                                }.contains(selected.protocol.toLowerCase())))
                          CheckboxListTile(
                            contentPadding: EdgeInsets.zero,
                            value: _attachmentId == selected.id,
                            title: Text(
                              _s(
                                'Include the selected subscription config',
                                'ضمیمه‌کردن کانفیگ انتخاب‌شدهٔ ساب',
                              ),
                            ),
                            subtitle: Text(
                              _s(
                                'This sends the full config, including credentials it contains.',
                                'کانفیگ کامل و اطلاعات ورود داخلش برای مدیر ارسال می‌شه.',
                              ),
                            ),
                            onChanged: _busy
                                ? null
                                : (value) => setState(
                                    () => _attachmentId = value == true
                                        ? selected.id
                                        : null,
                                  ),
                          ),
                        if (_diagnostics != null || _capture.result != null)
                          ExpansionTile(
                            tilePadding: EdgeInsets.zero,
                            title: Text(
                              _s('Preview report', 'پیش‌نمایش گزارش'),
                            ),
                            children: [
                              Align(
                                alignment: AlignmentDirectional.centerStart,
                                child: SelectableText(
                                  const JsonEncoder.withIndent(
                                    '  ',
                                  ).convert(_content()),
                                  textDirection: TextDirection.ltr,
                                ),
                              ),
                            ],
                          ),
                        if (_busy) const LinearProgressIndicator(),
                        if (_error case final error?)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 10),
                            child: Text(
                              error,
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.error,
                              ),
                            ),
                          ),
                        if (_sent) Text(_s('Report sent.', 'گزارش ارسال شد.')),
                        const SizedBox(height: 12),
                        OverflowBar(
                          alignment: MainAxisAlignment.spaceBetween,
                          overflowSpacing: 8,
                          children: [
                            OutlinedButton.icon(
                              onPressed: canSend
                                  ? () async {
                                      await Clipboard.setData(
                                        ClipboardData(
                                          text: const JsonEncoder.withIndent(
                                            '  ',
                                          ).convert(_content()),
                                        ),
                                      );
                                      if (context.mounted) {
                                        ScaffoldMessenger.of(
                                          context,
                                        ).showSnackBar(
                                          SnackBar(
                                            content: Text(
                                              _s(
                                                'Report copied.',
                                                'گزارش کپی شد.',
                                              ),
                                            ),
                                          ),
                                        );
                                      }
                                    }
                                  : null,
                              icon: const Icon(Icons.copy_outlined),
                              label: Text(_s('Copy report', 'کپی گزارش')),
                            ),
                            FilledButton.icon(
                              onPressed: canSend ? _send : null,
                              icon: const Icon(Icons.send_outlined),
                              label: Text(_s('Send report', 'ارسال گزارش')),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
