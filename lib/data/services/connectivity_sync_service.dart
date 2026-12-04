import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';

import '../repository/scheme_repository.dart';
import 'beneficiary_sync_service.dart';
import 'geography_service.dart';
import 'scheme_catalog_sync_service.dart';
import 'storage_service.dart';

class ConnectivitySyncService {
  ConnectivitySyncService._();

  static final ConnectivitySyncService instance =
      ConnectivitySyncService._();

  final Connectivity _connectivity = Connectivity();

  StreamSubscription<List<ConnectivityResult>>? _subscription;

  bool _isSyncing = false;
  Timer? _debounceTimer;

  Future<void> start() async {
    if (_subscription != null) return;

    // Listen for network changes with debounce to update catalog & geography master data.
    // NOTE: Offline beneficiary registrations are NOT auto-synced; they sync when the user taps "Sync" on dashboard.
    _subscription = _connectivity.onConnectivityChanged.listen(
      (results) {
        if (_hasNetwork(results)) {
          _debounceTimer?.cancel();
          _debounceTimer = Timer(const Duration(milliseconds: 1500), () {
            unawaited(syncCatalog());
          });
        }
      },
      onError: (Object error) {
        debugPrint('Connectivity listener error: $error');
      },
    );

    // Refresh catalog & ensure master data asynchronously without blocking app boot.
    try {
      final results = await _connectivity.checkConnectivity();

      if (_hasNetwork(results)) {
        unawaited(syncCatalog());
      }
    } catch (error) {
      debugPrint('Initial connectivity check failed: $error');
    }
  }

  bool _hasNetwork(List<ConnectivityResult> results) {
    return results.any(
      (result) => result != ConnectivityResult.none,
    );
  }

  Future<bool> isConnected() async {
    try {
      final results = await _connectivity.checkConnectivity();
      return _hasNetwork(results);
    } catch (_) {
      return false;
    }
  }

  Future<bool> _hasAuthenticatedSession() async {
    try {
      final token = await StorageService.getAccessToken();
      return token != null &&
          token.trim().isNotEmpty &&
          token != 'offline_session_token';
    } catch (_) {
      return false;
    }
  }

  Future<void> syncCatalog() async {
    if (!(await _hasAuthenticatedSession())) {
      return;
    }

    try {
      await GeographyService().ensureMasterDataSynchronized();
    } catch (ge) {
      debugPrint('Background master data sync error: $ge');
    }
    try {
      await SchemeCatalogSyncService().syncCatalog();
    } catch (se) {
      debugPrint('Scheme rules catalog sync error: $se');
    }
    try {
      await SchemeRepository().syncAllSchemesOnline();
    } catch (se) {
      debugPrint('Online schemes sync error: $se');
    }
  }

  Future<int> syncNow() async {
    if (_isSyncing) return 0;

    _isSyncing = true;

    try {
      final count = await BeneficiarySyncService.instance
          .syncPendingRegistrations();

      debugPrint('Beneficiaries synced: $count');

      await syncCatalog();

      return count;
    } catch (error, stackTrace) {
      debugPrint('Beneficiary sync attempt failed: $error');
      debugPrintStack(stackTrace: stackTrace);

      return 0;
    } finally {
      _isSyncing = false;
    }
  }

  Future<void> dispose() async {
    _debounceTimer?.cancel();
    await _subscription?.cancel();
    _subscription = null;
  }
}
