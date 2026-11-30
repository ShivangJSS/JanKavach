import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import '../local/beneficiary_local_dao.dart';
import '../models/beneficiary_member_model.dart';
import 'api_service.dart';

class BeneficiaryMemberService {
  final ApiService _apiService;
  final BeneficiaryLocalDao _localDao;

  BeneficiaryMemberService({
    ApiService? apiService,
    BeneficiaryLocalDao? localDao,
  })  : _apiService = apiService ?? ApiService(),
        _localDao = localDao ?? BeneficiaryLocalDao();

  /// Fetch members for a beneficiary.
  /// Attempts network request; on failure or offline, falls back to local SQLite cache.
  Future<List<BeneficiaryMemberModel>> getMembers(int beneficiaryId) async {
    try {
      final response = await _apiService.dio.get('/beneficiaries/$beneficiaryId/members');
      final body = response.data;

      if (body != null && body['success'] == true && body['data'] is Map) {
        final data = body['data'] as Map;
        final list = data['members'] as List? ?? [];
        final List<BeneficiaryMemberModel> serverMembers = [];

        for (final item in list) {
          if (item is Map) {
            final m = BeneficiaryMemberModel.fromJson(Map<String, dynamic>.from(item));
            serverMembers.add(m);

            // Upsert into local SQLite
            await _localDao.saveMember(
              serverId: m.id,
              beneficiaryId: beneficiaryId,
              name: m.name,
              relation: m.relation,
              gender: m.gender,
              dob: m.dob,
              age: m.age,
              educationLevel: m.educationLevel,
              occupation: m.occupation,
              isDisabled: m.isDisabled,
              isStudent: m.isStudent,
              remarks: m.remarks,
              syncState: 'synced',
            );
          }
        }

        return serverMembers;
      }
    } on DioException catch (e) {
      debugPrint('Online members fetch failed (${e.type}); reading local SQLite: $e');
    } catch (e) {
      debugPrint('Failed to get members online: $e');
    }

    // Offline / fallback to SQLite
    final localRows = await _localDao.getMembersByBeneficiary(beneficiaryId);
    return localRows.map((row) {
      return BeneficiaryMemberModel(
        id: (row['server_id'] as num?)?.toInt(),
        localId: (row['local_id'] as num?)?.toInt(),
        beneficiaryId: (row['beneficiary_id'] as num?)?.toInt() ?? beneficiaryId,
        name: row['name']?.toString() ?? '',
        relation: row['relation']?.toString(),
        gender: row['gender']?.toString(),
        dob: row['dob']?.toString(),
        age: (row['age'] as num?)?.toInt(),
        educationLevel: row['education_level']?.toString(),
        occupation: row['occupation']?.toString(),
        isDisabled: row['is_disabled'] == 1,
        isStudent: row['is_student'] == 1,
        remarks: row['remarks']?.toString(),
        createdAt: row['created_at']?.toString(),
        syncState: row['sync_state']?.toString() ?? 'synced',
      );
    }).toList();
  }

  /// Add member profile.
  /// If online: posts to backend immediately and saves synced record locally.
  /// If offline: saves locally with 'pending_insert' for subsequent background sync.
  Future<BeneficiaryMemberModel> addMember(int beneficiaryId, BeneficiaryMemberModel member) async {
    try {
      final response = await _apiService.dio.post(
        '/beneficiaries/$beneficiaryId/members',
        data: member.toJson(forApi: true),
      );

      final body = response.data;
      if (body != null && body['success'] == true && body['data'] is Map) {
        final serverData = body['data'] as Map;
        final serverId = (serverData['id'] as num?)?.toInt();

        final localId = await _localDao.saveMember(
          localId: member.localId,
          serverId: serverId,
          beneficiaryId: beneficiaryId,
          name: member.name,
          relation: member.relation,
          gender: member.gender,
          dob: member.dob,
          age: member.age,
          educationLevel: member.educationLevel,
          occupation: member.occupation,
          isDisabled: member.isDisabled,
          isStudent: member.isStudent,
          remarks: member.remarks,
          syncState: 'synced',
        );

        return member.copyWith(
          id: serverId,
          localId: localId,
          syncState: 'synced',
        );
      }
    } catch (e) {
      debugPrint('Online member creation failed: $e. Saving locally as pending_insert.');
    }

    // Save offline
    final localId = await _localDao.saveMember(
      localId: member.localId,
      serverId: member.id,
      beneficiaryId: beneficiaryId,
      name: member.name,
      relation: member.relation,
      gender: member.gender,
      dob: member.dob,
      age: member.age,
      educationLevel: member.educationLevel,
      occupation: member.occupation,
      isDisabled: member.isDisabled,
      isStudent: member.isStudent,
      remarks: member.remarks,
      syncState: 'pending_insert',
    );

    return member.copyWith(
      localId: localId,
      syncState: 'pending_insert',
    );
  }

