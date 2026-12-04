import 'scheme_catalog_sync_service.dart';
import '../local/beneficiary_local_dao.dart';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:dio/dio.dart';
import 'package:sqflite/sqflite.dart';

import '../engine/offline_eligibility_engine.dart';
import '../engine/schemes_catalog_data.dart';
import '../local/app_database.dart';
import '../models/eligible_scheme_model.dart';
import '../models/followup_model.dart';
import '../repository/followup_repository.dart';
import '../repository/scheme_repository.dart';
import 'api_service.dart';
import 'beneficiary_sync_service.dart';
import 'storage_service.dart';

class AppliedSchemesSyncResult {
  final bool syncedFromServer;
  final Set<String> appliedSchemeCodes;
  final Set<String> genuineCompletedSchemeCodes;
  final bool hasServerCleared;
  final String? beneficiaryCode;

  const AppliedSchemesSyncResult({
    required this.syncedFromServer,
    required this.appliedSchemeCodes,
    required this.genuineCompletedSchemeCodes,
    required this.hasServerCleared,
    this.beneficiaryCode,
  });
}

class EligibleSchemesRepository {
  final Dio _dio;
  final AppDatabase _appDatabase;
  final FollowupRepository _followupRepository;
  final BeneficiaryLocalDao _localDao;
  final bool _allowRemoteCatalogFallback;

  EligibleSchemesRepository({
    Dio? dio,
    AppDatabase? appDatabase,
    FollowupRepository? followupRepository,
    BeneficiaryLocalDao? localDao,
    bool allowRemoteCatalogFallback = true,
  })  : _dio = dio ?? ApiService().dio,
        _appDatabase = appDatabase ?? AppDatabase.instance,
        _followupRepository = followupRepository ?? FollowupRepository(),
        _localDao = localDao ?? BeneficiaryLocalDao(appDatabase: appDatabase),
        _allowRemoteCatalogFallback = allowRemoteCatalogFallback;

  bool _lastResultFromCache = false;
  bool _lastResultOfflineCalculated = false;
  bool _lastResultOutdatedFallback = false;
  AppliedSchemesSyncResult? _lastAppliedSyncResult;

  bool get lastResultFromCache => _lastResultFromCache;
  bool get lastResultOfflineCalculated => _lastResultOfflineCalculated;
  bool get lastResultOutdatedFallback => _lastResultOutdatedFallback;
  AppliedSchemesSyncResult? get lastAppliedSyncResult => _lastAppliedSyncResult;
  Future<Database> get _db => _appDatabase.database;

