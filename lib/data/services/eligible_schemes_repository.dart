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
  final bool _allowRemoteCatalogFallback;

  EligibleSchemesRepository({
    Dio? dio,
    AppDatabase? appDatabase,
    FollowupRepository? followupRepository,
    bool allowRemoteCatalogFallback = true,
  })  : _dio = dio ?? ApiService().dio,
        _appDatabase = appDatabase ?? AppDatabase.instance,
        _followupRepository = followupRepository ?? FollowupRepository(),
        _allowRemoteCatalogFallback = allowRemoteCatalogFallback;

  bool _lastResultFromCache = false;
  AppliedSchemesSyncResult? _lastAppliedSyncResult;

  bool get lastResultFromCache => _lastResultFromCache;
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
          columns: ['server_id', 'record_state'],
          where: 'local_id = ?',
          whereArgs: [beneficiaryId.abs()],
          limit: 1,
        );
        if (rows.isNotEmpty &&
            rows.first['record_state'] == 'synced' &&
            rows.first['server_id'] != null) {
          effectiveId = (rows.first['server_id'] as num).toInt();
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

    // If online succeeded, parse, sync authoritative Already Applied state, and cache safely
    if (responseData != null) {
      final parsed = _parseResponse(responseData);
      _lastResultFromCache = false;
      await _saveEligibilityCache(beneficiaryId, responseData);
      if (effectiveId != beneficiaryId) {
        await _saveEligibilityCache(effectiveId, responseData);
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

    // If offline (or online failed), evaluate using local matching engine
    // ALWAYS evaluate the specific beneficiary profile dynamically!
    final offlineEvaluation = await _evaluateOfflineEligibility(
      beneficiaryId,
      beneficiaryProfile: bProfile,
    );
    if (offlineEvaluation != null) {
      _lastResultFromCache = true;
      return offlineEvaluation;
    }

    // Fallback: check offline cache if evaluation could not run
    final cached = await _readEligibilityCache(beneficiaryId);
    if (cached != null && !_isStaleOrIncompleteCache(cached)) {
      _lastResultFromCache = true;
      return _parseResponse(cached);
    }
    if (effectiveId > 0) {
      final serverCached = await _readEligibilityCache(effectiveId);
      if (serverCached != null && !_isStaleOrIncompleteCache(serverCached)) {
        _lastResultFromCache = true;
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
      await _saveEligibilityCache(beneficiaryId, responseData);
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
      return offlineEvaluation;
    }

    final cached = await _readEligibilityCache(beneficiaryId);
    if (cached != null && !_isStaleOrIncompleteCache(cached)) {
      _lastResultFromCache = true;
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

    if (beneficiaryId <= 0) {
      await StorageService.saveAppliedSchemeCodes(
        beneficiaryId,
        safeSelected,
        beneficiaryCode,
      );
      return AppliedSchemesSyncResult(
        syncedFromServer: false,
        appliedSchemeCodes: safeSelected,
        genuineCompletedSchemeCodes: genuineCompletedCodes,
        hasServerCleared: false,
        beneficiaryCode: beneficiaryCode,
      );
    }

    final Map<String, int> codeToSchemeId = {};
    for (final s in eligibleSchemes) {
      if (s.schemeCode.isNotEmpty && s.schemeId != null && s.schemeId! > 0) {
        codeToSchemeId[s.schemeCode] = s.schemeId!;
      }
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
    } else {
      await StorageService.saveAppliedSchemeCodes(
        beneficiaryId,
        safeSelected,
        beneficiaryCode,
      );
    }

    return AppliedSchemesSyncResult(
      syncedFromServer: allSynced,
      appliedSchemeCodes: safeSelected,
      genuineCompletedSchemeCodes: genuineCompletedCodes,
      hasServerCleared: toRemove.isNotEmpty,
      beneficiaryCode: beneficiaryCode,
    );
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

  Future<Map<String, dynamic>?> _getBeneficiaryData(int beneficiaryId) async {
    final Database db;
    try {
      db = await _db;
    } catch (_) {
      return null;
    }
    final absId = beneficiaryId.abs();

    // 1. For a positive server ID, prioritize server-fetched cache data (geography_cache & beneficiary_cache)
    if (beneficiaryId > 0) {
      // 1a. Try geography_cache for beneficiary_details_$beneficiaryId (from GET /beneficiaries/$id)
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
            final bMap = Map<String, dynamic>.from(data);
            _normalizeBeneficiaryData(bMap);
            return bMap;
          }
        }
      } catch (_) {}

      // 1b. Try beneficiary_cache in SQLite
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
            final bMap = Map<String, dynamic>.from(data);
            _normalizeBeneficiaryData(bMap);
            return bMap;
          }
        }
      } catch (_) {}
    }

    // 2. Try beneficiary_records in SQLite (supports local offline & synced draft fallback)
    try {
      final rows = await db.query(
        'beneficiary_records',
        where: beneficiaryId < 0 ? 'local_id = ?' : 'server_id = ?',
        whereArgs: [beneficiaryId < 0 ? absId : beneficiaryId],
        limit: 1,
      );
      if (rows.isNotEmpty) {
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
        // Fill from direct row columns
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
        _normalizeBeneficiaryData(bMap);
        return bMap;
      }
    } catch (_) {}

    // 3. If offline negative ID not found in records, check cache
    if (beneficiaryId < 0) {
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
            final bMap = Map<String, dynamic>.from(data);
            _normalizeBeneficiaryData(bMap);
            return bMap;
          }
        }
      } catch (_) {}
    }

    return null;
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

  /// Evaluates eligibility offline by matching the beneficiary's actual demographic,
  /// vulnerability, and documentation profile against the scheme rules using
  /// the OfflineEligibilityEngine (1:1 replica of backend EligibilityEngine.php).
  Future<EligibleSchemesResponse?> _evaluateOfflineEligibility(
    int beneficiaryId, {
    Map<String, dynamic>? beneficiaryProfile,
  }) async {
    try {
      List<Map<String, Object?>> rows = [];
      try {
        final db = await _db;
        rows = await db.query('scheme_cache', columns: ['data']);

        // 1. If scheme_cache is empty, import from geography_cache
        if (rows.isEmpty) {
          try {
            final geoRows = await db.query(
              'geography_cache',
              where: "cache_key LIKE 'schemes_list_%'",
            );
            for (final gr in geoRows) {
              final decoded = jsonDecode(gr['data'] as String);
              if (decoded is Map && decoded['items'] is List) {
                final items = decoded['items'] as List;
                for (final item in items) {
                  if (item is Map) {
                    await db.insert('scheme_cache', {
                      'scheme_id': item['id'],
                      'scheme_code': item['code'] ?? '',
                      'scheme_name': item['name'] ?? '',
                      'data': jsonEncode(item),
                      'cached_at': DateTime.now().toIso8601String(),
                    }, conflictAlgorithm: ConflictAlgorithm.replace);
                  }
                }
              }
            }
            rows = await db.query('scheme_cache', columns: ['data']);
          } catch (_) {}
        }

        // 2. If still empty, attempt online fetch if connected
        if (rows.isEmpty && _allowRemoteCatalogFallback) {
          try {
            await SchemeRepository().syncAllSchemesOnline();
            rows = await db.query('scheme_cache', columns: ['data']);
          } catch (_) {}
        }
      } catch (dbErr) {
        debugPrint('Local SQLite unavailable during offline evaluation: $dbErr');
      }

      final Map<int, Map<String, dynamic>> schemesMap = {};
      // 1. Seed with all bundled schemes (all 164 schemes with their states)
      for (final s in kBundledSchemes) {
        final id = (s['id'] as num?)?.toInt();
        if (id != null) {
          schemesMap[id] = Map<String, dynamic>.from(s);
        }
      }

      // 2. Overlay any updated schemes from local SQLite scheme_cache
      for (final r in rows) {
        try {
          final decoded = jsonDecode(r['data'] as String);
          if (decoded is Map) {
            final id = (decoded['id'] as num?)?.toInt();
            if (id != null) {
              schemesMap[id] = Map<String, dynamic>.from(decoded);
            }
          }
        } catch (_) {}
      }

      // Retrieve beneficiary demographic profile
      final b = Map<String, dynamic>.from(
        beneficiaryProfile ?? await _getBeneficiaryData(beneficiaryId) ?? {},
      );
      if (b.isEmpty) {
        b['id'] = beneficiaryId;
      }

      // Load children/members from SQLite if not already present
      if (!b.containsKey('_children') || (b['_children'] is List && (b['_children'] as List).isEmpty)) {
        try {
          final targetBenId = beneficiaryId > 0 ? beneficiaryId : ((b['server_id'] as num?)?.toInt() ?? beneficiaryId.abs());
          final members = await BeneficiaryLocalDao().getMembersByBeneficiary(targetBenId);
          if (members.isNotEmpty) {
            b['members'] = members;
            final List<Map<String, dynamic>> childList = [];
            for (final m in members) {
              final rel = (m['relation'] ?? '').toString().toLowerCase();
              final age = (m['age'] as num?)?.toInt();
              if (['son', 'daughter', 'child'].contains(rel) || (age != null && age < 18)) {
                childList.add(m);
              }
            }
            b['_children'] = childList;
          }
        } catch (_) {}
      }

      // Load active synchronized catalog (with atomic versioning and fallback)
      final catalog = await SchemeCatalogSyncService().getActiveCatalogOrDefault();

      final engine = OfflineEligibilityEngine(
        customSchemes: catalog.schemes,
        customAttributes: catalog.attributes,
      );

      final response = engine.evaluateBeneficiary(
        b,
        availableSchemes: catalog.schemes,
      );

      // Save into eligibility cache for offline access
      await _saveEligibilityCache(beneficiaryId, {
        'success': true,
        'message': response.message,
        'data': {
          'beneficiary': response.beneficiary,
          'summary': response.summary,
          'eligible_schemes':
              response.eligibleSchemes.map((m) => m.toJson()).toList(),
          'potentially_eligible_schemes':
              response.potentiallyEligibleSchemes.map((m) => m.toJson()).toList(),
        },
      });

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
