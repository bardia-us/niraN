import 'dart:ui' as ui;
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../core/localization/app_strings.dart';
import '../../core/platform/native_models.dart';
import '../../core/platform/nirang_native.dart';
import '../../core/platform/psiphon_regions.dart';
import '../../core/widgets/country_flag_badge.dart';
import '../../core/platform/platform_backend.dart';
import '../../core/widgets/operation_error.dart';
import '../../core/widgets/clay_surface.dart';
import '../../core/widgets/clay_action_button.dart';
import '../../core/widgets/detail_page_header.dart';
import '../../core/widgets/glass_dialog.dart';

import '../../core/widgets/psiphon_brand_icon.dart';

/// Edits typed, device-local settings; subscription presets stay authoritative.
class AetherProfileScreen extends StatefulWidget {
  const AetherProfileScreen({this.server, this.backend, super.key});
  final NiranAetherBackend? backend;
  final ServerInfo? server;

  @override
  State<AetherProfileScreen> createState() => _AetherProfileScreenState();
}

class _AetherProfileScreenState extends State<AetherProfileScreen> {
  NiranAetherBackend get _backend =>
      widget.backend ?? const _NativeAetherBridge();
  final _form = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _endpoint = TextEditingController();
  final _outerEndpoint = TextEditingController();
  final _innerEndpoint = TextEditingController();
  final _values = <String, Object?>{
    'protocol': 'masque',
    'psiphon': 'off',
    'scan': 'balanced',
    'carrier': 'h2',
    'fingerprint': 'native',
    'endpointHistory': <String, dynamic>{},
    'ipFamily': 'v4',
    'psiphonMode': 'auto',
    'psiphonRegion': '',
  };
  final String _draftId = 'editor_${DateTime.now().microsecondsSinceEpoch}';
  bool get _draftScan => _backend is NiranAetherDraftBackend;
  bool get _scanEnabled =>
      !_busy &&
      _available &&
      _values['psiphon'] != 'only' &&
      (_draftScan || (widget.server != null && !_copy && !_hasUnsavedChanges));
  Map<String, Object?> get _formValues => {
    ..._values,
    'endpoint': _nested ? '' : _endpoint.text.trim(),
    'outerEndpoint': _nested ? _outerEndpoint.text.trim() : '',
    'innerEndpoint': _nested ? _innerEndpoint.text.trim() : '',
  };
  bool _loading = false;
  bool _available = false;
  bool _busy = false;
  bool _preparing = false;

  bool _renewing = false;
  bool _copy = false;
  String? _error;
  String? _preparedState;
  Map<String, String>? _scanCandidate;
  bool _scanApplied = false;
  Map<String, dynamic>? _activePath;
  StreamSubscription<Map<dynamic, dynamic>>? _pathEvents;
  Map<dynamic, dynamic>? _suggestion;
  int _suggestionRevision = 0;
  bool _suggestionLoading = false;
  bool _suggestionError = false;
  bool _suggestionOpen = false;
  String _savedEndpoint = '';
  String _savedOuter = '';
  String _savedInner = '';
  bool _allowPop = false;
  bool get _udp => const {'wg', 'gool'}.contains(_values['protocol']);
  bool get _nested =>
      const {'gool', 'mim', 'wg-over-masque'}.contains(_values['protocol']);
  void _normalizeCarrier() {
    if (_udp) {
      _values['carrier'] = 'udp';
    } else if (!const {'h2', 'h3'}.contains(_values['carrier'])) {
      _values['carrier'] = 'h2';
    }
  }

  void _changeOption(String key, String selected) {
    if (_values[key] == selected) return;
    if (key == 'protocol') {
      final history = Map<String, dynamic>.from(
        _values['endpointHistory'] as Map? ?? {},
      );
      history['${_values['protocol']}'] = {
        if (!_nested) 'endpoint': _endpoint.text.trim(),
        if (_nested) 'outerEndpoint': _outerEndpoint.text.trim(),
        if (_nested) 'innerEndpoint': _innerEndpoint.text.trim(),
      };
      _values['endpointHistory'] = history;
      final restored = history[selected] as Map? ?? const {};
      _endpoint.text = '${restored['endpoint'] ?? ''}';
      _outerEndpoint.text = '${restored['outerEndpoint'] ?? ''}';
      _innerEndpoint.text = '${restored['innerEndpoint'] ?? ''}';
    }
    _values[key] = selected;
    if (key == 'protocol') {
      if (_udp) {
        _values['fragment'] = false;
        _values['ech'] = false;
        _values['fingerprint'] = 'native';
        for (final key in [
          'masqueSni',
          'fragmentSize',
          'fragmentDelay',
          'echDns',
          'echDomain',
        ]) {
          _values.remove(key);
        }
        if (_values['psiphon'] == 'reverse') _values['psiphon'] = 'chain';
      }
    }
    _normalizeCarrier();
    if (_values['carrier'] != 'h2' && _values['psiphon'] != 'reverse') {
      _values['fragment'] = false;
    }
    _preparedState = null;
    _scanCandidate = null;
    _scanApplied = false;
  }