  /// Evaluates eligibility online and caches the successful response.
  /// Cascades through candidate endpoints to ensure high reliability:
  /// 1. POST /beneficiaries/$beneficiaryId/eligible-schemes (as documented in PHP controller)
  /// 2. GET /beneficiaries/$beneficiaryId/eligible-schemes (as documented in PHP controller)
  /// 3. GET /followup/beneficiaries/$beneficiaryId (production-verified follow-up endpoint)
  /// If offline, seamlessly falls back to local cache or offline scheme evaluation.
  Future<EligibleSchemesResponse> checkEligibility({
    required int beneficiaryId,
    Map<String, dynamic>? beneficiaryProfile,
  }) async {
    _validateBeneficiaryId(beneficiaryId);

    int effectiveId = beneficiaryId;

    // For local offline beneficiary, attempt to sync to server first if online
    if (beneficiaryId < 0) {
      try {
        await BeneficiarySyncService.instance.syncPendingRegistrations();
        final db = await _db;
        final rows = await db.query(
          'beneficiary_records',
          columns: ['server_id', 'record_state', 'beneficiary_code'],
          where: 'local_id = ?',
          whereArgs: [beneficiaryId.abs()],
          limit: 1,
        );
        if (rows.isNotEmpty &&
            rows.first['record_state'] == 'synced' &&
            rows.first['server_id'] != null) {
          effectiveId = (rows.first['server_id'] as num).toInt();
          await StorageService.migrateAppliedSchemesToServerBeneficiary(
            localBeneficiaryId: beneficiaryId,
            serverBeneficiaryId: effectiveId,
            newBeneficiaryCode: rows.first['beneficiary_code']?.toString(),
          );
        }
      } catch (_) {}
    }

    // Retrieve or merge beneficiary demographic profile
    Map<String, dynamic> bProfile = Map<String, dynamic>.from(
      beneficiaryProfile ?? await _getBeneficiaryData(beneficiaryId) ?? {},
    );
    if (bProfile.isEmpty && effectiveId != beneficiaryId) {
      bProfile = Map<String, dynamic>.from(
        await _getBeneficiaryData(effectiveId) ?? {},
      );
    }
    bProfile['id'] ??= (effectiveId > 0 ? effectiveId : beneficiaryId);

    dynamic responseData;
    bool usedFollowupEndpoint = false;
    DioException? lastDioError;

    // Only query server APIs if we have a positive server ID
    if (effectiveId > 0) {
      final Map<String, dynamic> requestPayload = {
        'status': 'both',
        'complete': true,
      };
      // Do not blindly send stale SQLite registration draft answers to overwrite server assessment answers
      if (bProfile['answers'] is Map &&
          (bProfile['answers'] as Map).isNotEmpty &&
          bProfile['_from_local_draft'] != true) {
        final answers = Map<String, dynamic>.from(bProfile['answers'] as Map);
        _preserveAndNormalizeChildAnswers(effectiveId, answers);
        requestPayload['answers'] = answers;
      }

      // 1. First attempt: POST /beneficiaries/$effectiveId/eligible-schemes
      try {
        final response = await _dio.post(
          '/beneficiaries/$effectiveId/eligible-schemes',
          data: requestPayload,
        );
        if (response.data is Map &&
            (response.data['success'] == true || response.data['data'] != null)) {
          responseData = response.data;
        }
      } on DioException catch (e) {
        lastDioError = e;
        debugPrint(
          'POST /beneficiaries/$effectiveId/eligible-schemes failed: ${e.message}',
        );
      } catch (e) {
        debugPrint('POST eligible-schemes unexpected error: $e');
      }

      // 2. Second attempt: GET /beneficiaries/$effectiveId/eligible-schemes
      if (responseData == null) {
        try {
          final response = await _dio.get(
            '/beneficiaries/$effectiveId/eligible-schemes',
            queryParameters: {'status': 'both'},
          );
          if (response.data is Map &&
              (response.data['success'] == true ||
                  response.data['data'] != null)) {
            responseData = response.data;
          }
        } on DioException catch (e) {
          lastDioError = e;
          debugPrint(
            'GET /beneficiaries/$effectiveId/eligible-schemes failed: ${e.message}',
          );
        } catch (e) {
          debugPrint('GET eligible-schemes unexpected error: $e');
        }
      }

      // 3. Third attempt: GET /followup/beneficiaries/$effectiveId (production-verified specification endpoint)
      if (responseData == null) {
        try {
          final response = await _dio.get(
            '/followup/beneficiaries/$effectiveId',
          );
          if (response.data is Map &&
              (response.data['success'] == true ||
                  response.data['data'] != null)) {
            responseData = response.data;
            usedFollowupEndpoint = true;
          }
        } on DioException catch (e) {
          lastDioError = e;
          debugPrint(
            'GET /followup/beneficiaries/$effectiveId failed: ${e.message}',
          );
        } catch (e) {
          debugPrint('GET followup/beneficiaries unexpected error: $e');
        }
      }
    }

    final benCodeHint = bProfile['beneficiary_code']?.toString();

    // If online succeeded, parse, persist local attributes for offline recalculation,
    // sync authoritative Already Applied state, and cache server response safely
    if (responseData != null) {
      final parsed = _parseResponse(responseData);
      _lastResultFromCache = false;
      _lastResultOfflineCalculated = false;
      _lastResultOutdatedFallback = false;
      await _persistAttributesMap(beneficiaryId, bProfile, source: 'online_check');
      if (parsed.beneficiary.isNotEmpty) {
        await _persistAttributesMap(beneficiaryId, parsed.beneficiary, source: 'online_response');
      }
      await _saveEligibilityCache(beneficiaryId, responseData);
      if (effectiveId != beneficiaryId) {
        await _persistAttributesMap(effectiveId, bProfile, source: 'online_check');
        await _saveEligibilityCache(effectiveId, responseData);
      }
      if (effectiveId > 0) {
        await syncPendingAlreadyApplied(onlyBeneficiaryId: effectiveId);
      }
      _lastAppliedSyncResult = await syncAppliedStateFromServer(
        beneficiaryId: beneficiaryId,
        effectiveId: effectiveId,
        beneficiaryCode: parsed.beneficiary['beneficiary_code']?.toString() ?? benCodeHint,
        rawFollowupResponse: usedFollowupEndpoint && responseData is Map
            ? Map<String, dynamic>.from(responseData)
            : null,
      );
      return parsed;
    }

    // Offline fallback for applied state (preserves last successfully synced SharedPreferences)
    _lastAppliedSyncResult = await _readOfflineAppliedState(
      beneficiaryId: beneficiaryId,
      beneficiaryCode: benCodeHint,
    );

    // Offline / network failure: run fresh local eligibility calculation from SQLite first
    final offlineEvaluation = await _evaluateOfflineEligibility(
      beneficiaryId,
      beneficiaryProfile: bProfile,
    );
    if (offlineEvaluation != null) {
      _lastResultFromCache = true;
      _lastResultOfflineCalculated = true;
      _lastResultOutdatedFallback = false;
      return offlineEvaluation;
    }

    // Outdated fallback: ONLY used when fresh local calculation genuinely cannot run
    final cached = await _readEligibilityCache(beneficiaryId);
    if (cached != null && !_isStaleOrIncompleteCache(cached)) {
      _lastResultFromCache = true;
      _lastResultOfflineCalculated = false;
      _lastResultOutdatedFallback = true;
      return _parseResponse(cached);
    }
    if (effectiveId > 0) {
      final serverCached = await _readEligibilityCache(effectiveId);
      if (serverCached != null && !_isStaleOrIncompleteCache(serverCached)) {
        _lastResultFromCache = true;
        _lastResultOfflineCalculated = false;
        _lastResultOutdatedFallback = true;
        return _parseResponse(serverCached);
      }
    }

    if (lastDioError != null) {
      throw lastDioError;
    }

    throw Exception('Unable to evaluate eligible schemes.');
  }

