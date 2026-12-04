import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import '../local/app_database.dart';
import '../models/dashboard_response.dart';
import '../models/followup_model.dart';
import '../models/master_data_download_result.dart';
import '../models/support_center_model.dart';

class UserAssignedLocation {
  final int? stateId;
  final int? districtId;
  final int? blockId;

  const UserAssignedLocation({
    this.stateId,
    this.districtId,
    this.blockId,
  });

  bool get hasAssignedState => stateId != null && stateId! > 0;
  bool get hasAssignedDistrict => districtId != null && districtId! > 0;
  bool get hasAssignedBlock => blockId != null && blockId! > 0;

  Map<String, int?> toMap() => {
    'state_id': stateId,
    'district_id': districtId,
    'block_id': blockId,
  };
}

class StorageService {
  // Keys
  static const String languageKey = "language_code";
  static const String accessTokenKey = "access_token";
  static const String refreshTokenKey = "refresh_token";

  // =============================
  // User details from login
  // =============================
  static const String userProfileKey = 'user_profile';
  static const String currentUserIdKey = 'current_active_user_id';
  static const String lastIsolatedUserIdKey = 'last_isolated_user_id';

  static Future<String?> getCurrentUserId() async {
    final profile = await getUserProfile();
    if (profile == null) return null;
    return profile['id']?.toString() ??
        profile['user_code']?.toString() ??
        profile['username']?.toString();
  }

  static Future<void> saveUserProfile(
    Map<String, dynamic> user,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    final newId = user['id']?.toString() ??
        user['user_code']?.toString() ??
        user['username']?.toString();

    final previousId = prefs.getString(currentUserIdKey);
    if (previousId != null && newId != null && previousId != newId) {
      // User switch detected! Clear previous user's private cached data
      await clearUserScopedCache();
      await AppDatabase.instance.clearUserScopedData();
    }

    if (newId != null && newId.isNotEmpty) {
      await prefs.setString(currentUserIdKey, newId);
      await prefs.setString(lastIsolatedUserIdKey, newId);
    }

    // Preserve existing location if not present in new payload
    final existingJson = prefs.getString(userProfileKey);
    Map<String, dynamic> merged = {};
    if (existingJson != null && existingJson.isNotEmpty) {
      try {
        merged = Map<String, dynamic>.from(jsonDecode(existingJson) as Map);
      } catch (_) {}
    }
    merged.addAll(user);

    // If new user payload does not include 'location' or has null location,
    // preserve existing valid location from previously cached profile.
    if (user['location'] == null && merged['location'] == null) {
      if (user['state_id'] != null ||
          user['district_id'] != null ||
          user['block_id'] != null) {
        merged['location'] = {
          'state_id': user['state_id'],
          'district_id': user['district_id'],
          'block_id': user['block_id'],
        };
      }
    } else if (user['location'] == null && existingJson != null) {
      try {
        final existingMap = jsonDecode(existingJson) as Map;
        if (existingMap['location'] != null) {
          merged['location'] = existingMap['location'];
        }
      } catch (_) {}
    }

    await prefs.setString(
      userProfileKey,
      jsonEncode(merged),
    );
  }

  static Future<void> clearUserScopedCache() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(dashboardSummaryKey);
    await prefs.remove('${dashboardSummaryKey}_owner');
    await prefs.remove(followupDashboardKey);
    await prefs.remove('${followupDashboardKey}_owner');