  String _savedName = '';
  Map<String, Object?> _savedValues = {};

  bool get _hasUnsavedChanges =>
      (_name.text.trim() != _savedName ||
      _endpoint.text.trim() != _savedEndpoint ||
      _outerEndpoint.text.trim() != _savedOuter ||
      _innerEndpoint.text.trim() != _savedInner ||
      _values.entries.any((e) => _savedValues[e.key] != e.value));

  bool get _readOnly =>
      widget.server != null && widget.server!.origin != 'local' && !_copy;
  String _t(String en, String fa) =>
      Localizations.localeOf(context).languageCode == 'fa' ? fa : en;

  @override
  void initState() {
    super.initState();
    _name.text = widget.server?.name ?? 'Aether';
    _available = widget.server == null;
    _savedName = _name.text;
    _savedValues = Map.of(_values);
    if (widget.server != null) {
      if (widget.backend == null) {
        _pathEvents = NirangNative.events.listen(_onConnectionEvent);
      }
      _load();
    }
  }

  void _onConnectionEvent(Map<dynamic, dynamic> event) {
    if (event['type'] != 'connectionState') return;
    final state = event['data'];
    if (state is! Map) return;
    final path =
        state['state'] == 'connected' &&
            state['serverId'] == widget.server?.id &&
            state['aetherEndpoint'] is String
        ? <String, dynamic>{
            'endpoint': state['aetherEndpoint'],
            'innerEndpoint': state['aetherInnerEndpoint'],
          }
        : null;
    if (mounted && !mapEquals(path, _activePath)) {
      setState(() => _activePath = path);
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await _backend.getAetherProfile(widget.server!.id);
      if (!mounted) return;
      _activePath = result['activePath'] is Map
          ? Map<String, dynamic>.from(result['activePath'] as Map)
          : null;
      final values = result['values'];
      if (values is Map) {
        for (final entry in values.entries) {
          if (!const {
            'endpoint',
            'outerEndpoint',
            'innerEndpoint',
          }.contains(entry.key)) {
            _values['${entry.key}'] = entry.value;
          }
        }
        _savedEndpoint = '${values['endpoint'] ?? ''}'.trim();
        _endpoint.text = _savedEndpoint;
        _savedOuter = '${values['outerEndpoint'] ?? ''}'.trim();
        _savedInner = '${values['innerEndpoint'] ?? ''}'.trim();
        _outerEndpoint.text = _savedOuter;
        _innerEndpoint.text = _savedInner;
        if (_values['psiphonRegion'] == 'auto') _values['psiphonRegion'] = '';
        _normalizeCarrier();
      } else {
        throw const FormatException('Invalid Aether settings');
      }
      _name.text = '${result['name'] ?? widget.server!.name}';
      _savedName = _name.text.trim();
      _savedValues = Map.of(_values);
      _available = true;
    } catch (error) {
      if (mounted) _error = _message(error);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  String _message(Object error) => friendlyErrorMessage(context, error);

  @override
  void dispose() {
    unawaited(_pathEvents?.cancel());
    if (_renewing) {
      unawaited(_backend.cancelAetherPreparation().catchError((_) => false));
    }
    _name.dispose();
    _endpoint.dispose();
    _outerEndpoint.dispose();
    _innerEndpoint.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy || _readOnly || !_available || !_form.currentState!.validate()) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _backend.saveAetherProfile(
        id: _copy ? null : widget.server?.id,
        name: _name.text.trim(),
        values: {
          ..._values,
          'endpoint': _nested ? '' : _endpoint.text.trim(),
          'outerEndpoint': _nested ? _outerEndpoint.text.trim() : '',
          'innerEndpoint': _nested ? _innerEndpoint.text.trim() : '',
        },
      );
      if (mounted) {
        setState(() => _allowPop = true);
        Navigator.of(context).pop(true);
      }
    } catch (error) {
      if (mounted) setState(() => _error = _message(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _prepare({required bool rescan}) async {
    if (!_scanEnabled) return;
    if (!_form.currentState!.validate()) return;
    // Preparation uses the saved profile. Unsaved edits never silently connect.
    setState(() {
      _busy = true;
      _preparing = true;
      _error = null;
      _scanCandidate = null;
      _scanApplied = false;
    });
    try {
      final backend = _backend;
      final result = backend is NiranAetherDraftBackend
          ? await (backend as NiranAetherDraftBackend).scanAetherDraft(
              previewId: widget.server?.id ?? _draftId,
              values: _formValues,
            )
          : await backend.prepareAetherProfile(
              widget.server!.id,
              rescan: rescan,
            );
      if (!mounted) return;
      final state = '${result['state'] ?? ''}';
      if (state != 'ready' && state != 'prepared') {
        throw StateError(
          _t('Path preparation did not complete.', 'آماده‌سازی مسیر کامل نشد.'),
        );
      }
      final scan = result['scan'];
      Map<String, String>? candidate;
      if (scan is Map) {
        final endpoint = '${scan['endpoint'] ?? ''}';
        final inner = '${scan['innerEndpoint'] ?? ''}';
        if (endpoint.isEmpty ||
            _validateEndpoint(endpoint) != null ||
            (_nested && (inner.isEmpty || _validateEndpoint(inner) != null))) {
          throw const FormatException('Invalid scan endpoint result');
        }
        candidate = _nested
            ? {'outerEndpoint': endpoint, 'innerEndpoint': inner}
            : {'endpoint': endpoint};
      }
      setState(() {
        _preparedState = state;
        _scanCandidate = candidate;
        if (candidate != null && !_readOnly) {
          _endpoint.text = candidate['endpoint'] ?? '';
          _outerEndpoint.text = candidate['outerEndpoint'] ?? '';
          _innerEndpoint.text = candidate['innerEndpoint'] ?? '';
          _scanApplied = true;
        }
      });
    } catch (error) {
      if (mounted) setState(() => _error = _message(error));
    } finally {
      _preparing = false;
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _renewIdentity() async {
    if (_busy ||
        _readOnly ||
        widget.server == null ||
        _copy ||
        _hasUnsavedChanges) {
      return;
    }
    final confirmed = await showNirangDialog<bool>(
      context: context,
      builder: (context) => NirangAlertDialog(
        title: Text(
          _t('Renew connection identity?', 'کلید اتصال جدید ساخته بشه؟'),
        ),
        content: Text(
          _t(
            'Refresh this device’s connection identity for this profile only. The existing key is retained if renewal fails. This is normally unnecessary. A VPN or another network may help, but is not required.',
            'کلید اتصال این دستگاه برای همین پروفایل تازه می‌شه. اگر ساخت کلید جدید شکست بخوره، کلید قبلی حفظ می‌شه. معمولاً نیازی به این کار نیست. VPN یا یه شبکه دیگه ممکنه کمک کنه، ولی اجباری نیست.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.s('cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(_t('Renew', 'ساخت کلید جدید')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _busy = true;
      _renewing = true;
      _error = null;
    });
    try {
      final result = await _backend.renewAetherIdentity(widget.server!.id);
      if (!mounted) return;
      if (result['state'] != 'prepared' && result['state'] != 'ready') {
        throw StateError(
          _t('Identity renewal did not complete.', 'ساخت کلید جدید کامل نشد.'),
        );
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _t('Connection identity renewed.', 'کلید اتصال جدید ساخته شد.'),
          ),
        ),
      );
    } catch (error) {
      if (mounted) setState(() => _error = _message(error));
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _renewing = false;
        });
      }
    }
  }

  String? _validateEndpoint(String? value) {
    final raw = value?.trim() ?? '';
    if (raw.isEmpty) return null;
    final match = RegExp(
      r'^(?:\[([^\]]+)\]|([^:]+)):(\d{1,5})$',
    ).firstMatch(raw);
    if (match != null) {
      final address = InternetAddress.tryParse(
        match.group(1) ?? match.group(2)!,
      );
      final port = int.tryParse(match.group(3)!);
      if (address != null && port != null && port > 0 && port <= 65535) {
        return null;
      }
    }
    return _t(
      'Enter an IP:port or [IPv6]:port.',
      'IP:port یا [IPv6]:port وارد کن.',
    );
  }

  Future<void> _confirmDiscard() async {
    final discard = await showNirangDialog<bool>(
      context: context,
      builder: (context) => NirangAlertDialog(
        title: Text(
          _t('Discard unsaved changes?', 'تغییرات ذخیره‌نشده کنار گذاشته بشن؟'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.s('cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(_t('Discard', 'کنار گذاشتن')),
          ),
        ],
      ),
    );
    if (discard == true && mounted) {
      setState(() => _allowPop = true);
      Navigator.pop(context);
    }
  }

  Widget _endpointField(
    TextEditingController controller,
    String key,
    String title,
  ) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: TextFormField(
      key: ValueKey(key),
      controller: controller,
      enabled: !_busy && !_readOnly,
      textDirection: TextDirection.ltr,
      decoration: InputDecoration(
        labelText: title,
        hintText: 'IP:port / [IPv6]:port',
      ),
      validator: _validateEndpoint,
      onChanged: (_) => setState(() => _preparedState = null),
    ),
  );

  Future<void> _choose(
    String key,
    String title,
    Map<String, String> options,
  ) async {
    final selected = await showNirangDialog<String>(
      context: context,
      builder: (context) => NirangAlertDialog(
        title: Text(title),
        // The dialog normally scrolls its content. A second unbounded bouncing
        // viewport steals drags then springs back to zero; this list owns the
        // single bounded scroll position instead.
        content: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * .58,
          ),
          child: ListView(
            shrinkWrap: true,
            primary: false,
            physics: const ClampingScrollPhysics(),
            padding: EdgeInsets.zero,
            children: [
              for (final entry in options.entries)
                ListTile(
                  leading: key == 'psiphonRegion'
                      ? CountryFlagBadge(
                          countryCode: entry.key,
                          width: 25,
                          height: 18,
                        )
                      : null,
                  title: Text(entry.value),
                  trailing: _values[key] == entry.key
                      ? const Icon(Icons.check_rounded)
                      : null,
                  onTap: () => Navigator.of(context).pop(entry.key),
                ),
            ],
          ),
        ),
      ),
    );
    if (selected != null && mounted) {
      setState(() {
        _changeOption(key, selected);
      });
      if (_suggestionOpen) unawaited(_loadSuggestion());
    }
  }

  Future<void> _loadSuggestion() async {
    final backend = _backend;
    if (backend is! NiranAetherSuggestionBackend) return;
    final revision = ++_suggestionRevision;
    final values = _formValues;
    setState(() {
      _suggestion = null;
      _suggestionLoading = true;
      _suggestionError = false;
    });
    try {
      final result = await (backend as NiranAetherSuggestionBackend)
          .getAetherEndpointSuggestion(values);
      if (mounted &&
          revision == _suggestionRevision &&
          mapEquals(values, _formValues)) {
        setState(() => _suggestion = result);
      }
    } on Object {
      if (mounted &&
          revision == _suggestionRevision &&
          mapEquals(values, _formValues)) {
        setState(() => _suggestionError = true);
      }
    } finally {
      if (mounted && revision == _suggestionRevision) {
        setState(() => _suggestionLoading = false);
      }
    }
  }

  Future<void> _applySuggestion() async {
    final shown = _suggestion;
    final backend = _backend;
    if (shown == null ||
        backend is! NiranAetherSuggestionBackend ||
        _readOnly ||
        _busy) {
      return;
    }
    setState(() => _busy = true);
    try {
      final fresh = await (backend as NiranAetherSuggestionBackend)
          .getAetherEndpointSuggestion(_formValues);
      if (!mounted) return;
      final endpoints = fresh['endpoints'];
      setState(() {
        _suggestion = fresh;
        if (fresh['available'] != true ||
            endpoints is! Map ||
            shown['kind'] != fresh['kind'] ||
            shown['at'] != fresh['at'] ||
            shown['endpoints'] is! Map ||
            !mapEquals(shown['endpoints'] as Map, endpoints)) {
          _error = _t(
            'The suggestion changed. Review it and try again.',
            'پیشنهاد عوض شد. دوباره بررسی و انتخابش کن.',
          );
          return;
        }
        if (_nested) {
          _outerEndpoint.text = endpoints['outerEndpoint'] as String;
          if (endpoints['innerEndpoint'] case final String inner) {
            _innerEndpoint.text = inner;
          }
        } else {
          _endpoint.text = endpoints['endpoint'] as String;
        }
        _error = null;
        _preparedState = null;
        _scanCandidate = null;
        _scanApplied = false;
      });
    } on Object catch (error) {
      if (mounted) setState(() => _error = _message(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _suggestionTile() {
    final endpoints = _suggestion?['endpoints'];
    final available = _suggestion?['available'] == true && endpoints is Map;
    final network = switch (_suggestion?['kind']) {
      'wifi' => 'Wi-Fi',
      'ethernet' => _t('Ethernet', 'اترنت'),
      'mobile' => _t('Mobile data', 'دادهٔ همراه'),
      _ => _t('this network type', 'این نوع شبکه'),
    };
    return ExpansionTile(
      key: const ValueKey('aether-endpoint-suggestion'),
      leading: const Icon(Icons.history_rounded),
      title: Text(_t('Endpoint suggestion', 'پیشنهاد IP اتصال')),
      onExpansionChanged: (expanded) {
        _suggestionOpen = expanded;
        if (expanded) unawaited(_loadSuggestion());
      },
      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      children: [
        if (_suggestionLoading) const LinearProgressIndicator(),
        Text(
          _suggestionError
              ? _t('History is unavailable.', 'سابقه در دسترس نیست.')
              : available
              ? _t(
                  'Last successful endpoint on $network.',
                  'آخرین IP موفق روی $network.',
                )
              : _t(
                  'A successful connection check will populate this history.',
                  'بعد از بررسی موفق اتصال، IP اینجا ثبت می‌شود.',
                ),
        ),
        if (available) ...[
          SelectableText(
            endpoints.values.join(' → '),
            textDirection: TextDirection.ltr,
          ),
          TextButton(
            key: const ValueKey('aether-apply-suggestion'),
            onPressed: _readOnly || _busy ? null : _applySuggestion,
            child: Text(_t('Use this IP', 'استفاده از این IP')),
          ),
        ],
        if (!_suggestionLoading)
          TextButton(
            onPressed: _busy ? null : _loadSuggestion,
            child: Text(_t('Refresh suggestion', 'تازه‌کردن پیشنهاد')),
          ),
      ],
    );
  }

  Widget _choice(
    String key,
    String title,
    Map<String, String> options, {
    bool enabled = true,
  }) => ListTile(
    key: ValueKey('aether-$key'),
    title: Text(title),
    subtitle: Text(options[_values[key]] ?? '${_values[key]}'),
    trailing: const Icon(Icons.chevron_right_rounded),
    enabled: enabled && !_readOnly && !_busy,
    onTap: () => _choose(key, title, options),
  );

  Widget _sectionDivider() => Divider(
    height: 18,
    thickness: .6,
    indent: 16,
    endIndent: 16,
    color: Theme.of(context).colorScheme.outlineVariant.withValues(alpha: .55),
  );

  Widget _sectionHeading(String label, IconData icon) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
    child: Row(
      children: [
        Icon(icon, size: 17, color: Theme.of(context).colorScheme.primary),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            label,
            style: Theme.of(context).textTheme.titleSmall?.copyWith(
              color: Theme.of(context).colorScheme.primary,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    ),
  );

  Widget _settingsCard(List<Widget> children) => ClaySurface(
    radius: 22,
    borderColor: Theme.of(context).colorScheme.primary.withValues(alpha: .20),
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    ),
  );
  Widget _scanFeedback() {
    if (!_preparing && _scanCandidate == null) return const SizedBox.shrink();
    final result = _scanCandidate?.values
        .where((v) => v.isNotEmpty)
        .join(' → ');
    return Padding(
      key: const ValueKey('aether-scan-feedback'),
      padding: const EdgeInsets.fromLTRB(24, 10, 24, 0),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_preparing)
            const LinearProgressIndicator(
              minHeight: 3,
              borderRadius: BorderRadius.all(Radius.circular(4)),
            ),
          const SizedBox(height: 6),
          Row(
            children: [
              Icon(
                _preparing
                    ? Icons.travel_explore_rounded
                    : Icons.check_circle_rounded,
                size: 18,
                color: Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _preparing
                      ? _t('Finding an endpoint…', 'در حال یافتن IP…')
                      : _t('IP found: $result', 'IP پیدا شد: $result'),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _actions() => SafeArea(
    top: false,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: Row(
            textDirection: TextDirection.ltr,
            children: [
              SizedBox(
                width: 168,
                child: ClayActionButton(
                  key: const ValueKey('aether-prepare'),
                  onPressed: _preparing
                      ? () {
                          _backend.cancelAetherPreparation();
                        }
                      : _scanEnabled
                      ? () => _prepare(rescan: true)
                      : null,
                  icon: _preparing
                      ? Icons.close_rounded
                      : Icons.travel_explore_rounded,
                  label: _preparing
                      ? _t('Cancel scan', 'لغو اسکن')
                      : _t('Scan IP', 'اسکن IP'),
                ),
              ),
              const Spacer(),
              if (!_readOnly)
                SizedBox(
                  width: 168,
                  child: ClayActionButton(
                    key: const ValueKey('aether-save'),
                    onPressed: _busy || !_available ? null : _save,
                    selected: true,
                    icon: Icons.save_outlined,
                    label: _t('Save & apply', 'ذخیره و اعمال'),
                  ),
                ),
            ],
          ),
        ),
      ),
    ),
  );
  @override
  Widget build(BuildContext context) => PopScope(
    canPop: _allowPop || (!_busy && !_hasUnsavedChanges),
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop && !_busy) unawaited(_confirmDiscard());
    },
    child: Scaffold(
      extendBodyBehindAppBar: true,
      extendBody: true,
      appBar: DetailPageHeader(title: _t('Aether settings', 'تنظیمات Aether')),
      bottomNavigationBar: ClipRect(
        key: const ValueKey('aether-footer'),
        child: BackdropFilter(
          filter: ui.ImageFilter.blur(sigmaX: 12, sigmaY: 12),
          child: Material(
            color: Theme.of(context).colorScheme.surface.withValues(
              alpha: Theme.of(context).brightness == Brightness.dark
                  ? .55
                  : .65,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                AnimatedSize(
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutCubic,
                  child: _scanFeedback(),
                ),
                _actions(),
              ],
            ),
          ),
        ),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Form(
              key: _form,
              child: ListView(
                padding: EdgeInsets.fromLTRB(
                  16,
                  MediaQuery.paddingOf(context).top + kToolbarHeight + 12,
                  16,
                  // Scaffold already resizes above the keyboard; padding becomes
                  // zero there, while gesture/three-button navigation stays clear.
                  (_preparing || _scanCandidate != null ? 178 : 110) +
                      MediaQuery.paddingOf(context).bottom,
                ),
                children: [
                  Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 760),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (_busy) const LinearProgressIndicator(),
                          if (_activePath case final Map<String, dynamic> path)
                            ExpansionTile(
                              key: const ValueKey('aether-active-path'),
                              leading: const Icon(Icons.route_rounded),
                              title: Text(_t('Connection path', 'مسیر اتصال')),
                              children: [
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 12),
                                  child: SelectableText(
                                    [path['endpoint'], path['innerEndpoint']]
                                        .whereType<String>()
                                        .where((v) => v.isNotEmpty)
                                        .join(' → '),
                                    textDirection: TextDirection.ltr,
                                  ),
                                ),
                              ],
                            ),
                          if (_renewing)
                            TextButton(
                              onPressed: () =>
                                  _backend.cancelAetherPreparation(),
                              child: Text(context.s('cancel')),
                            ),
                          if (_preparedState != null)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: Text(
                                _preparedState == 'ready'
                                    ? _t('Path is ready.', 'مسیر آماده‌ست.')
                                    : _t(
                                        'Profile prepared. Connectivity is verified when connecting.',
                                        'پروفایل آماده شد. اتصال هنگام وصل‌شدن بررسی می‌شه.',
                                      ),
                              ),
                            ),
                          if (_scanCandidate != null) ...[
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: SelectableText(
                                _scanCandidate!.entries
                                    .map((e) => '${e.key}: ${e.value}')
                                    .join('\n'),
                                key: const ValueKey('aether-scan-result'),
                                textDirection: TextDirection.ltr,
                              ),
                            ),
                            if (_readOnly)
                              Text(
                                _t(
                                  'Create a local copy to use this endpoint. The subscription is unchanged.',
                                  'برای استفاده از این IP، کپی محلی بساز. اشتراک تغییری نمی‌کنه.',
                                ),
                              ),
                          ],
                          if (_scanApplied)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: Text(
                                _t(
                                  'Endpoint applied to the form. Save to keep it.',
                                  'IP در فرم اعمال شد. برای نگه‌داشتنش ذخیره کن.',
                                ),
                                key: const ValueKey('aether-scan-applied'),
                              ),
                            ),

                          if (_error != null) ...[
                            Text(
                              _error!,
                              key: const ValueKey('aether-error'),
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.error,
                              ),
                            ),
                            const SizedBox(height: 12),
                            if (widget.server != null)
                              TextButton(
                                onPressed: _busy ? null : _load,
                                child: Text(_t('Retry', 'تلاش دوباره')),
                              ),
                          ],
                          if (_readOnly) ...[
                            Text(
                              _t(
                                'This preset is managed by your subscription. Create a local copy to edit it.',
                                'این پروفایل از اشتراک میاد. برای ویرایش، یه کپی محلی بساز.',
                              ),
                            ),
                            const SizedBox(height: 8),
                            OutlinedButton.icon(
                              key: const ValueKey('aether-create-copy'),
                              onPressed: _busy || !_available
                                  ? null
                                  : () => setState(() => _copy = true),
                              icon: const Icon(Icons.copy_rounded),
                              label: Text(
                                _t('Create local copy', 'ساخت کپی محلی'),
                              ),
                            ),
                            const SizedBox(height: 12),
                          ],
                          ClaySurface(
                            radius: 22,
                            borderColor: Theme.of(
                              context,
                            ).colorScheme.primary.withValues(alpha: .20),
                            child: Material(
                              type: MaterialType.transparency,
                              child: Padding(
                                padding: const EdgeInsets.all(12),
                                child: Column(
                                  children: [
                                    TextFormField(
                                      key: const ValueKey('aether-name'),
                                      controller: _name,
                                      onChanged: (_) => setState(() {}),
                                      enabled: !_readOnly && !_busy,
                                      decoration: InputDecoration(
                                        labelText: context.s('name'),
                                      ),
                                      maxLength: 100,
                                      validator: (value) =>
                                          value == null || value.trim().isEmpty
                                          ? _t(
                                              'Enter a name.',
                                              'اسم رو وارد کن.',
                                            )
                                          : null,
                                    ),
                                    _choice(
                                      'protocol',
                                      _t('Connection mode', 'نوع اتصال'),
                                      {
                                        'masque': 'MASQUE (Aether)',
                                        'wg': 'WireGuard (WARP)',
                                        'wg-over-masque':
                                            'WireGuard over MASQUE',
                                        'gool': 'WARP-in-WARP',
                                        'mim': 'MASQUE-in-MASQUE',
                                      },
                                    ),
                                    _sectionDivider(),
                                    SwitchListTile(
                                      key: const ValueKey('aether-psiphon'),
                                      contentPadding:
                                          const EdgeInsets.symmetric(
                                            horizontal: 16,
                                          ),
                                      secondary: const PsiphonBrandIcon(
                                        size: 26,
                                      ),
                                      title: const Text('Psiphon'),
                                      value: _values['psiphon'] != 'off',
                                      onChanged: _readOnly || _busy
                                          ? null
                                          : (on) => setState(
                                              () => _values['psiphon'] = on
                                                  ? 'chain'
                                                  : 'off',
                                            ),
                                    ),
                                    _choice(
                                      'psiphonRegion',
                                      _t(
                                        'Psiphon exit region',
                                        'منطقه خروج Psiphon',
                                      ),
                                      psiphonRegions,
                                      enabled: _values['psiphon'] != 'off',
                                    ),
                                    if (_values['psiphon'] != 'off')
                                      Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 16,
                                          vertical: 6,
                                        ),
                                        child: Text(
                                          _t(
                                            'Supported region selection does not guarantee an available exit.',
                                            'انتخاب منطقه به معنی تضمین وجود خروجی فعال در اون کشور نیست.',
                                          ),
                                          style: Theme.of(
                                            context,
                                          ).textTheme.bodySmall,
                                        ),
                                      ),
                                    Text(
                                      _t(
                                        'Psiphon may improve access, but can increase latency and reduce speed. A fixed IP or clean reputation is not guaranteed.',
                                        'Psiphon ممکنه دسترسی رو بهتر کنه، ولی تأخیر بیشتر و سرعت کمتر هم ممکنه. IP ثابت یا اعتبار تمیز تضمین نمی‌شه.',
                                      ),
                                      style: Theme.of(
                                        context,
                                      ).textTheme.bodySmall,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),
                          _settingsCard([
                            _sectionHeading(
                              _t('Path discovery', 'جست‌وجوی مسیر'),
                              Icons.travel_explore_rounded,
                            ),
                            _choice(
                              'scan',
                              _t('Scan strategy', 'روش جست‌وجو'),
                              const {
                                'balanced': 'Balanced',
                                'turbo': 'Turbo',
                                'thorough': 'Thorough',
                                'verified': 'Verified',
                                'ironclad': 'Ironclad',
                              },
                            ),
                            _choice(
                              'carrier',
                              _t('Carrier', 'حامل'),
                              _udp
                                  ? const {'udp': 'UDP'}
                                  : const {'h2': 'HTTP/2', 'h3': 'HTTP/3'},
                              enabled: !_udp,
                            ),
                            _choice(
                              'fingerprint',
                              _t('TLS fingerprint', 'اثر انگشت TLS'),
                              const {
                                'native': 'Native (BoringSSL)',
                                'chrome': 'Chrome',
                                'chrome-120': 'Chrome 120',
                                'firefox': 'Firefox',
                                'semi-python': 'Semi-Python',
                                'go': 'Go',
                              },
                              enabled: !_udp,
                            ),
                            if (_udp)
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                ),
                                child: Text(
                                  _t(
                                    'WireGuard has no TLS handshake; browser fingerprints apply only to MASQUE modes.',
                                    'وایرگارد دست‌دهی TLS ندارد؛ اثر انگشت مرورگر فقط برای حالت‌های MASQUE است.',
                                  ),
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              ),
                            if (!_udp && _values['psiphon'] != 'only')
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 8,
                                ),
                                child: TextFormField(
                                  key: const ValueKey('aether-masque-sni'),
                                  initialValue:
                                      _values['masqueSni'] as String? ??
                                      'www.cloudflare.com',
                                  enabled: !_readOnly && !_busy,
                                  textDirection: TextDirection.ltr,
                                  autocorrect: false,
                                  enableSuggestions: false,
                                  decoration: InputDecoration(
                                    labelText: _t('MASQUE SNI', 'SNI ماسک'),
                                    hintText: 'www.cloudflare.com',
                                    helperText: _t(
                                      'TLS server name. Leave blank to use www.cloudflare.com.',
                                      'نام سرور در TLS. اگر خالی باشد، www.cloudflare.com استفاده می‌شود.',
                                    ),
                                    helperMaxLines: 2,
                                  ),
                                  onChanged: (value) => setState(() {
                                    _values['masqueSni'] = value.trim();
                                  }),
                                  validator: (value) {
                                    final sni = value?.trim() ?? '';
                                    if (sni.isEmpty ||
                                        (sni.length <= 253 &&
                                            RegExp(
                                              r'^(?:[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)+[a-zA-Z][a-zA-Z0-9-]{0,62}$',
                                            ).hasMatch(sni) &&
                                            !sni.endsWith('-'))) {
                                      return null;
                                    }
                                    return _t(
                                      'Enter a domain name without a URL or port.',
                                      'نام دامنه را بدون لینک یا پورت وارد کن.',
                                    );
                                  },
                                ),
                              ),
                            _choice(
                              'ipFamily',
                              _t('IP family', 'خانواده IP'),
                              const {
                                'v4': 'IPv4',
                                'v6': 'IPv6',
                                'both': 'IPv4 + IPv6',
                              },
                            ),
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  if (!_nested)
                                    TextFormField(
                                      key: const ValueKey('aether-endpoint'),
                                      controller: _endpoint,
                                      onChanged: (_) => setState(() {}),
                                      enabled: !_readOnly && !_busy,
                                      textDirection: TextDirection.ltr,
                                      decoration: InputDecoration(
                                        labelText: _t(
                                          'Endpoint (optional)',
                                          'نقطه اتصال (اختیاری)',
                                        ),
                                      ),
                                      validator: _validateEndpoint,
                                    ),
                                  if (_nested) ...[
                                    _endpointField(
                                      _outerEndpoint,
                                      'aether-outer-endpoint',
                                      _t(
                                        'Outer endpoint (optional)',
                                        'نقطه اتصال بیرونی (اختیاری)',
                                      ),
                                    ),
                                    _endpointField(
                                      _innerEndpoint,
                                      'aether-inner-endpoint',
                                      _t(
                                        'Inner endpoint (optional)',
                                        'نقطه اتصال داخلی (اختیاری)',
                                      ),
                                    ),
                                  ],
                                  Padding(
                                    padding: const EdgeInsets.fromLTRB(
                                      12,
                                      6,
                                      12,
                                      8,
                                    ),
                                    child: Text(
                                      _t(
                                        'Leave empty for automatic discovery, or enter an IP manually.',
                                        'برای انتخاب خودکار خالی بگذار، یا IP دلخواه را دستی وارد کن.',
                                      ),
                                      softWrap: true,
                                      overflow: TextOverflow.visible,
                                      style: Theme.of(
                                        context,
                                      ).textTheme.bodySmall,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (_backend is NiranAetherSuggestionBackend &&
                                _values['psiphon'] != 'only')
                              _suggestionTile(),
                          ]),
                          const SizedBox(height: 14),
                          _settingsCard([
                            _sectionHeading(
                              _t('Connection identity', 'کلید اتصال'),
                              Icons.key_rounded,
                            ),
                            ListTile(
                              key: const ValueKey('aether-renew-identity'),
                              leading: const Icon(Icons.key_rounded),
                              title: Text(
                                _t(
                                  'Renew connection identity',
                                  'ساخت کلید اتصال جدید',
                                ),
                              ),
                              subtitle: Text(
                                _t(
                                  'Usually unnecessary. Save edits first; only key renewal requires disconnecting this profile. IP scanning does not.',
                                  'معمولاً لازم نیست. اول ویرایش‌ها را ذخیره کن؛ فقط تعویض کلید نیاز به قطع همین پروفایل دارد، اسکن IP نیازی ندارد.',
                                ),
                              ),
                              enabled:
                                  !_busy &&
                                  !_readOnly &&
                                  widget.server != null &&
                                  !_copy &&
                                  _available &&
                                  !_hasUnsavedChanges,
                              trailing: _renewing
                                  ? const SizedBox.square(
                                      dimension: 20,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(Icons.chevron_right_rounded),
                              onTap: _renewIdentity,
                            ),
                          ]),
                          if (_values['psiphon'] != 'off') ...[
                            const SizedBox(height: 14),
                            _settingsCard([
                              _sectionHeading(
                                'Psiphon',
                                Icons.alt_route_rounded,
                              ),
                              _choice(
                                'psiphonMode',
                                _t('Psiphon transport', 'مسیر Psiphon'),
                                const {
                                  'auto': 'Auto',
                                  'cdn': 'CDN',
                                  'direct': 'Direct',
                                },
                                enabled: _values['psiphon'] != 'off',
                              ),
                            ]),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
    ),
  );
}

class _NativeAetherBridge
    implements
        NiranAetherBackend,
        NiranAetherDraftBackend,
        NiranAetherSuggestionBackend {
  const _NativeAetherBridge();
  @override
  Future<Map<dynamic, dynamic>> getAetherEndpointSuggestion(
    Map<String, Object?> values,
  ) => NirangNative.getAetherEndpointSuggestion(values);

  @override
  Future<Map<dynamic, dynamic>> scanAetherDraft({
    required String previewId,
    required Map<String, Object?> values,
  }) => NirangNative.scanAetherDraft(previewId: previewId, values: values);
  @override
  Future<Map<dynamic, dynamic>> getAetherProfile(String id) =>
      NirangNative.getAetherProfile(id);
  @override
  Future<Map<dynamic, dynamic>> saveAetherProfile({
    String? id,
    required String name,
    required Map<String, Object?> values,
  }) => NirangNative.saveAetherProfile(id: id, name: name, values: values);
  @override
  Future<Map<dynamic, dynamic>> prepareAetherProfile(
    String id, {
    bool rescan = false,
  }) => NirangNative.prepareAetherProfile(id, rescan: rescan);
  @override
  Future<Map<dynamic, dynamic>> renewAetherIdentity(String id) =>
      NirangNative.renewAetherIdentity(id);
  @override
  Future<bool> cancelAetherPreparation() =>
      NirangNative.cancelAetherPreparation();
}