  /// Update member profile.
  Future<BeneficiaryMemberModel> updateMember(int beneficiaryId, BeneficiaryMemberModel member) async {
    if (member.id != null) {
      try {
        final response = await _apiService.dio.put(
          '/beneficiaries/$beneficiaryId/members/${member.id}',
          data: member.toJson(forApi: true),
        );

        final body = response.data;
        if (body != null && body['success'] == true) {
          if (member.localId != null) {
            await _localDao.saveMember(
              localId: member.localId,
              serverId: member.id,
              beneficiaryId: beneficiaryId,
              name: member.name,
              relation: member.relation,
              gender: member.gender,
              dob: member.dob,
              age: member.age,
              educationLevel: member.educationLevel,
              occupation: member.occupation,
              isDisabled: member.isDisabled,
              isStudent: member.isStudent,
              remarks: member.remarks,
              syncState: 'synced',
            );
          }
          return member.copyWith(syncState: 'synced');
        }
      } catch (e) {
        debugPrint('Online member update failed: $e. Marking as pending_update locally.');
      }
    }

    // Offline update
    if (member.localId != null) {
      final syncState = member.id == null ? 'pending_insert' : 'pending_update';
      await _localDao.saveMember(
        localId: member.localId,
        serverId: member.id,
        beneficiaryId: beneficiaryId,
        name: member.name,
        relation: member.relation,
        gender: member.gender,
        dob: member.dob,
        age: member.age,
        educationLevel: member.educationLevel,
        occupation: member.occupation,
        isDisabled: member.isDisabled,
        isStudent: member.isStudent,
        remarks: member.remarks,
        syncState: syncState,
      );
      return member.copyWith(syncState: syncState);
    }

    return member;
  }

  /// Delete member profile.
  Future<void> deleteMember(int beneficiaryId, int? serverId, int localId) async {
    if (serverId != null) {
      try {
        final response = await _apiService.dio.delete(
          '/beneficiaries/$beneficiaryId/members/$serverId',
        );
        if (response.data?['success'] == true) {
          await _localDao.deleteMemberRecord(localId, hard: true);
          return;
        }
      } catch (e) {
        debugPrint('Online member delete failed: $e. Marking as pending_delete.');
      }
      await _localDao.deleteMemberRecord(localId, hard: false);
    } else {
      // Local-only draft
      await _localDao.deleteMemberRecord(localId, hard: true);
    }
  }

  /// Sync all pending member mutations with server
  Future<void> syncPendingMembers() async {
    final pending = await _localDao.getPendingSyncMembers();
    for (final row in pending) {
      final localId = row['local_id'] as int;
      final serverId = (row['server_id'] as num?)?.toInt();
      final beneficiaryId = (row['beneficiary_id'] as num?)?.toInt() ?? 0;
      final syncState = row['sync_state']?.toString();

      try {
        if (syncState == 'pending_insert') {
          final member = BeneficiaryMemberModel(
            localId: localId,
            beneficiaryId: beneficiaryId,
            name: row['name']?.toString() ?? '',
            relation: row['relation']?.toString(),
            gender: row['gender']?.toString(),
            dob: row['dob']?.toString(),
            age: (row['age'] as num?)?.toInt(),
            educationLevel: row['education_level']?.toString(),
            occupation: row['occupation']?.toString(),
            isDisabled: row['is_disabled'] == 1,
            isStudent: row['is_student'] == 1,
            remarks: row['remarks']?.toString(),
          );

          final response = await _apiService.dio.post(
            '/beneficiaries/$beneficiaryId/members',
            data: member.toJson(forApi: true),
          );

          if (response.data?['success'] == true) {
            final newServerId = (response.data['data']?['id'] as num?)?.toInt();
            await _localDao.updateMemberSyncStatus(
              localId,
              syncState: 'synced',
              serverId: newServerId,
            );
          }
        } else if (syncState == 'pending_update' && serverId != null) {
          final member = BeneficiaryMemberModel(
            id: serverId,
            localId: localId,
            beneficiaryId: beneficiaryId,
            name: row['name']?.toString() ?? '',
            relation: row['relation']?.toString(),
            gender: row['gender']?.toString(),
            dob: row['dob']?.toString(),
            age: (row['age'] as num?)?.toInt(),
            educationLevel: row['education_level']?.toString(),
            occupation: row['occupation']?.toString(),
            isDisabled: row['is_disabled'] == 1,
            isStudent: row['is_student'] == 1,
            remarks: row['remarks']?.toString(),
          );

          final response = await _apiService.dio.put(
            '/beneficiaries/$beneficiaryId/members/$serverId',
            data: member.toJson(forApi: true),
          );

          if (response.data?['success'] == true) {
            await _localDao.updateMemberSyncStatus(
              localId,
              syncState: 'synced',
            );
          }
        } else if (syncState == 'pending_delete' && serverId != null) {
          final response = await _apiService.dio.delete(
            '/beneficiaries/$beneficiaryId/members/$serverId',
          );

          if (response.data?['success'] == true || response.statusCode == 404) {
            await _localDao.deleteMemberRecord(localId, hard: true);
          }
        }
      } catch (e) {
        debugPrint('Error syncing member #$localId: $e');
      }
    }
  }
}