  /// Fetches previously stored eligibility matches from the API.
  Future<EligibleSchemesResponse> getStoredEligibility({
    required int beneficiaryId,
    Map<String, dynamic>? beneficiaryProfile,
  }) async {
    _validateBeneficiaryId(beneficiaryId);

    dynamic responseData;
    DioException? lastDioError;

    if (beneficiaryId > 0) {
      // 1. Try GET /beneficiaries/$beneficiaryId/eligible-schemes
      try {
        final response = await _dio.get(
          '/beneficiaries/$beneficiaryId/eligible-schemes',
          queryParameters: {'status': 'both'},
        );
        if (response.data is Map &&
            (response.data['success'] == true || response.data['data'] != null)) {
          responseData = response.data;
        }
      } on DioException catch (e) {
        lastDioError = e;
      } catch (_) {}

      // 2. Try GET /followup/beneficiaries/$beneficiaryId
      if (responseData == null) {
        try {
          final response = await _dio.get(
            '/followup/beneficiaries/$beneficiaryId',
          );
          if (response.data is Map &&
              (response.data['success'] == true ||
                  response.data['data'] != null)) {
            responseData = response.data;
          }
        } on DioException catch (e) {
          lastDioError = e;
        } catch (_) {}
      }
    }

    if (responseData != null) {
      final parsed = _parseResponse(responseData);
      _lastResultFromCache = false;
      _lastResultOfflineCalculated = false;
      _lastResultOutdatedFallback = false;
      if (beneficiaryProfile != null) {
        await _persistAttributesMap(beneficiaryId, beneficiaryProfile, source: 'online_stored');
      }
      await _saveEligibilityCache(beneficiaryId, responseData);
      if (beneficiaryId > 0) {
        await syncPendingAlreadyApplied(onlyBeneficiaryId: beneficiaryId);
      }
      _lastAppliedSyncResult = await syncAppliedStateFromServer(
        beneficiaryId: beneficiaryId,
        effectiveId: beneficiaryId,
        beneficiaryCode: parsed.beneficiary['beneficiary_code']?.toString() ??
            beneficiaryProfile?['beneficiary_code']?.toString(),
      );
      return parsed;
    }

    _lastAppliedSyncResult = await _readOfflineAppliedState(
      beneficiaryId: beneficiaryId,
      beneficiaryCode: beneficiaryProfile?['beneficiary_code']?.toString(),
    );

    final offlineEvaluation = await _evaluateOfflineEligibility(
      beneficiaryId,
      beneficiaryProfile: beneficiaryProfile,
    );
    if (offlineEvaluation != null) {
      _lastResultFromCache = true;
      _lastResultOfflineCalculated = true;
      _lastResultOutdatedFallback = false;
      return offlineEvaluation;
    }

    final cached = await _readEligibilityCache(beneficiaryId);
    if (cached != null && !_isStaleOrIncompleteCache(cached)) {
      _lastResultFromCache = true;
      _lastResultOfflineCalculated = false;
      _lastResultOutdatedFallback = true;
      return _parseResponse(cached);
    }

    if (lastDioError != null) {
      throw lastDioError;
    }

    throw Exception('Unable to load stored eligibility.');
  }

  /// Fetches authoritative mobile_scheme_followups state from GET /followup/beneficiaries/{id},
  /// identifies schemes marked "Already applied prior to enrollment", preserves genuine
  /// benefit-received records, and replaces stale SharedPreferences selections.
  Future<AppliedSchemesSyncResult> syncAppliedStateFromServer({
    required int beneficiaryId,
    int? effectiveId,
    String? beneficiaryCode,
    Map<String, dynamic>? rawFollowupResponse,
  }) async {
    final targetId = effectiveId ?? beneficiaryId;
    if (targetId <= 0) {
      return _readOfflineAppliedState(
        beneficiaryId: beneficiaryId,
        beneficiaryCode: beneficiaryCode,
      );
    }

    try {
      final BeneficiaryFollowupProfile profile = rawFollowupResponse != null
          ? BeneficiaryFollowupProfile.fromJson(rawFollowupResponse)
          : await _followupRepository.getBeneficiaryFollowup(targetId);

      final resolvedCode = profile.beneficiaryCode.trim().isNotEmpty
          ? profile.beneficiaryCode.trim()
          : (beneficiaryCode?.trim().isNotEmpty == true ? beneficiaryCode!.trim() : null);

      final Set<String> serverApplied = {};
      final Set<String> genuineCompleted = {};
      bool hasServerCleared = false;

      for (final item in profile.eligibleSchemes) {
        final code = item.schemeCode.trim();
        if (code.isEmpty) continue;
        final fu = item.followup;
        if (fu == null) continue;

        if (fu.isAlreadyAppliedPrior) {
          serverApplied.add(code);
        } else if (fu.isGenuineBenefitCompleted) {
          genuineCompleted.add(code);
        } else if (fu.wasAlreadyAppliedCleared) {
          hasServerCleared = true;
        }
      }

      final bool? surveyOverride =
          (serverApplied.isNotEmpty || hasServerCleared) ? true : null;

      await StorageService.replaceAppliedSchemeCodesFromServer(
        targetId,
        serverApplied,
        beneficiaryCode: resolvedCode,
        surveyCompletedOverride: surveyOverride,
      );
      if (beneficiaryId != targetId) {
        await StorageService.replaceAppliedSchemeCodesFromServer(
          beneficiaryId,
          serverApplied,
          beneficiaryCode: resolvedCode,
          surveyCompletedOverride: surveyOverride,
        );
      }

      return AppliedSchemesSyncResult(
        syncedFromServer: true,
        appliedSchemeCodes: serverApplied,
        genuineCompletedSchemeCodes: genuineCompleted,
        hasServerCleared: hasServerCleared,
        beneficiaryCode: resolvedCode,
      );
    } catch (e) {
      debugPrint('Failed to sync applied state from server (using offline cache): $e');
      return _readOfflineAppliedState(
        beneficiaryId: beneficiaryId,
        beneficiaryCode: beneficiaryCode,
      );
    }
  }

  Future<AppliedSchemesSyncResult> _readOfflineAppliedState({
    required int beneficiaryId,
    String? beneficiaryCode,
  }) async {
    final cached = await StorageService.getAppliedSchemeCodes(
      beneficiaryId,
      beneficiaryCode,
    );
    return AppliedSchemesSyncResult(
      syncedFromServer: false,
      appliedSchemeCodes: cached,
      genuineCompletedSchemeCodes: const <String>{},
      hasServerCleared: false,
      beneficiaryCode: beneficiaryCode,
    );
  }

