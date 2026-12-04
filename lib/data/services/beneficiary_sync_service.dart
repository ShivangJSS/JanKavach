import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../local/beneficiary_local_dao.dart';
import '../models/ beneficiary_model.dart';
import '../repository/auth_repository.dart';
import '../repository/beneficiary_repository.dart';
import 'api_service.dart';
import 'beneficiary_member_service.dart';
import 'eligible_schemes_repository.dart';
import 'storage_service.dart';

class BeneficiarySyncService {
  BeneficiarySyncService._();

  static final BeneficiarySyncService instance = BeneficiarySyncService._();

  final BeneficiaryLocalDao _localDao = BeneficiaryLocalDao();
  EligibleSchemesRepository? _testEligibleSchemesRepo;

  @visibleForTesting
  void setEligibleSchemesRepositoryForTest(EligibleSchemesRepository? repo) {
    _testEligibleSchemesRepo = repo;
  }

  bool _isSyncing = false;
  final Map<int, Future<bool>> _inFlightSyncs = {};

  bool isSyncingLocalId(int localId) => _inFlightSyncs.containsKey(localId);

  Future<int> syncPendingRegistrations({EligibleSchemesRepository? eligibleSchemesRepository}) async {
    if (_isSyncing) return 0;

    _isSyncing = true;
    int syncedCount = 0;

    try {
      final pending = await _localDao.getPendingRegistrations();

      for (final record in pending) {
        final localId = record['local_id'] as int;
        final success = await syncSingleBeneficiary(localId);
        if (success) {
          syncedCount++;
        }
      }

      try {
        await BeneficiaryMemberService().syncPendingMembers();
      } catch (e) {
        debugPrint('Error syncing pending members during registration sync: $e');
      }

      return syncedCount;
    } finally {
      _isSyncing = false;
    }
  }

  Future<bool> syncSingleBeneficiary(int localId) async {
    // If already in flight, await the existing future to prevent duplicate HTTP POST requests!
    if (_inFlightSyncs.containsKey(localId)) {
      return _inFlightSyncs[localId]!;
    }

    final future = _doSyncSingle(localId);
    _inFlightSyncs[localId] = future;
    try {
      return await future;
    } finally {
      _inFlightSyncs.remove(localId);
    }
  }

  Future<bool> _doSyncSingle(int localId) async {
    final record = await _localDao.getRecord(localId);
    if (record == null) return false;
    if (record['record_state'] == 'synced') return true;
    return _syncRecord(record);
  }

