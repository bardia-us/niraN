import 'dart:io';

import '../startup_ui_readiness.dart';
import '../../platform/windows/windows_platform_backend.dart';
import '../../platform/windows/windows_remote_access.dart';
import '../../platform/windows/windows_device_registration.dart';
import 'method_channel_backend.dart';
import 'platform_backend.dart';

/// Stable facade used by shared Flutter features.
///
/// No Flutter widget imports or calls a Windows, C++, Kotlin, or VpnService API
/// directly. Platform selection happens once behind this facade.
class NirangNative {
  NirangNative._();

  static Future<String> feedbackAppVersion() =>
      WindowsDeviceRegistrationInfoProvider().readAppVersion();

  static Future<void> submitFeedback(Map<String, Object?> report) =>
      windowsRemoteAccess.submitFeedback(report);

  static final startupUiReadiness = StartupUiReadiness();
  static final NiranPlatformBackend _backend = Platform.isWindows
      ? WindowsPlatformBackend(startupReady: startupUiReadiness.ready)
      : MethodChannelPlatformBackend();

  static Stream<Map<dynamic, dynamic>> get events => _backend.events;

  static NiranAetherBackend get _aether {
    final backend = _backend;
    if (backend is NiranAetherBackend) return backend as NiranAetherBackend;
    throw UnsupportedError('Aether is not supported on this platform');
  }

  static Future<Map<dynamic, dynamic>> scanAetherDraft({
    required String previewId,
    required Map<String, Object?> values,
  }) {
    final backend = _backend;
    if (backend is NiranAetherDraftBackend) {
      return (backend as NiranAetherDraftBackend).scanAetherDraft(
        previewId: previewId,
        values: values,
      );
    }
    throw UnsupportedError('Independent Aether scanning is unavailable');
  }

  static Future<Map<dynamic, dynamic>> getAetherEndpointSuggestion(
    Map<String, Object?> values,
  ) async {
    final backend = _backend;
    if (backend is NiranAetherSuggestionBackend) {
      return (backend as NiranAetherSuggestionBackend)
          .getAetherEndpointSuggestion(values);
    }
    return {'available': false};
  }

  static Future<Map<dynamic, dynamic>> getAetherProfile(String id) =>
      _aether.getAetherProfile(id);
  static Future<Map<dynamic, dynamic>> saveAetherProfile({
    String? id,
    required String name,
    required Map<String, Object?> values,
  }) => _aether.saveAetherProfile(id: id, name: name, values: values);
  static Future<Map<dynamic, dynamic>> prepareAetherProfile(
    String id, {
    bool rescan = false,
  }) => _aether.prepareAetherProfile(id, rescan: rescan);
  static Future<Map<dynamic, dynamic>> renewAetherIdentity(String id) =>
      _aether.renewAetherIdentity(id);
  static Future<bool> cancelAetherPreparation() =>
      _aether.cancelAetherPreparation();

  static Future<Map<dynamic, dynamic>> initialize() => _backend.initialize();
  static Future<Map<dynamic, dynamic>> refreshSubscription() =>
      _backend.refreshSubscription();
  static Future<void> checkAccessPolicy() => _backend.checkAccessPolicy();
  static Future<List<dynamic>> selectServer(String id) =>
      _backend.selectServer(id);
  static Future<List<dynamic>> reorderServers(List<String> ids) =>
      _backend.reorderServers(ids);
  static Future<List<dynamic>> updateServerProfile(
    String id,
    Map<String, String> values,
  ) => _backend.updateServerProfile(id, values);
  static Future<String> exportServerShareLink(String id) =>
      _backend.exportServerShareLink(id);
  static Future<Map<dynamic, dynamic>> deleteServer(String id) =>
      _backend.deleteServer(id);
  static Future<Map<dynamic, dynamic>> restoreDeletedServers() =>
      _backend.restoreDeletedServers();
  static Future<Map<String, Object?>> diagnoseConnection({String? requestId}) {
    final backend = _backend;
    return backend is WindowsPlatformBackend
        ? backend.diagnoseConnection(requestId: requestId)
        : Future.value(const <String, Object?>{'rows': []});
  }

  static Future<void> cancelConnectionDiagnosis({String? requestId}) async {
    final backend = _backend;
    if (backend is WindowsPlatformBackend) {
      backend.cancelConnectionDiagnosis(requestId: requestId);
    }
  }

  static Future<void> connect(String? id) => _backend.connect(id);
  static Future<void> disconnect() => _backend.disconnect();
  static Future<void> setSystemProxy() => _backend.setSystemProxy();
  static Future<void> clearSystemProxy() => _backend.clearSystemProxy();
  static Future<void> restartService() => _backend.restartService();
  static Future<void> pingServer(String id) => _backend.pingServer(id);
  static Future<int> tcpPingServer(String id) => _backend.tcpPingServer(id);
  static Future<void> pingAll() => _backend.pingAll();
  static Future<void> cancelPing() => _backend.cancelPing();
  static Future<void> refreshPublicIp() => _backend.refreshPublicIp();
  static Future<Map<dynamic, dynamic>> updateSettings(
    Map<String, Object?> values,
  ) => _backend.updateSettings(values);
  static Future<List<dynamic>> getLogs() => _backend.getLogs();
  static Future<void> clearLogs() => _backend.clearLogs();
  static Future<void> openTelegram() => _backend.openTelegram();
  static Future<void> openExternalUrl(String url) =>
      _backend.openExternalUrl(url);
  static Future<void> exitApplication() => _backend.exitApplication();
  static Future<void> restartApplication({bool asAdministrator = false}) {
    final backend = _backend;
    if (backend is NiranRestartableBackend) {
      return (backend as NiranRestartableBackend).restartApplication(
        asAdministrator: asAdministrator,
      );
    }
    throw UnsupportedError(
      'Application restart is not supported on this platform',
    );
  }

  static Future<void> recordTelegramDecision(String decision) =>
      _backend.recordTelegramDecision(decision);
  static Future<void> recordFlutterError(String message) =>
      _backend.recordFlutterError(message);
}