  /// Persists coordinator selections both to server (add & revert diffs) and local cache.
  /// Never modifies or reverts genuine benefit-received records.
  Future<AppliedSchemesSyncResult> submitAlreadyAppliedSelection({
    required int beneficiaryId,
    required Set<String> selectedCodes,
    required Set<String> previousServerAppliedCodes,
    required Set<String> genuineCompletedCodes,
    required List<EligibleSchemeModel> eligibleSchemes,
    String? beneficiaryCode,
  }) async {
    final safeSelected = selectedCodes.difference(genuineCompletedCodes);
    final toAdd = safeSelected.difference(previousServerAppliedCodes);
    final toRemove = previousServerAppliedCodes
        .difference(safeSelected)
        .difference(genuineCompletedCodes);

    final Map<String, int> codeToSchemeId = {};
    for (final s in eligibleSchemes) {
      if (s.schemeCode.isNotEmpty && s.schemeId != null && s.schemeId! > 0) {
        codeToSchemeId[s.schemeCode] = s.schemeId!;
      }
    }

    await StorageService.saveAppliedSchemeCodes(
      beneficiaryId,
      safeSelected,
      beneficiaryCode,
    );
    await StorageService.markAppliedSurveyCompleted(
      beneficiaryId,
      true,
      beneficiaryCode,
    );

    if (beneficiaryId <= 0) {
      try {
        await _localDao.enqueueAlreadyAppliedSync(
          beneficiaryId: beneficiaryId,
          schemeCodes: safeSelected,
          schemeIdMap: codeToSchemeId,
          beneficiaryCode: beneficiaryCode,
          surveyCompleted: true,
        );
      } catch (e) {
        debugPrint('Skipped SQLite already-applied queue enqueue: $e');
      }
      return AppliedSchemesSyncResult(
        syncedFromServer: false,
        appliedSchemeCodes: safeSelected,
        genuineCompletedSchemeCodes: genuineCompletedCodes,
        hasServerCleared: false,
        beneficiaryCode: beneficiaryCode,
      );
    }

    final today = DateTime.now().toIso8601String().split('T').first;
    bool allSynced = true;

    for (final code in toAdd) {
      final schemeId = codeToSchemeId[code];
      if (schemeId == null) continue;
      try {
        await _followupRepository.recordFollowup(
          RecordFollowupPayload(
            beneficiaryId: beneficiaryId,
            schemeId: schemeId,
            status: 'Complete',
            notes: kAlreadyAppliedNotes,
            benefitReceivedDate: today,
          ),
        );
      } catch (e) {
        allSynced = false;
        debugPrint('Failed to sync added applied scheme $code: $e');
      }
    }

    for (final code in toRemove) {
      final schemeId = codeToSchemeId[code];
      if (schemeId == null) continue;
      try {
        await _followupRepository.recordFollowup(
          RecordFollowupPayload(
            beneficiaryId: beneficiaryId,
            schemeId: schemeId,
            status: 'Pending',
            pendingReason: 'Not applied yet',
            notes: kAlreadyAppliedClearedNotes,
          ),
        );
      } catch (e) {
        allSynced = false;
        debugPrint('Failed to revert unselected applied scheme $code: $e');
      }
    }

    if (allSynced) {
      await StorageService.replaceAppliedSchemeCodesFromServer(
        beneficiaryId,
        safeSelected,
        beneficiaryCode: beneficiaryCode,
        surveyCompletedOverride: true,
      );
      try {
        await _localDao.markAlreadyAppliedQueueSyncedForBeneficiary(beneficiaryId);
      } catch (_) {}
    } else {
      try {
        await _localDao.enqueueAlreadyAppliedSync(
          beneficiaryId: beneficiaryId,
          schemeCodes: safeSelected,
          schemeIdMap: codeToSchemeId,
          beneficiaryCode: beneficiaryCode,
          surveyCompleted: true,
        );
      } catch (_) {}
    }

    return AppliedSchemesSyncResult(
      syncedFromServer: allSynced,
      appliedSchemeCodes: safeSelected,
      genuineCompletedSchemeCodes: genuineCompletedCodes,
      hasServerCleared: toRemove.isNotEmpty,
      beneficiaryCode: beneficiaryCode,
    );
  }