  Future<bool> _syncRecord(Map<String, dynamic> record) async {
    final localId = record['local_id'] as int;

    try {
      final formData = Map<String, dynamic>.from(
        record['form_data'] as Map,
      );

      final rawPayload = Map<String, dynamic>.from(
        (formData['payload'] is Map)
            ? formData['payload'] as Map
            : formData,
      );

      // Recursively clean empty strings to null for backend validation compatibility
      Map<String, dynamic> sanitizeMap(Map<dynamic, dynamic> input) {
        final result = <String, dynamic>{};
        input.forEach((k, v) {
          final keyStr = k.toString();
          if (v is String && v.trim().isEmpty) {
            result[keyStr] = null;
          } else if (v is Map) {
            result[keyStr] = sanitizeMap(v);
          } else {
            result[keyStr] = v;
          }
        });
        return result;
      }
      final payload = sanitizeMap(rawPayload);

      // Ensure all doc_* answers are strictly 'Yes' or 'No' (healing any offline drafts saved with 'Applied')
      if (payload['answers'] is Map) {
        final answers = Map<String, dynamic>.from(payload['answers'] as Map);
        answers.forEach((k, v) {
          if (k.startsWith('doc_') && v is String) {
            final valLower = v.toLowerCase().trim();
            answers[k] = (valLower == 'yes' || valLower == 'available') ? 'Yes' : 'No';
          }
        });

        // Ensure canonical child keys are present and map legacy alias keys if needed
        if (!answers.containsKey('children_under_18') && answers.containsKey('children_below_18')) {
          answers['children_under_18'] = answers['children_below_18'];
        }
        if (!answers.containsKey('children_in_school') && answers.containsKey('children_enrolled_in_school')) {
          answers['children_in_school'] = answers['children_enrolled_in_school'];
        }
        payload['children_under_18'] ??= answers['children_under_18'];
        payload['children_in_school'] ??= answers['children_in_school'];

        // Guard against inconsistent state: if child counts > 0, has_children must not be 'No'
        final gCount = int.tryParse('${answers['girl_child_count']}') ?? 0;
        final bCount = int.tryParse('${answers['boy_child_count']}') ?? 0;
        if (gCount > 0 || bCount > 0) {
          answers['has_children'] = 'Yes';
          payload['has_children'] = 'Yes';
        }

        payload['answers'] = answers;
      }

      if (payload['relation_type'] == 'Spouse') {
        payload['relation_type'] = 'Husband';
      }

      // Auto-heal missing or mismatched assigned jurisdiction before server submission
      final assignedLoc = await StorageService.getUserAssignedLocation();
      if (assignedLoc != null) {
        if (assignedLoc.hasAssignedState &&
            (payload['state_id'] == null || payload['state_id'] != assignedLoc.stateId)) {
          payload['state_id'] = assignedLoc.stateId;
        }
        if (assignedLoc.hasAssignedDistrict &&
            (payload['district_id'] == null || payload['district_id'] != assignedLoc.districtId)) {
          payload['district_id'] = assignedLoc.districtId;
        }
        if (assignedLoc.hasAssignedBlock &&
            (payload['block_id'] == null || payload['block_id'] != assignedLoc.blockId)) {
          payload['block_id'] = assignedLoc.blockId;
        }
      }

      // Ensure we have a valid online access token prior to syncing
      final currentToken = await StorageService.getAccessToken();
      if (currentToken == null ||
          currentToken.isEmpty ||
          currentToken == 'offline_session_token') {
        await AuthRepository().loginSilentWithSavedCredentials();
      }

      Response response;
      try {
        response = await ApiService().dio.post(
          '/beneficiaries',
          data: payload,
        );
      } on DioException catch (dioErr) {
        final errData = dioErr.response?.data;
        if (dioErr.response?.statusCode == 401) {
          // Access token expired - re-authenticate silently and retry
          final reauth =
              await AuthRepository().loginSilentWithSavedCredentials();
          if (reauth) {
            response = await ApiService().dio.post(
              '/beneficiaries',
              data: payload,
            );
          } else {
            rethrow;
          }
        } else if (dioErr.response?.statusCode == 409) {
          // The beneficiary was already registered/created on the server!
          int? existingServerId;
          String? existingCode;

          if (errData is Map) {
            final dupData = errData['data'] ?? errData['duplicate_beneficiary'] ?? errData['duplicate'];
            if (dupData is Map) {
              final dupBeneficiary = dupData['beneficiary'] is Map ? dupData['beneficiary'] as Map : dupData;
              existingServerId = dupBeneficiary['id'] is int
                  ? dupBeneficiary['id'] as int
                  : int.tryParse('${dupBeneficiary['id']}');
              existingCode = dupBeneficiary['beneficiary_code']?.toString();
            }
          }

          // Locate by name and mobile in the active beneficiaries catalogue if not directly in error
          if (existingServerId == null || existingServerId <= 0) {
            try {
              final searchRes = await ApiService().dio.get(
                '/beneficiaries',
                queryParameters: {'search': payload['name'], 'per_page': 10},
              );
              final searchBody = Map<String, dynamic>.from(searchRes.data as Map);
              final searchData = Map<String, dynamic>.from(searchBody['data'] as Map? ?? {});
              final items = (searchData['items'] as List? ?? []);
              for (final it in items) {
                if (it is Map) {
                  final itName = it['name']?.toString().trim().toLowerCase();
                  final payName = payload['name']?.toString().trim().toLowerCase();
                  if (itName == payName) {
                    existingServerId = it['id'] is int ? it['id'] as int : int.tryParse('${it['id']}');
                    existingCode = it['beneficiary_code']?.toString();
                    break;
                  }
                }
              }
            } catch (_) {}
          }

          if (existingServerId != null && existingServerId > 0) {
            await _localDao.markSynced(
              localId: localId,
              serverId: existingServerId,
              beneficiaryCode: existingCode,
            );
            return true;
          }

          throw Exception(
            errData is Map && errData['message'] != null
                ? errData['message'].toString()
                : 'A beneficiary with similar details already exists on the server.',
          );
        } else {
          rethrow;
        }
      }

      final responseData = Map<String, dynamic>.from(
        response.data as Map,
      );

      if (responseData['success'] != true) {
        String errorMsg = responseData['message']?.toString() ??
            'The server rejected the registration.';
        if (responseData['errors'] is Map) {
          final errMap = responseData['errors'] as Map;
          final details = errMap.values
              .map((v) => v is List ? v.join(', ') : v.toString())
              .join('; ');
          if (details.isNotEmpty) {
            errorMsg = '$errorMsg ($details)';
          }
        }
        throw Exception(errorMsg);
      }

      final data = responseData['data'] is Map
          ? Map<String, dynamic>.from(
              responseData['data'] as Map,
            )
          : <String, dynamic>{};

      final beneficiaryData = data['beneficiary'] is Map
          ? Map<String, dynamic>.from(data['beneficiary'] as Map)
          : data;

      int? serverId = beneficiaryData['id'] is int
          ? beneficiaryData['id'] as int
          : (int.tryParse('${beneficiaryData['id']}') ??
              int.tryParse('${beneficiaryData['beneficiary_id']}') ??
              int.tryParse('${data['beneficiary_id']}') ??
              int.tryParse('${data['id']}') ??
              int.tryParse('${responseData['id']}'));

      final beneficiaryCode = beneficiaryData['beneficiary_code']?.toString() ??
          beneficiaryData['code']?.toString() ??
          data['beneficiary_code']?.toString() ??
          data['code']?.toString() ??
          responseData['code']?.toString();

      if (serverId == null || serverId <= 0) {
        throw Exception(
          'Server response did not contain a valid beneficiary ID.',
        );
      }

      await _localDao.markSynced(
        localId: localId,
        serverId: serverId,
        beneficiaryCode: beneficiaryCode,
      );

      await _syncMigratedAlreadyApplied(
        localId: localId,
        serverId: serverId,
        oldCode: payload['beneficiary_code']?.toString(),
        newCode: beneficiaryCode,
      );

      // Cache the synced beneficiary locally in beneficiary_cache with full address details
      try {
        final fullSyncedDetails = Map<String, dynamic>.from(payload)
          ..['id'] = serverId
          ..['beneficiary_code'] = beneficiaryCode ?? ''
          ..['record_status'] = 'Active'
          ..['assessment_status'] = 'Registered';
        final model = BeneficiaryModel.fromJson({
          ...fullSyncedDetails,
          'journey_stage': 1,
          'application_count': 0,
        });
        await BeneficiaryRepository().cacheSingleBeneficiary(
          model,
          fullDetails: fullSyncedDetails,
        );
      } catch (_) {}

      return true;
    } catch (e) {
      String errorMessage;

      if (e is DioException) {
        final status = e.response?.statusCode;
        final resData = e.response?.data;
        String? serverMsg;
        if (resData is Map) {
          serverMsg = resData['message']?.toString();
          if (resData['errors'] is Map) {
            final errMap = resData['errors'] as Map;
            final details = errMap.values
                .map((v) => v is List ? v.join(', ') : v.toString())
                .join('; ');
            if (details.isNotEmpty) {
              serverMsg = (serverMsg != null && serverMsg.isNotEmpty)
                  ? '$serverMsg ($details)'
                  : details;
            }
          }
        }

        if (status == 401) {
          errorMessage = 'Authentication failed. Please log in again.';
        } else if (serverMsg != null && serverMsg.isNotEmpty) {
          errorMessage = serverMsg;
        } else if (status != null) {
          errorMessage = 'Server returned HTTP $status.';
        } else {
          errorMessage = 'Network unavailable.';
        }
      } else {
        errorMessage = e.toString().replaceFirst('Exception: ', '').trim();
      }

      debugPrint('Beneficiary sync error (localId $localId): $errorMessage');

      await _localDao.markSyncFailed(
        localId: localId,
        error: errorMessage,
      );

      return false;
    }
  }

  Future<void> _syncMigratedAlreadyApplied({
    required int localId,
    required int serverId,
    String? oldCode,
    String? newCode,
  }) async {
    try {
      await _localDao.migrateAlreadyAppliedQueue(
        localBeneficiaryId: -localId,
        serverBeneficiaryId: serverId,
        beneficiaryCode: newCode ?? oldCode,
      );
      await StorageService.migrateAppliedSchemesToServerBeneficiary(
        localBeneficiaryId: -localId,
        serverBeneficiaryId: serverId,
        oldBeneficiaryCode: oldCode,
        newBeneficiaryCode: newCode ?? oldCode,
      );
      await (_testEligibleSchemesRepo ?? EligibleSchemesRepository())
          .syncPendingAlreadyApplied(onlyBeneficiaryId: serverId);
    } catch (e) {
      debugPrint('Failed post-registration already-applied sync for $serverId: $e');
    }
  }
}