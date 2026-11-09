import 'dart:async';

/// The selection was saved, but the connection it triggered could not start.
final class SavedSelectionConnectionFailure implements Exception {
  const SavedSelectionConnectionFailure(this.servers, this.cause);
  final List<dynamic> servers;
  final Object cause;
}

/// Platform contract consumed by the shared Flutter application.
///
/// Android implements this contract through Kotlin/VpnService in niraNG. The
/// Windows application implements it with the backend under `lib/platform`.
abstract interface class NiranPlatformBackend {
  Stream<Map<dynamic, dynamic>> get events;

  Future<Map<dynamic, dynamic>> initialize();
  Future<Map<dynamic, dynamic>> refreshSubscription();
  Future<void> checkAccessPolicy();
  Future<List<dynamic>> selectServer(String id);
  Future<List<dynamic>> reorderServers(List<String> ids);
  Future<List<dynamic>> updateServerProfile(
    String id,
    Map<String, String> values,
  );
  Future<String> exportServerShareLink(String id);
  Future<Map<dynamic, dynamic>> deleteServer(String id);
  Future<Map<dynamic, dynamic>> restoreDeletedServers();
  Future<void> connect(String? id);
  Future<void> disconnect();
  Future<void> setSystemProxy();
  Future<void> clearSystemProxy();
  Future<void> restartService();
  Future<void> pingServer(String id);
  Future<int> tcpPingServer(String id);
  Future<void> pingAll();
  Future<void> cancelPing();
  Future<void> refreshPublicIp();
  Future<Map<dynamic, dynamic>> updateSettings(Map<String, Object?> values);
  Future<List<dynamic>> getLogs();
  Future<void> clearLogs();
  Future<void> openTelegram();
  Future<void> openExternalUrl(String url);
  Future<void> exitApplication();
  Future<void> recordTelegramDecision(String decision);
  Future<void> recordFlutterError(String message);
}

abstract interface class NiranRestartableBackend {
  Future<void> restartApplication({bool asAdministrator = false});
}

/// Optional profile provisioning contract. Existing platform backends need not
/// implement Aether and cannot silently claim to support these actions.
abstract interface class NiranAetherBackend {
  Future<Map<dynamic, dynamic>> getAetherProfile(String id);
  Future<Map<dynamic, dynamic>> saveAetherProfile({
    String? id,
    required String name,
    required Map<String, Object?> values,
  });
  Future<Map<dynamic, dynamic>> prepareAetherProfile(
    String id, {
    bool rescan = false,
  });
  Future<Map<dynamic, dynamic>> renewAetherIdentity(String id);
  Future<bool> cancelAetherPreparation();
}

abstract interface class NiranAetherSuggestionBackend {
  Future<Map<dynamic, dynamic>> getAetherEndpointSuggestion(
    Map<String, Object?> values,
  );
}

/// Scan an editor draft independently of saved profiles and active identities.
abstract interface class NiranAetherDraftBackend {
  Future<Map<dynamic, dynamic>> scanAetherDraft({
    required String previewId,
    required Map<String, Object?> values,
  });
}