  /// Flushes queued offline Already Applied scheme selections to backend after
  /// beneficiary registration sync or connectivity restoration.
  /// - Resolves server ID when offline registration has synced
  /// - Prevents duplicate POSTs if already persisted on server
  /// - Uses timestamp conflict resolution so newer Web Admin updates are not overwritten
  Future<int> syncPendingAlreadyApplied({int? onlyBeneficiaryId}) async {
    List<Map<String, dynamic>> pendingItems = [];
    try {
      pendingItems = await _localDao.getPendingAlreadyAppliedQueue(
        beneficiaryId: onlyBeneficiaryId,
      );
    } catch (_) {
      return 0;
    }

    if (pendingItems.isEmpty) return 0;

    int syncedCount = 0;
    final today = DateTime.now().toIso8601String().split('T').first;

    for (final item in pendingItems) {
      final queueId = (item['id'] as num?)?.toInt();
      final decoded = item['decoded_payload'] is Map
          ? Map<String, dynamic>.from(item['decoded_payload'] as Map)
          : <String, dynamic>{};

      int targetBenId = (decoded['beneficiary_id'] as num?)?.toInt() ??
          (item['entity_local_id'] as num?)?.toInt() ??
          0;
      String? benCode = decoded['beneficiary_code']?.toString();
      final queuedCodes = (decoded['scheme_codes'] as List? ?? [])
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .toSet();
      final rawSchemeIdMap = decoded['scheme_id_map'] is Map
          ? Map<String, dynamic>.from(decoded['scheme_id_map'] as Map)
          : <String, dynamic>{};
      final queuedAt = DateTime.tryParse(decoded['queued_at']?.toString() ?? '');

      if (queueId == null || targetBenId == 0) continue;

      if (targetBenId < 0) {
        try {
          final db = await _db;
          final benRows = await db.query(
            'beneficiary_records',
            columns: ['server_id', 'record_state', 'beneficiary_code'],
            where: 'local_id = ?',
            whereArgs: [targetBenId.abs()],
            limit: 1,
          );
          if (benRows.isEmpty ||
              benRows.first['record_state'] != 'synced' ||
              benRows.first['server_id'] == null) {
            continue;
          }
          final serverId = (benRows.first['server_id'] as num).toInt();
          final serverCode = benRows.first['beneficiary_code']?.toString();
          await _localDao.migrateAlreadyAppliedQueue(
            localBeneficiaryId: targetBenId,
            serverBeneficiaryId: serverId,
            beneficiaryCode: serverCode ?? benCode,
          );
          await StorageService.migrateAppliedSchemesToServerBeneficiary(
            localBeneficiaryId: targetBenId,
            serverBeneficiaryId: serverId,
            oldBeneficiaryCode: benCode,
            newBeneficiaryCode: serverCode ?? benCode,
          );
          targetBenId = serverId;
          benCode = serverCode ?? benCode;
        } catch (_) {
          continue;
        }
      }

      if (targetBenId <= 0) continue;

      try {
        final serverProfile = await _followupRepository.getBeneficiaryFollowup(targetBenId);
        final resolvedCode = serverProfile.beneficiaryCode.trim().isNotEmpty
            ? serverProfile.beneficiaryCode.trim()
            : benCode;

        bool serverIsNewer = false;
        final Set<String> alreadyOnServer = {};
        final Set<String> genuineOnServer = {};
        final Map<String, int> serverCodeToSchemeId = {};

        for (final s in serverProfile.eligibleSchemes) {
          final code = s.schemeCode.trim();
          if (code.isNotEmpty && s.schemeId > 0) {
            serverCodeToSchemeId[code] = s.schemeId;
          }
          final fu = s.followup;
          if (fu == null) continue;

          if (fu.isAlreadyAppliedPrior) {
            alreadyOnServer.add(code);
          } else if (fu.isGenuineBenefitCompleted) {
            genuineOnServer.add(code);
          }

          if (queuedAt != null && fu.lastUpdatedAt != null) {
            final serverTs = DateTime.tryParse(fu.lastUpdatedAt!.trim());
            if (serverTs != null && serverTs.toUtc().isAfter(queuedAt.toUtc())) {
              serverIsNewer = true;
            }
          }
        }

        if (serverIsNewer) {
          await syncAppliedStateFromServer(
            beneficiaryId: targetBenId,
            effectiveId: targetBenId,
            beneficiaryCode: resolvedCode,
          );
          await StorageService.markAppliedSurveyCompleted(
            targetBenId,
            true,
            resolvedCode,
          );
          await _localDao.markAlreadyAppliedQueueSynced(queueId);
          syncedCount++;
          continue;
        }

        bool allSucceeded = true;
        for (final code in queuedCodes) {
          if (alreadyOnServer.contains(code) || genuineOnServer.contains(code)) {
            continue;
          }
          final schemeId = (rawSchemeIdMap[code] as num?)?.toInt() ??
              serverCodeToSchemeId[code];
          if (schemeId == null || schemeId <= 0) continue;

          try {
            await _followupRepository.recordFollowup(
              RecordFollowupPayload(
                beneficiaryId: targetBenId,
                schemeId: schemeId,
                status: 'Complete',
                notes: kAlreadyAppliedNotes,
                benefitReceivedDate: today,
              ),
            );
          } catch (e) {
            allSucceeded = false;
            await _localDao.markAlreadyAppliedQueueFailed(queueId, e.toString());
            break;
          }
        }

        if (allSucceeded) {
          await StorageService.markAppliedSurveyCompleted(
            targetBenId,
            true,
            resolvedCode,
          );
          await syncAppliedStateFromServer(
            beneficiaryId: targetBenId,
            effectiveId: targetBenId,
            beneficiaryCode: resolvedCode,
          );
          await _localDao.markAlreadyAppliedQueueSynced(queueId);
          syncedCount++;
        }
      } catch (e) {
        await _localDao.markAlreadyAppliedQueueFailed(queueId, e.toString());
      }
    }

    return syncedCount;
  }

  void _validateBeneficiaryId(int beneficiaryId) {
    if (beneficiaryId == 0) {
      throw ArgumentError('Invalid beneficiary ID.');
    }
  }