    final allKeys = prefs.getKeys();
    for (final key in allKeys) {
      if (key.startsWith('${dashboardSummaryKey}_') ||
          key.startsWith('${followupDashboardKey}_')) {
        await prefs.remove(key);
      }
    }
  }

  static Future<void> ensureUserCacheIsolation() async {
    final profile = await getUserProfile();
    if (profile == null) return;

    final currentId = profile['id']?.toString() ??
        profile['user_code']?.toString() ??
        profile['username']?.toString();

    if (currentId == null || currentId.isEmpty) return;

    final prefs = await SharedPreferences.getInstance();
    final lastIsolatedId = prefs.getString(lastIsolatedUserIdKey);

    // Always ensure foreign drafts from other users or un-owned legacy records are purged!
    await AppDatabase.instance.clearUserScopedData(keepUserId: currentId);

    if (lastIsolatedId != currentId) {
      // First run for this user or user identity switch detected!
      // Clear old user's leaked cache and bind to current user
      await clearUserScopedCache();
      await AppDatabase.instance.clearUserScopedData();
      await prefs.setString(lastIsolatedUserIdKey, currentId);
      await prefs.setString(currentUserIdKey, currentId);
    }
  }

  static Future<Map<String, dynamic>?> getUserProfile() async {
    final prefs = await SharedPreferences.getInstance();
    final json = prefs.getString(userProfileKey);

    if (json == null || json.isEmpty) {
      return null;
    }

    try {
      return Map<String, dynamic>.from(
        jsonDecode(json) as Map,
      );
    } catch (_) {
      return null;
    }
  }

  static Future<UserAssignedLocation?> getUserAssignedLocation() async {
    final profile = await getUserProfile();
    if (profile == null) return null;

    int? parseInt(dynamic val) {
      if (val == null) return null;
      if (val is int) return val;
      if (val is num) return val.toInt();
      return int.tryParse(val.toString());
    }

    int? stateId;
    int? districtId;
    int? blockId;

    if (profile['location'] is Map) {
      final loc = Map<String, dynamic>.from(profile['location'] as Map);
      stateId = parseInt(loc['state_id']);
      districtId = parseInt(loc['district_id']);
      blockId = parseInt(loc['block_id']);
    }

    stateId ??= parseInt(profile['state_id']);
    districtId ??= parseInt(profile['district_id']);
    blockId ??= parseInt(profile['block_id']);

    if (stateId == null && districtId == null && blockId == null) {
      return null;
    }

    return UserAssignedLocation(
      stateId: stateId,
      districtId: districtId,
      blockId: blockId,
    );
  }

  // ==========================
  // Language
  // ==========================
  static Future<void> saveLanguage(
      String language,
      ) async {
    final prefs = await SharedPreferences.getInstance();

    await prefs.setString(
      languageKey,
      language,
    );
  }

  static Future<String> getLanguage() async {
    final prefs = await SharedPreferences.getInstance();

    return prefs.getString(
      languageKey,
    ) ?? "en";
  }

  // ==========================
  // Access Token
  // ==========================
  static Future<void> saveAccessToken(
      String token,
      ) async {
    final prefs = await SharedPreferences.getInstance();

    await prefs.setString(
      accessTokenKey,
      token,
    );
  }

  static Future<String?> getAccessToken() async {
    final prefs = await SharedPreferences.getInstance();

    return prefs.getString(
      accessTokenKey,
    );
  }

  // ==========================
  // Refresh Token
  // ==========================
  static Future<void> saveRefreshToken(
      String token,
      ) async {
    final prefs = await SharedPreferences.getInstance();

    await prefs.setString(
      refreshTokenKey,
      token,
    );
  }

  static Future<String?> getRefreshToken() async {
    final prefs = await SharedPreferences.getInstance();

    return prefs.getString(
      refreshTokenKey,
    );
  }

  // ==========================
  // Login Status
  // ==========================
  static Future<bool> isLoggedIn() async {
    final token = await getAccessToken();

    return token != null && token.isNotEmpty;
  }

  static Future<void> saveTokens({
    required String accessToken,
    required String refreshToken,
  }) async {
    await saveAccessToken(accessToken);
    await saveRefreshToken(refreshToken);
  }

  // ==========================
  // Offline Login Credentials
  // ==========================
  static const String offlineUsernameKey = "offline_username";
  static const String offlinePasswordKey = "offline_password";

  static Future<void> saveOfflineCredentials({
    required String username,
    required String password,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(offlineUsernameKey, username.trim().toLowerCase());
    await prefs.setString(offlinePasswordKey, password);
  }

  static Future<String?> getOfflineUsername() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(offlineUsernameKey);
  }

  static Future<String?> getOfflinePassword() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(offlinePasswordKey);
  }

  static Future<bool> isOfflineLoginAvailable() async {
    final prefs = await SharedPreferences.getInstance();
    final user = prefs.getString(offlineUsernameKey);
    final pass = prefs.getString(offlinePasswordKey);
    return user != null && user.isNotEmpty && pass != null && pass.isNotEmpty;
  }

  static Future<bool> verifyOfflineCredentials(
      String username,
      String password,
      ) async {
    final prefs = await SharedPreferences.getInstance();
    final savedUser = prefs.getString(offlineUsernameKey);
    final savedPass = prefs.getString(offlinePasswordKey);

    if (savedUser == null || savedPass == null) return false;

    return savedUser.trim().toLowerCase() == username.trim().toLowerCase() &&
        savedPass == password;
  }

  // ==========================
  // Dashboard Summary & Metrics Caching
  // ==========================
  static const String dashboardSummaryKey = 'dashboard_summary_cache';
  static const String followupDashboardKey = 'followup_dashboard_cache';

  static Future<void> saveDashboardSummary(
    DashboardSummary summary, {
    String? userId,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final uid = userId ?? await getCurrentUserId();
    final encoded = jsonEncode(summary.toJson());

    await prefs.setString(dashboardSummaryKey, encoded);
    if (uid != null && uid.isNotEmpty) {
      await prefs.setString('${dashboardSummaryKey}_$uid', encoded);
      await prefs.setString('${dashboardSummaryKey}_owner', uid);
    }
  }

  static Future<DashboardSummary?> getDashboardSummary({String? userId}) async {
    final prefs = await SharedPreferences.getInstance();
    final uid = userId ?? await getCurrentUserId();

    if (uid != null && uid.isNotEmpty) {
      final userSpecific = prefs.getString('${dashboardSummaryKey}_$uid');
      if (userSpecific != null && userSpecific.isNotEmpty) {
        try {
          final map = Map<String, dynamic>.from(jsonDecode(userSpecific) as Map);
          return DashboardSummary.fromJson(map);
        } catch (_) {}
      }

      final owner = prefs.getString('${dashboardSummaryKey}_owner');
      if (owner != null && owner != uid) {
        return null;
      }
    }

    final jsonStr = prefs.getString(dashboardSummaryKey);
    if (jsonStr == null || jsonStr.isEmpty) {
      return null;
    }
    try {
      final map = Map<String, dynamic>.from(jsonDecode(jsonStr) as Map);
      return DashboardSummary.fromJson(map);
    } catch (_) {
      return null;
    }
  }

  static Future<void> saveFollowupDashboard(
    FollowupDashboardData data, {
    String? userId,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final uid = userId ?? await getCurrentUserId();
    final encoded = jsonEncode(data.toJson());

    await prefs.setString(followupDashboardKey, encoded);
    if (uid != null && uid.isNotEmpty) {
      await prefs.setString('${followupDashboardKey}_$uid', encoded);
      await prefs.setString('${followupDashboardKey}_owner', uid);
    }
  }

  static Future<FollowupDashboardData?> getFollowupDashboard({String? userId}) async {
    final prefs = await SharedPreferences.getInstance();
    final uid = userId ?? await getCurrentUserId();

    if (uid != null && uid.isNotEmpty) {
      final userSpecific = prefs.getString('${followupDashboardKey}_$uid');
      if (userSpecific != null && userSpecific.isNotEmpty) {
        try {
          final map = Map<String, dynamic>.from(jsonDecode(userSpecific) as Map);
          return FollowupDashboardData.fromJson(map);
        } catch (_) {}
      }

      final owner = prefs.getString('${followupDashboardKey}_owner');
      if (owner != null && owner != uid) {
        return null;
      }
    }

    final jsonStr = prefs.getString(followupDashboardKey);
    if (jsonStr == null || jsonStr.isEmpty) {
      return null;
    }
    try {
      final map = Map<String, dynamic>.from(jsonDecode(jsonStr) as Map);
      return FollowupDashboardData.fromJson(map);
    } catch (_) {
      return null;
    }
  }

  // ==========================
  // Coordinator-Specific Follow-up Amounts
  // ==========================
  static const String coordinatorFollowupAmountsKey = 'coordinator_followup_amounts';

  static Future<void> saveCoordinatorFollowupAmount({
    required String coordinatorId,
    required int beneficiaryId,
    required int schemeId,
    required num amount,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final key = '${coordinatorFollowupAmountsKey}_$coordinatorId';
    final existingJson = prefs.getString(key);
    Map<String, dynamic> records = {};
    if (existingJson != null && existingJson.isNotEmpty) {
      try {
        records = Map<String, dynamic>.from(jsonDecode(existingJson) as Map);
      } catch (_) {}
    }
    // Key by beneficiaryId_schemeId to ensure idempotent updates rather than duplicated additions
    records['${beneficiaryId}_$schemeId'] = amount;
    await prefs.setString(key, jsonEncode(records));
  }

  static Future<num> getCoordinatorTotalAmountDistributed(String coordinatorId) async {
    final prefs = await SharedPreferences.getInstance();
    final key = '${coordinatorFollowupAmountsKey}_$coordinatorId';
    final existingJson = prefs.getString(key);
    if (existingJson == null || existingJson.isEmpty) return 0;
    try {
      final records = Map<String, dynamic>.from(jsonDecode(existingJson) as Map);
      num total = 0;
      for (final val in records.values) {
        if (val is num) {
          total += val;
        } else if (val != null) {
          total += num.tryParse(val.toString()) ?? 0;
        }
      }
      return total;
    } catch (_) {
      return 0;
    }
  }

  static Future<Map<String, num>> getCoordinatorFollowupAmounts(String coordinatorId) async {
    final prefs = await SharedPreferences.getInstance();
    final key = '${coordinatorFollowupAmountsKey}_$coordinatorId';
    final existingJson = prefs.getString(key);
    if (existingJson == null || existingJson.isEmpty) return {};
    try {
      final records = Map<String, dynamic>.from(jsonDecode(existingJson) as Map);
      final Map<String, num> result = {};
      records.forEach((k, v) {
        if (v is num) {
          result[k] = v;
        } else if (v != null) {
          result[k] = num.tryParse(v.toString()) ?? 0;
        }
      });
      return result;
    } catch (_) {
      return {};
    }
  }

  // ==========================
  // Master Data Download Cache
  // ==========================
  static const String masterDataSummaryKey = 'master_data_download_summary';

  static Future<void> saveMasterDataDownloadSummary(MasterDataDownloadResult result) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(masterDataSummaryKey, jsonEncode(result.toJson()));
  }

  static Future<MasterDataDownloadResult?> getMasterDataDownloadSummary() async {
    final prefs = await SharedPreferences.getInstance();
    final jsonStr = prefs.getString(masterDataSummaryKey);
    if (jsonStr == null || jsonStr.isEmpty) return null;
    try {
      final map = Map<String, dynamic>.from(jsonDecode(jsonStr) as Map);
      return MasterDataDownloadResult.fromJson(map);
    } catch (_) {
      return null;
    }
  }

  // ==========================
  // Already Applied Schemes per Beneficiary
  // ==========================
  static String _appliedSchemesKey(int beneficiaryId, [String? beneficiaryCode]) {
    if (beneficiaryCode != null && beneficiaryCode.trim().isNotEmpty) {
      return 'applied_schemes_code_${beneficiaryCode.trim()}';
    }
    return 'applied_schemes_id_$beneficiaryId';
  }

  static String _appliedSurveyCompletedKey(int beneficiaryId, [String? beneficiaryCode]) {
    if (beneficiaryCode != null && beneficiaryCode.trim().isNotEmpty) {
      return 'applied_survey_completed_code_${beneficiaryCode.trim()}';
    }
    return 'applied_survey_completed_id_$beneficiaryId';
  }

  static const String _globalExcludedFollowupKeysKey = 'global_excluded_followup_keys';
  static const String _unsyncedExcludedFollowupKeysKey = 'unsynced_excluded_followup_keys';
  static const String _syncedExcludedFollowupKeysKey = 'synced_excluded_followup_keys';

  static String _canonicalFollowupKey(dynamic benIdOrCode, String schemeCode) {
    return '$benIdOrCode:$schemeCode';
  }

  static Future<Set<String>> getGlobalExcludedFollowupKeys() async {
    final prefs = await SharedPreferences.getInstance();
    final keys = (prefs.getStringList(_globalExcludedFollowupKeysKey) ?? []).toSet();

    // Auto-discover existing applied schemes from per-beneficiary preferences
    final allKeys = prefs.getKeys();
    bool discovered = false;
    for (final k in allKeys) {
      if (k.startsWith('applied_schemes_code_')) {
        final benCode = k.replaceFirst('applied_schemes_code_', '').trim();
        final list = prefs.getStringList(k) ?? [];
        for (final sc in list) {
          if (keys.add('${benCode}_$sc')) discovered = true;
        }
      } else if (k.startsWith('applied_schemes_id_')) {
        final benId = k.replaceFirst('applied_schemes_id_', '').trim();
        final list = prefs.getStringList(k) ?? [];
        for (final sc in list) {
          if (keys.add('${benId}_$sc')) discovered = true;
        }
      }
    }
    if (discovered) {
      await prefs.setStringList(_globalExcludedFollowupKeysKey, keys.toList());
    }
    return keys;
  }

  static bool isFollowupItemExcluded(
    FollowupRegisterItem item,
    Set<String> excludedKeys,
  ) {
    if (excludedKeys.isEmpty) return false;
    if (excludedKeys.contains('${item.beneficiaryId}_${item.schemeCode}')) {
      return true;
    }
    if (item.beneficiaryCode.isNotEmpty &&
        excludedKeys.contains('${item.beneficiaryCode}_${item.schemeCode}')) {
      return true;
    }
    return false;
  }

  static Future<int> getUnsyncedPendingExclusionCount() async {
    final prefs = await SharedPreferences.getInstance();
    final rawUnsynced = prefs.getStringList(_unsyncedExcludedFollowupKeysKey);
    final synced = (prefs.getStringList(_syncedExcludedFollowupKeysKey) ?? []).toSet();

    if (rawUnsynced != null) {
      final unsynced = rawUnsynced.toSet().difference(synced);
      return unsynced.length;
    }

    // Auto-discover legacy applied schemes once (until replaced by server sync)
    final unsynced = <String>{};
    final allKeys = prefs.getKeys();
    for (final k in allKeys) {
      if (k.startsWith('applied_schemes_code_')) {
        final benCode = k.replaceFirst('applied_schemes_code_', '').trim();
        final list = prefs.getStringList(k) ?? [];
        for (final sc in list) {
          final cKey = _canonicalFollowupKey(benCode, sc);
          if (!synced.contains(cKey)) {
            unsynced.add(cKey);
          }
        }
      } else if (k.startsWith('applied_schemes_id_-')) {
        final benId = k.replaceFirst('applied_schemes_id_', '').trim();
        final list = prefs.getStringList(k) ?? [];
        for (final sc in list) {
          final cKey = _canonicalFollowupKey(benId, sc);
          if (!synced.contains(cKey)) {
            unsynced.add(cKey);
          }
        }
      }
    }

    await prefs.setStringList(_unsyncedExcludedFollowupKeysKey, unsynced.toList());
    return unsynced.length;
  }

  static Future<void> markCanonicalFollowupSynced(
    dynamic beneficiaryIdOrCode,
    String schemeCode,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    final cKey = _canonicalFollowupKey(beneficiaryIdOrCode, schemeCode);
    final synced = (prefs.getStringList(_syncedExcludedFollowupKeysKey) ?? []).toSet();
    synced.add(cKey);
    await prefs.setStringList(_syncedExcludedFollowupKeysKey, synced.toList());

    final unsynced = (prefs.getStringList(_unsyncedExcludedFollowupKeysKey) ?? []).toSet();
    unsynced.remove(cKey);
    unsynced.removeWhere((k) => k == cKey || (k.endsWith(':$schemeCode') && (k.startsWith('$beneficiaryIdOrCode:') || beneficiaryIdOrCode.toString().contains(k.split(':').first))));
    await prefs.setStringList(_unsyncedExcludedFollowupKeysKey, unsynced.toList());
  }

  static const String _appliedBenCodeMapPrefix = 'applied_ben_code_for_';

  static Future<String?> _resolveBeneficiaryCode(
    SharedPreferences prefs,
    int beneficiaryId, [
    String? beneficiaryCode,
  ]) async {
    final trimmed = beneficiaryCode?.trim();
    if (trimmed != null && trimmed.isNotEmpty) {
      await prefs.setString('$_appliedBenCodeMapPrefix$beneficiaryId', trimmed);
      return trimmed;
    }
    final mapped = prefs.getString('$_appliedBenCodeMapPrefix$beneficiaryId')?.trim();
    return (mapped != null && mapped.isNotEmpty) ? mapped : null;
  }

  static Future<Set<String>> getAppliedSchemeCodes(
    int beneficiaryId, [
    String? beneficiaryCode,
  ]) async {
    final prefs = await SharedPreferences.getInstance();
    final effectiveCode = await _resolveBeneficiaryCode(prefs, beneficiaryId, beneficiaryCode);
    List<String>? list;
    if (effectiveCode != null) {
      list = prefs.getStringList(_appliedSchemesKey(beneficiaryId, effectiveCode));
    }
    list ??= prefs.getStringList(_appliedSchemesKey(beneficiaryId));
    return list?.toSet() ?? <String>{};
  }

  /// Replaces locally cached Already Applied scheme codes with the authoritative
  /// state fetched from the backend database (never merges with stale local state).
  static Future<void> replaceAppliedSchemeCodesFromServer(
    int beneficiaryId,
    Set<String> serverSchemeCodes, {
    String? beneficiaryCode,
    bool? surveyCompletedOverride,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final effectiveCode = await _resolveBeneficiaryCode(prefs, beneficiaryId, beneficiaryCode);
    final list = serverSchemeCodes.toList();

    final oldCodes = <String>{
      ...(prefs.getStringList(_appliedSchemesKey(beneficiaryId)) ?? []),
      if (effectiveCode != null)
        ...(prefs.getStringList(_appliedSchemesKey(beneficiaryId, effectiveCode)) ?? []),
    };

    await prefs.setStringList(_appliedSchemesKey(beneficiaryId), list);
    if (effectiveCode != null) {
      await prefs.setStringList(
        _appliedSchemesKey(beneficiaryId, effectiveCode),
        list,
      );
    }

    final existingCompleted = await hasCompletedAppliedSurvey(beneficiaryId, effectiveCode);
    final completed = surveyCompletedOverride ??
        (existingCompleted || serverSchemeCodes.isNotEmpty);
    await prefs.setBool(_appliedSurveyCompletedKey(beneficiaryId), completed);
    if (effectiveCode != null) {
      await prefs.setBool(
        _appliedSurveyCompletedKey(beneficiaryId, effectiveCode),
        completed,
      );
    }

    final globalKeys = (prefs.getStringList(_globalExcludedFollowupKeysKey) ?? []).toSet();
    final unsynced = (prefs.getStringList(_unsyncedExcludedFollowupKeysKey) ?? []).toSet();
    final synced = (prefs.getStringList(_syncedExcludedFollowupKeysKey) ?? []).toSet();

    for (final oldCode in oldCodes) {
      globalKeys.remove('${beneficiaryId}_$oldCode');
      if (effectiveCode != null) {
        globalKeys.remove('${effectiveCode}_$oldCode');
      }
      unsynced.remove(_canonicalFollowupKey(beneficiaryId, oldCode));
      if (effectiveCode != null) {
        unsynced.remove(_canonicalFollowupKey(effectiveCode, oldCode));
      }
      if (!serverSchemeCodes.contains(oldCode)) {
        synced.remove(_canonicalFollowupKey(beneficiaryId, oldCode));
        if (effectiveCode != null) {
          synced.remove(_canonicalFollowupKey(effectiveCode, oldCode));
        }
      }
    }

    // Remove any orphaned exclusion or unsynced entries for this beneficiary
    globalKeys.removeWhere((k) =>
        k.startsWith('${beneficiaryId}_') ||
        (effectiveCode != null && k.startsWith('${effectiveCode}_')));
    unsynced.removeWhere((k) =>
        k.startsWith('$beneficiaryId:') ||
        (effectiveCode != null && k.startsWith('$effectiveCode:')));

    for (final newCode in serverSchemeCodes) {
      globalKeys.add('${beneficiaryId}_$newCode');
      if (effectiveCode != null) {
        globalKeys.add('${effectiveCode}_$newCode');
      }
      final canonical = _canonicalFollowupKey(
        effectiveCode ?? beneficiaryId,
        newCode,
      );
      synced.add(canonical);
    }

    await prefs.setStringList(_globalExcludedFollowupKeysKey, globalKeys.toList());
    await prefs.setStringList(_unsyncedExcludedFollowupKeysKey, unsynced.toList());
    await prefs.setStringList(_syncedExcludedFollowupKeysKey, synced.toList());
  }

  /// Reconciles register rows from GET /followup/register against SharedPreferences
  /// so schemes added or cleared via Web Admin update local cache accurately.
  static Future<void> reconcileFollowupRegisterItemsFromServer(
    List<FollowupRegisterItem> items,
  ) async {
    if (items.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();

    final globalKeys = (prefs.getStringList(_globalExcludedFollowupKeysKey) ?? []).toSet();
    final unsynced = (prefs.getStringList(_unsyncedExcludedFollowupKeysKey) ?? []).toSet();
    final synced = (prefs.getStringList(_syncedExcludedFollowupKeysKey) ?? []).toSet();

    final Map<int, Set<String>> perBeneficiaryCodes = {};
    final Map<int, String?> perBeneficiaryRefCode = {};
    bool changed = false;

    for (final item in items) {
      if (item.beneficiaryId <= 0 || item.schemeCode.isEmpty) continue;
      final bId = item.beneficiaryId;
      final bCode = await _resolveBeneficiaryCode(prefs, bId, item.beneficiaryCode);
      perBeneficiaryRefCode[bId] = bCode;

      final codesSet = perBeneficiaryCodes.putIfAbsent(bId, () {
        final existing = <String>{
          ...(prefs.getStringList(_appliedSchemesKey(bId)) ?? []),
          if (bCode != null) ...(prefs.getStringList(_appliedSchemesKey(bId, bCode)) ?? []),
        };
        return existing;
      });

      final cKeyId = _canonicalFollowupKey(bId, item.schemeCode);
      final cKeyCode = bCode != null ? _canonicalFollowupKey(bCode, item.schemeCode) : null;

      if (item.isAlreadyAppliedPrior) {
        if (codesSet.add(item.schemeCode)) changed = true;
        if (globalKeys.add('${bId}_${item.schemeCode}')) changed = true;
        if (bCode != null && globalKeys.add('${bCode}_${item.schemeCode}')) changed = true;
        if (unsynced.remove(cKeyId)) changed = true;
        if (cKeyCode != null && unsynced.remove(cKeyCode)) changed = true;
        if (synced.add(cKeyCode ?? cKeyId)) changed = true;
      } else {
        if (codesSet.remove(item.schemeCode)) changed = true;
        if (globalKeys.remove('${bId}_${item.schemeCode}')) changed = true;
        if (bCode != null && globalKeys.remove('${bCode}_${item.schemeCode}')) changed = true;
        if (unsynced.remove(cKeyId)) changed = true;
        if (cKeyCode != null && unsynced.remove(cKeyCode)) changed = true;
        if (synced.remove(cKeyId)) changed = true;
        if (cKeyCode != null && synced.remove(cKeyCode)) changed = true;
      }
    }

    if (!changed) return;

    for (final entry in perBeneficiaryCodes.entries) {
      final bId = entry.key;
      final bCode = perBeneficiaryRefCode[bId];
      final list = entry.value.toList();
      await prefs.setStringList(_appliedSchemesKey(bId), list);
      if (bCode != null) {
        await prefs.setStringList(_appliedSchemesKey(bId, bCode), list);
      }
    }

    await prefs.setStringList(_globalExcludedFollowupKeysKey, globalKeys.toList());
    await prefs.setStringList(_unsyncedExcludedFollowupKeysKey, unsynced.toList());
    await prefs.setStringList(_syncedExcludedFollowupKeysKey, synced.toList());
  }

  static Future<void> saveAppliedSchemeCodes(
    int beneficiaryId,
    Set<String> schemeCodes, [
    String? beneficiaryCode,
  ]) async {
    final prefs = await SharedPreferences.getInstance();
    final effectiveCode = await _resolveBeneficiaryCode(prefs, beneficiaryId, beneficiaryCode);
    final list = schemeCodes.toList();

    // Read previous codes
    final oldCodes = (prefs.getStringList(_appliedSchemesKey(beneficiaryId)) ?? []).toSet();
    if (effectiveCode != null) {
      oldCodes.addAll(prefs.getStringList(_appliedSchemesKey(beneficiaryId, effectiveCode)) ?? []);
    }

    await prefs.setStringList(_appliedSchemesKey(beneficiaryId), list);
    await prefs.setBool(_appliedSurveyCompletedKey(beneficiaryId), true);
    if (effectiveCode != null) {
      await prefs.setStringList(
        _appliedSchemesKey(beneficiaryId, effectiveCode),
        list,
      );
      await prefs.setBool(
        _appliedSurveyCompletedKey(beneficiaryId, effectiveCode),
        true,
      );
    }

    // Update global excluded keys
    final globalKeys = (prefs.getStringList(_globalExcludedFollowupKeysKey) ?? []).toSet();
    final unsynced = (prefs.getStringList(_unsyncedExcludedFollowupKeysKey) ?? []).toSet();
    final synced = (prefs.getStringList(_syncedExcludedFollowupKeysKey) ?? []).toSet();

    for (final oldCode in oldCodes) {
      globalKeys.remove('${beneficiaryId}_$oldCode');
      if (effectiveCode != null) {
        globalKeys.remove('${effectiveCode}_$oldCode');
      }
      unsynced.remove(_canonicalFollowupKey(beneficiaryId, oldCode));
      if (effectiveCode != null) {
        unsynced.remove(_canonicalFollowupKey(effectiveCode, oldCode));
      }
      if (!schemeCodes.contains(oldCode)) {
        synced.remove(_canonicalFollowupKey(beneficiaryId, oldCode));
        if (effectiveCode != null) {
          synced.remove(_canonicalFollowupKey(effectiveCode, oldCode));
        }
      }
    }

    for (final newCode in schemeCodes) {
      globalKeys.add('${beneficiaryId}_$newCode');
      if (effectiveCode != null) {
        globalKeys.add('${effectiveCode}_$newCode');
      }
      final cKey = _canonicalFollowupKey(
        effectiveCode ?? beneficiaryId,
        newCode,
      );
      if (!synced.contains(cKey)) {
        unsynced.add(cKey);
      }
    }

    await prefs.setStringList(_globalExcludedFollowupKeysKey, globalKeys.toList());
    await prefs.setStringList(_unsyncedExcludedFollowupKeysKey, unsynced.toList());
    await prefs.setStringList(_syncedExcludedFollowupKeysKey, synced.toList());
  }

  static Future<bool> hasCompletedAppliedSurvey(
    int beneficiaryId, [
    String? beneficiaryCode,
  ]) async {
    final prefs = await SharedPreferences.getInstance();
    final effectiveCode = await _resolveBeneficiaryCode(prefs, beneficiaryId, beneficiaryCode);
    if (effectiveCode != null) {
      final codeCompleted = prefs.getBool(
        _appliedSurveyCompletedKey(beneficiaryId, effectiveCode),
      );
      if (codeCompleted != null) return codeCompleted;
    }
    return prefs.getBool(_appliedSurveyCompletedKey(beneficiaryId)) ?? false;
  }

  static Future<void> resetAppliedSurvey(
    int beneficiaryId, [
    String? beneficiaryCode,
  ]) async {
    final prefs = await SharedPreferences.getInstance();
    final oldCodes = (prefs.getStringList(_appliedSchemesKey(beneficiaryId)) ?? []).toSet();
    if (beneficiaryCode != null && beneficiaryCode.trim().isNotEmpty) {
      oldCodes.addAll(prefs.getStringList(_appliedSchemesKey(beneficiaryId, beneficiaryCode)) ?? []);
    }

    await prefs.remove(_appliedSurveyCompletedKey(beneficiaryId));
    await prefs.remove(_appliedSchemesKey(beneficiaryId));
    if (beneficiaryCode != null && beneficiaryCode.trim().isNotEmpty) {
      await prefs.remove(_appliedSurveyCompletedKey(beneficiaryId, beneficiaryCode));
      await prefs.remove(_appliedSchemesKey(beneficiaryId, beneficiaryCode));
    }

    final globalKeys = (prefs.getStringList(_globalExcludedFollowupKeysKey) ?? []).toSet();
    final unsynced = (prefs.getStringList(_unsyncedExcludedFollowupKeysKey) ?? []).toSet();
    final synced = (prefs.getStringList(_syncedExcludedFollowupKeysKey) ?? []).toSet();

    for (final oldCode in oldCodes) {
      globalKeys.remove('${beneficiaryId}_$oldCode');
      if (beneficiaryCode != null && beneficiaryCode.trim().isNotEmpty) {
        globalKeys.remove('${beneficiaryCode.trim()}_$oldCode');
      }
      final cKey = _canonicalFollowupKey(
        beneficiaryCode != null && beneficiaryCode.trim().isNotEmpty
            ? beneficiaryCode.trim()
            : beneficiaryId,
        oldCode,
      );
      unsynced.remove(cKey);
      synced.remove(cKey);
    }

    await prefs.setStringList(_globalExcludedFollowupKeysKey, globalKeys.toList());
    await prefs.setStringList(_unsyncedExcludedFollowupKeysKey, unsynced.toList());
    await prefs.setStringList(_syncedExcludedFollowupKeysKey, synced.toList());
  }

  // ==========================

  static Future<void> markAppliedSurveyCompleted(
    int beneficiaryId,
    bool completed, [
    String? beneficiaryCode,
  ]) async {
    final prefs = await SharedPreferences.getInstance();
    final effectiveCode = await _resolveBeneficiaryCode(prefs, beneficiaryId, beneficiaryCode);
    await prefs.setBool(_appliedSurveyCompletedKey(beneficiaryId), completed);
    if (effectiveCode != null) {
      await prefs.setBool(_appliedSurveyCompletedKey(beneficiaryId, effectiveCode), completed);
    }
  }

  static Future<void> migrateAppliedSchemesToServerBeneficiary({
    required int localBeneficiaryId,
    required int serverBeneficiaryId,
    String? oldBeneficiaryCode,
    String? newBeneficiaryCode,
  }) async {
    final negId = localBeneficiaryId < 0 ? localBeneficiaryId : -localBeneficiaryId;

    final existingCodes = await getAppliedSchemeCodes(negId, oldBeneficiaryCode);
    final wasCompleted = (await hasCompletedAppliedSurvey(negId, oldBeneficiaryCode)) ||
        existingCodes.isNotEmpty;

    if (!wasCompleted && existingCodes.isEmpty) {
      return;
    }

    await saveAppliedSchemeCodes(
      serverBeneficiaryId,
      existingCodes,
      newBeneficiaryCode,
    );
    await markAppliedSurveyCompleted(
      serverBeneficiaryId,
      wasCompleted,
      newBeneficiaryCode,
    );
  }

  // ==========================
  // Support Center Cache
  // ==========================
  static const String supportCenterCacheKey = 'support_center_contact_cache';

  static Future<SupportCenterModel?> getCachedSupportCenter() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(supportCenterCacheKey);
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final parsed = SupportCenterModel.fromJson(
        Map<String, dynamic>.from(decoded),
      );
      if (!parsed.hasAnyValidContact) return null;
      return parsed;
    } catch (_) {
      return null;
    }
  }

  static Future<void> saveCachedSupportCenter(
    SupportCenterModel contact,
  ) async {
    if (!contact.hasAnyValidContact) {
      return;
    }

    final existing = await getCachedSupportCenter();
    final effectiveMobile = contact.hasValidMobile
        ? SupportCenterModel.normalizeMobile(contact.mobileNumber)
        : (existing?.hasValidMobile == true ? existing!.mobileNumber : '');
    final effectiveEmail = contact.hasValidEmail
        ? SupportCenterModel.normalizeEmail(contact.email)
        : (existing?.hasValidEmail == true ? existing!.email : '');

    if (effectiveMobile.isEmpty && effectiveEmail.isEmpty) {
      return;
    }

    final toSave = SupportCenterModel(
      mobileNumber: effectiveMobile,
      email: effectiveEmail,
      updatedAt: contact.updatedAt ?? existing?.updatedAt,
    );

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(supportCenterCacheKey, jsonEncode(toSave.toJson()));
  }

  static Future<void> clearCachedSupportCenter() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(supportCenterCacheKey);
  }

  // ==========================
  // Logout / Clear Session
  // ==========================
  static Future<void> clearSession() async {
    final prefs = await SharedPreferences.getInstance();

    await prefs.remove(accessTokenKey);
    await prefs.remove(refreshTokenKey);
  }
}