  Future<void> _saveEligibilityCache(
    int beneficiaryId,
    dynamic responseData,
  ) async {
    try {
      if (responseData is! Map) return;

      final json = Map<String, dynamic>.from(responseData);
      if (json['success'] != true && json['data'] == null) return;

      final db = await _db;
      await db.insert('eligibility_cache', {
        'beneficiary_id': beneficiaryId,
        'data': jsonEncode(json),
        'cached_at': DateTime.now().toIso8601String(),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    } catch (e) {
      debugPrint('Failed to save eligibility cache: $e');
    }
  }

  Future<Map<String, dynamic>?> _readEligibilityCache(int beneficiaryId) async {
    try {
      final db = await _db;
      final rows = await db.query(
        'eligibility_cache',
        columns: ['data'],
        where: 'beneficiary_id = ?',
        whereArgs: [beneficiaryId],
        limit: 1,
      );

      if (rows.isEmpty) return null;

      return Map<String, dynamic>.from(
        jsonDecode(rows.first['data'] as String) as Map,
      );
    } catch (e) {
      debugPrint('Failed to read eligibility cache: $e');
      return null;
    }
  }

  /// Detects whether cached eligibility results are stale or incomplete.
  /// Rejects dummy 100/100 results and evaluations truncated due to partial single-page sync.
  bool _isStaleOrIncompleteCache(Map<String, dynamic> json) {
    try {
      final summary =
          json['summary'] as Map<String, dynamic>? ??
          (json['data'] is Map
              ? (json['data']['summary'] as Map<String, dynamic>? ?? {})
              : {});
      final total = (summary['total_evaluated'] as num?)?.toInt() ?? 0;
      final eligible = (summary['eligible_count'] as num?)?.toInt() ?? 0;
      // Discard dummy 100/100 caches
      if (total >= 50 && total == eligible) return true;
      // Discard incomplete / truncated evaluations (like the 51 schemes evaluation from single-page cache)
      if (total > 0 && total < 60) return true;
      return false;
    } catch (_) {
      return false;
    }
  }

  void _mergeNonEmptyInto(Map<String, dynamic> target, Map<String, dynamic> source) {
    source.forEach((k, v) {
      if (v == null) return;
      if (k == 'answers' && v is Map) {
        final existingAnswers = target['answers'] is Map
            ? Map<String, dynamic>.from(target['answers'] as Map)
            : <String, dynamic>{};
        (v).forEach((ak, av) {
          if (av != null && av.toString().trim().isNotEmpty) {
            existingAnswers[ak.toString()] = av;
          }
        });
        target['answers'] = existingAnswers;
        return;
      }
      if (v is String && v.trim().isEmpty) return;
      if (v is List && v.isEmpty && target[k] is List && (target[k] as List).isNotEmpty) {
        return;
      }
      target[k] = v;
    });
  }

  Future<Map<String, dynamic>?> _getBeneficiaryData(
    int beneficiaryId, {
    Map<String, dynamic>? overlayProfile,
  }) async {
    final Database db;
    try {
      db = await _db;
    } catch (_) {
      return overlayProfile != null ? Map<String, dynamic>.from(overlayProfile) : null;
    }
    final absId = beneficiaryId.abs();
    final Map<String, dynamic> merged = {};
    bool foundAnySource = false;

    // 1. Base summary from beneficiary_cache
    if (beneficiaryId > 0) {
      try {
        final rows = await db.query(
          'beneficiary_cache',
          where: 'server_id = ?',
          whereArgs: [beneficiaryId],
          limit: 1,
        );
        if (rows.isNotEmpty) {
          final data = jsonDecode(rows.first['data'] as String);
          if (data is Map) {
            _mergeNonEmptyInto(merged, Map<String, dynamic>.from(data));
            foundAnySource = true;
          }
        }
      } catch (_) {}
    }

    // 2. Local registration/sync draft in beneficiary_records (contains complete answers!)
    try {
      final rows = await db.query(
        'beneficiary_records',
        where: beneficiaryId < 0 ? 'local_id = ?' : 'server_id = ?',
        whereArgs: [beneficiaryId < 0 ? absId : beneficiaryId],
        limit: 1,
      );
      if (rows.isNotEmpty) {
        foundAnySource = true;
        final row = rows.first;
        Map<String, dynamic> bMap = {};
        if (row['form_data'] != null) {
          try {
            final formData = jsonDecode(row['form_data'] as String);
            if (formData is Map && formData['payload'] is Map) {
              bMap = Map<String, dynamic>.from(formData['payload'] as Map);
            } else if (formData is Map) {
              bMap = Map<String, dynamic>.from(formData);
            }
          } catch (_) {}
        }
        bMap['_from_local_draft'] = true;
        if (bMap['answers'] is Map) {
          final answers = Map<String, dynamic>.from(bMap['answers'] as Map);
          answers.forEach((k, v) {
            if (!bMap.containsKey(k) || bMap[k] == null) {
              bMap[k] = v;
            }
          });
        }
        for (final col in [
          'name',
          'dob',
          'gender',
          'mobile',
          'state_id',
          'district_id',
          'block_id',
          'gram_panchayat_id',
          'village_id',
          'village_name',
          'area_type',
          'beneficiary_code',
        ]) {
          if (row[col] != null &&
              (!bMap.containsKey(col) ||
                  bMap[col] == null ||
                  bMap[col].toString().trim().isEmpty)) {
            bMap[col] = row[col];
          }
        }
        _mergeNonEmptyInto(merged, bMap);
      }
    } catch (_) {}

    // 3. Server-fetched details in geography_cache (beneficiary_details_$id)
    try {
      final rows = await db.query(
        'geography_cache',
        where: 'cache_key = ?',
        whereArgs: ['beneficiary_details_$beneficiaryId'],
        limit: 1,
      );
      if (rows.isNotEmpty) {
        final data = jsonDecode(rows.first['data'] as String);
        if (data is Map) {
          _mergeNonEmptyInto(merged, Map<String, dynamic>.from(data));
          foundAnySource = true;
        }
      }
    } catch (_) {}

    // 4. Persisted structured beneficiary_profile_attributes from SQLite
    try {
      final attrRows = await db.query(
        'beneficiary_profile_attributes',
        where: 'beneficiary_id = ?',
        whereArgs: [beneficiaryId],
      );
      if (attrRows.isNotEmpty) {
        foundAnySource = true;
        for (final row in attrRows) {
          final key = row['attribute_key']?.toString() ?? '';
          if (key.isEmpty) continue;
          if (row['value_bool'] != null) {
            merged[key] = row['value_bool'];
          } else if (row['value_number'] != null) {
            merged[key] = row['value_number'];
          } else if (row['value_text'] != null &&
              row['value_text'].toString().trim().isNotEmpty) {
            merged[key] = row['value_text'];
          } else if (row['value_date'] != null) {
            merged[key] = row['value_date'];
          }
        }
      }
    } catch (_) {}

    // 5. Caller-supplied overlay profile (preserving non-empty values)
    if (overlayProfile != null && overlayProfile.isNotEmpty) {
      _mergeNonEmptyInto(merged, overlayProfile);
    }

    // 6. Uploaded documents cache (beneficiary_documents_cache or geography_cache)
    try {
      final docRows = await db.query(
        'beneficiary_documents_cache',
        where: 'beneficiary_id = ?',
        whereArgs: [beneficiaryId],
      );
      if (docRows.isNotEmpty) {
        merged['_uploaded_documents'] = docRows.map((r) {
          if (r['data'] != null) {
            try {
              final d = jsonDecode(r['data'] as String);
              if (d is Map) return Map<String, dynamic>.from(d);
            } catch (_) {}
          }
          return {
            'id': r['id'],
            'document_type_id': r['document_type_id'],
            'code': r['code'],
            'document_name': r['document_name'],
            'verification_status': r['verification_status'],
          };
        }).toList();
      } else {
        final legacyDocRows = await db.query(
          'geography_cache',
          where: 'cache_key = ?',
          whereArgs: ['beneficiary_documents_$beneficiaryId'],
          limit: 1,
        );
        if (legacyDocRows.isNotEmpty) {
          final decoded = jsonDecode(legacyDocRows.first['data'] as String);
          final rawItems = decoded is Map
              ? (decoded['items'] ?? decoded['documents'] ?? decoded['data'])
              : (decoded is List ? decoded : null);
          if (rawItems is List && rawItems.isNotEmpty) {
            merged['_uploaded_documents'] = rawItems
                .whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e))
                .toList();
          }
        }
      }
    } catch (_) {}

    if (!foundAnySource && (overlayProfile == null || overlayProfile.isEmpty)) {
      return null;
    }

    _normalizeBeneficiaryData(merged);
    return merged;
  }

  Future<void> _persistAttributesMap(
    int beneficiaryId,
    Map<String, dynamic> raw, {
    String source = 'api',
  }) async {
    if (beneficiaryId == 0 || raw.isEmpty) return;
    try {
      final db = await _db;
      final now = DateTime.now().toIso8601String();
      final Map<String, dynamic> flat = {};
      raw.forEach((k, v) {
        if (k == 'answers' ||
            k == 'members' ||
            k == '_children' ||
            k == '_uploaded_documents' ||
            k == '_from_local_draft') {
          return;
        }
        if (v != null && v.toString().trim().isNotEmpty) {
          flat[k] = v;
        }
      });
      if (raw['answers'] is Map) {
        (raw['answers'] as Map).forEach((k, v) {
          if (v != null && v.toString().trim().isNotEmpty) {
            flat[k.toString()] = v;
          }
        });
      }
      if (flat.isEmpty) return;

      await db.transaction((txn) async {
        final batch = txn.batch();
        flat.forEach((key, val) {
          String? textVal;
          double? numVal;
          int? boolVal;
          if (val is bool) {
            boolVal = val ? 1 : 0;
            textVal = val ? 'Yes' : 'No';
          } else if (val is num) {
            numVal = val.toDouble();
            textVal = val.toString();
          } else {
            textVal = val.toString().trim();
            final parsedNum = double.tryParse(textVal);
            if (parsedNum != null) {
              numVal = parsedNum;
            }
          }
          batch.insert(
            'beneficiary_profile_attributes',
            {
              'beneficiary_id': beneficiaryId,
              'attribute_key': key,
              'value_text': textVal,
              'value_number': numVal,
              'value_bool': boolVal,
              'value_date': null,
              'source': source,
              'updated_at': now,
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        });
        await batch.commit(noResult: true);
      });
    } catch (e) {
      debugPrint('Failed to persist beneficiary_profile_attributes: $e');
    }
  }

  void _normalizeBeneficiaryData(Map<String, dynamic> bMap) {
    if (!bMap.containsKey('children_under_18') && bMap.containsKey('children_below_18')) {
      bMap['children_under_18'] = bMap['children_below_18'];
    }
    if (!bMap.containsKey('children_in_school') && bMap.containsKey('children_enrolled_in_school')) {
      bMap['children_in_school'] = bMap['children_enrolled_in_school'];
    }
    if (bMap['answers'] is Map) {
      final answers = Map<String, dynamic>.from(bMap['answers'] as Map);
      if (!answers.containsKey('children_under_18') && answers.containsKey('children_below_18')) {
        answers['children_under_18'] = answers['children_below_18'];
      }
      if (!answers.containsKey('children_in_school') && answers.containsKey('children_enrolled_in_school')) {
        answers['children_in_school'] = answers['children_enrolled_in_school'];
      }
      bMap['answers'] = answers;
    }
  }

  void _preserveAndNormalizeChildAnswers(int beneficiaryId, Map<String, dynamic> answers) {
    if (!answers.containsKey('children_under_18') && answers.containsKey('children_below_18')) {
      answers['children_under_18'] = answers['children_below_18'];
    }
    if (!answers.containsKey('children_in_school') && answers.containsKey('children_enrolled_in_school')) {
      answers['children_in_school'] = answers['children_enrolled_in_school'];
    }
    final gCount = int.tryParse('${answers['girl_child_count']}') ?? 0;
    final bCount = int.tryParse('${answers['boy_child_count']}') ?? 0;
    if (gCount > 0 || bCount > 0) {
      answers['has_children'] = 'Yes';
    }
  }

  bool _hasUsableProfileForOfflineEval(Map<String, dynamic> b) {
    const profileSignals = [
      'gender',
      'age',
      'dob',
      'state_id',
      'current_state_id',
      'answers',
      'annual_income',
      'social_category',
      'occupation',
      'marital_status',
      'has_aadhaar',
      'has_bank_account',
      'area_type',
    ];
    for (final key in profileSignals) {
      final val = b[key];
      if (val is Map && val.isNotEmpty) return true;
      if (val != null && val.toString().trim().isNotEmpty) return true;
    }
    return false;
  }

  /// Evaluates eligibility offline by matching the beneficiary's actual demographic,
  /// vulnerability, documentation, and member profile from SQLite against the
  /// synchronized scheme catalog using OfflineEligibilityEngine.
  Future<EligibleSchemesResponse?> _evaluateOfflineEligibility(
    int beneficiaryId, {
    Map<String, dynamic>? beneficiaryProfile,
  }) async {
    try {
      // 1. Merge latest persisted SQLite data + caller-supplied profile fields
      final merged = await _getBeneficiaryData(
        beneficiaryId,
        overlayProfile: beneficiaryProfile,
      );
      if (merged == null || !_hasUsableProfileForOfflineEval(merged)) {
        return null;
      }
      final b = Map<String, dynamic>.from(merged);
      b['id'] ??= beneficiaryId;

      // 2. Load children/members from SQLite if not already present
      if (!b.containsKey('_children') ||
          (b['_children'] is List && (b['_children'] as List).isEmpty)) {
        try {
          final targetBenId = beneficiaryId > 0
              ? beneficiaryId
              : ((b['server_id'] as num?)?.toInt() ?? beneficiaryId.abs());
          final members = await _localDao.getMembersByBeneficiary(targetBenId);
          if (members.isNotEmpty) {
            b['members'] = members;
            final List<Map<String, dynamic>> childList = [];
            for (final m in members) {
              final rel = (m['relation'] ?? '').toString().toLowerCase();
              final age = (m['age'] as num?)?.toInt();
              if (['son', 'daughter', 'child'].contains(rel) ||
                  (age != null && age < 18)) {
                childList.add(m);
              }
            }
            b['_children'] = childList;
          }
        } catch (_) {}
      }

      // 3. Load latest valid synchronized catalog (never overwrite with bundled!)
      final catalogService = SchemeCatalogSyncService(appDatabase: _appDatabase);
      final syncedCatalog = await catalogService.getActiveCatalog();
      SynchronizedCatalog catalog;
      if (syncedCatalog != null) {
        catalog = syncedCatalog;
      } else {
        // Only fall back to local scheme_cache / bundled catalog before first sync
        List<Map<String, Object?>> rows = [];
        try {
          final db = await _db;
          rows = await db.query('scheme_cache', columns: ['data']);
          if (rows.isEmpty && _allowRemoteCatalogFallback) {
            try {
              await SchemeRepository().syncAllSchemesOnline();
              rows = await db.query('scheme_cache', columns: ['data']);
            } catch (_) {}
          }
        } catch (_) {}

        if (rows.isNotEmpty) {
          final Map<int, Map<String, dynamic>> schemesMap = {};
          for (final s in kBundledSchemes) {
            final id = (s['id'] as num?)?.toInt();
            if (id != null) schemesMap[id] = Map<String, dynamic>.from(s);
          }
          for (final r in rows) {
            try {
              final decoded = jsonDecode(r['data'] as String);
              if (decoded is Map) {
                final id = (decoded['id'] as num?)?.toInt();
                if (id != null) schemesMap[id] = Map<String, dynamic>.from(decoded);
              }
            } catch (_) {}
          }
          final overlayList = schemesMap.values.toList();
          catalog = SynchronizedCatalog(
            version: 'scheme_cache_v1',
            checksum: 'scheme_cache',
            totalSchemes: overlayList.length,
            totalRules: 0,
            schemes: overlayList,
            attributes: (await catalogService.getActiveCatalogOrDefault()).attributes,
            lookups: const {},
            syncedAt: DateTime.now().toIso8601String(),
            isSynchronizedFromServer: false,
          );
        } else {
          catalog = await catalogService.getActiveCatalogOrDefault();
        }
      }

      final engine = OfflineEligibilityEngine(
        customSchemes: catalog.schemes,
        customAttributes: catalog.attributes,
        customLookups: catalog.lookups,
      );

      final response = engine.evaluateBeneficiary(
        b,
        availableSchemes: catalog.schemes,
      );

      return response;
    } catch (e) {
      debugPrint('Offline eligibility evaluation error: $e');
      return null;
    }
  }

  EligibleSchemesResponse _parseResponse(dynamic responseData) {
    if (responseData is! Map) {
      throw const FormatException('Invalid eligible schemes API response.');
    }

    final json = Map<String, dynamic>.from(responseData);

    if (json['success'] == false && json['data'] == null) {
      throw Exception(
        json['message']?.toString() ?? 'Unable to fetch eligible schemes.',
      );
    }

    return EligibleSchemesResponse.fromJson(json);
  }
}
