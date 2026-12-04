import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import '../local/app_database.dart';
import '../models/ beneficiary_model.dart';
import '../models/beneficiary_document_model.dart';

import '../models/dashboard_response.dart';
import '../services/api_service.dart';
import '../services/storage_service.dart';

class BeneficiaryRepository {
  final _dio = ApiService().dio;
  final _appDatabase = AppDatabase.instance;

  Future<Database> get _db => _appDatabase.database;

  String _now() => DateTime.now().toIso8601String();

  // Cache a response in the existing geography_cache table.
  // The table is generic, so it can also store beneficiary API responses.
  Future<void> _saveCache(String key, dynamic data) async {
    final db = await _db;

    await db.insert('geography_cache', {
      'cache_key': key,
      'data': jsonEncode(data),
      'updated_at': _now(),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<Map<String, dynamic>?> _readCache(String key) async {
    final db = await _db;

    final rows = await db.query(
      'geography_cache',
      where: 'cache_key = ?',
      whereArgs: [key],
      limit: 1,
    );

    if (rows.isEmpty) return null;

    try {
      return Map<String, dynamic>.from(
        jsonDecode(rows.first['data'] as String) as Map,
      );
    } catch (_) {
      return null;
    }
  }

  bool _hasDetailedFields(Map<String, dynamic>? map) {
    if (map == null) return false;
    return map['answers'] is Map ||
        map.containsKey('aadhaar_address_state_id') ||
        map.containsKey('address_verification_status') ||
        map['members'] is List ||
        map.containsKey('same_as_permanent_address') ||
        map.containsKey('post_office') ||
        map.containsKey('address_line') ||
        map.containsKey('current_state_id') ||
        map.containsKey('state_name');
  }

  Map<String, dynamic> _mergePreservingRicherFields(
    Map<String, dynamic>? existing,
    Map<String, dynamic> incoming,
  ) {
    if (existing == null || existing.isEmpty) return Map<String, dynamic>.from(incoming);
    final merged = Map<String, dynamic>.from(existing);
    incoming.forEach((key, value) {
      if (value != null) {
        merged[key] = value;
      }
    });
    return merged;
  }

  // Cache individual registered beneficiaries for offline access.
  Future<void> _cacheBeneficiaries(List<BeneficiaryModel> beneficiaries) async {
    final db = await _db;
    final currentUserId = await StorageService.getCurrentUserId();

    final Map<int, Map<String, dynamic>> existingCacheMap = {};
    for (final beneficiary in beneficiaries) {
      try {
        final rows = await db.query(
          'beneficiary_cache',
          columns: const ['data'],
          where: 'server_id = ?',
          whereArgs: [beneficiary.id],
          limit: 1,
        );
        if (rows.isNotEmpty && rows.first['data'] is String) {
          existingCacheMap[beneficiary.id] = Map<String, dynamic>.from(
            jsonDecode(rows.first['data'] as String) as Map,
          );
        }
      } catch (_) {}
    }

    await db.transaction((txn) async {
      for (final beneficiary in beneficiaries) {
        final existingJson = existingCacheMap[beneficiary.id];
        final mergedData = _hasDetailedFields(existingJson)
            ? _mergePreservingRicherFields(existingJson, beneficiary.toJson())
            : beneficiary.toJson();
        await txn.insert('beneficiary_cache', {
          'server_id': beneficiary.id,
          if (currentUserId != null) 'user_id': currentUserId,
          'beneficiary_code': beneficiary.beneficiaryCode,
          'name': beneficiary.name,
          'data': jsonEncode(mergedData),
          'cached_at': _now(),
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
    });

    for (final beneficiary in beneficiaries) {
      try {
        final existing = await _readCache('beneficiary_details_${beneficiary.id}');
        final bool hasRicherDetails = _hasDetailedFields(existing);
        if (!hasRicherDetails) {
          await _saveCache(
            'beneficiary_details_${beneficiary.id}',
            beneficiary.toJson(),
          );
        } else {
          await _saveCache(
            'beneficiary_details_${beneficiary.id}',
            _mergePreservingRicherFields(existing, beneficiary.toJson()),
          );
        }
      } catch (_) {}
    }
  }

  Future<void> cacheSingleBeneficiary(
    BeneficiaryModel beneficiary, {
    Map<String, dynamic>? fullDetails,
  }) async {
    final db = await _db;
    final currentUserId = await StorageService.getCurrentUserId();
    final detailPayload = fullDetails != null
        ? _mergePreservingRicherFields(beneficiary.toJson(), fullDetails)
        : beneficiary.toJson();

    await db.insert('beneficiary_cache', {
      'server_id': beneficiary.id,
      if (currentUserId != null) 'user_id': currentUserId,
      'beneficiary_code': beneficiary.beneficiaryCode,
      'name': beneficiary.name,
      'data': jsonEncode(detailPayload),
      'cached_at': _now(),
    }, conflictAlgorithm: ConflictAlgorithm.replace);

    await _saveCache(
      'beneficiary_details_${beneficiary.id}',
      detailPayload,
    );
  }

  Future<List<BeneficiaryModel>> _getLocalRegisteredBeneficiaries() async {
    final List<BeneficiaryModel> results = [];
    try {
      final db = await _db;
      final currentUserId = await StorageService.getCurrentUserId();

      final whereClause = currentUserId != null && currentUserId.isNotEmpty
          ? "record_state != 'draft' AND (user_id = ? OR user_id IS NULL)"
          : "record_state != 'draft'";
      final whereArgs = currentUserId != null && currentUserId.isNotEmpty
          ? [currentUserId]
          : null;

      final rows = await db.query(
        'beneficiary_records',
        where: whereClause,
        whereArgs: whereArgs,
        orderBy: 'local_id DESC',
      );

      for (final row in rows) {
        try {
          final localId = row['local_id'] as int;
          final serverId = row['server_id'] as int?;
          final state = row['record_state']?.toString() ?? 'pending_sync';

          Map<String, dynamic> payload = {};
          if (row['form_data'] != null) {
            final formData = jsonDecode(row['form_data'] as String);
            if (formData is Map && formData['payload'] is Map) {
              payload = Map<String, dynamic>.from(formData['payload'] as Map);
            } else if (formData is Map) {
              payload = Map<String, dynamic>.from(formData);
            }
          }

          final code = row['beneficiary_code']?.toString() ??
              payload['beneficiary_code']?.toString() ??
              'LOCAL-${localId.toString().padLeft(4, '0')}';

          final name = payload['name']?.toString() ?? 'Unnamed Beneficiary';
          final status = state == 'synced'
              ? 'Active'
              : (state == 'sync_failed'
                  ? 'Sync Failed (Offline)'
                  : 'Pending Sync (Offline)');

          results.add(
            BeneficiaryModel.fromJson({
              ...payload,
              'id': (state == 'synced' && serverId != null && serverId > 0)
                  ? serverId
                  : -localId,
              'beneficiary_code': code,
              'name': name,
              'record_status': status,
              'assessment_status': 'Registered',
              'registration_date': payload['registration_date']?.toString() ??
                  row['created_at']?.toString(),
              'journey_stage': 1,
              'application_count': 0,
            }),
          );
        } catch (_) {}
      }
    } catch (_) {}
    return results;
  }

  Future<List<BeneficiaryModel>> _getCachedServerBeneficiaries() async {
    final List<BeneficiaryModel> results = [];
    try {
      final db = await _db;
      final currentUserId = await StorageService.getCurrentUserId();

      final whereClause = currentUserId != null && currentUserId.isNotEmpty
          ? 'user_id = ? OR user_id IS NULL'
          : null;
      final whereArgs = currentUserId != null && currentUserId.isNotEmpty
          ? [currentUserId]
          : null;

      final rows = await db.query(
        'beneficiary_cache',
        where: whereClause,
        whereArgs: whereArgs,
        orderBy: 'server_id DESC',
      );

      for (final row in rows) {
        try {
          final data = jsonDecode(row['data'] as String);
          if (data is Map) {
            results.add(
              BeneficiaryModel.fromJson(Map<String, dynamic>.from(data)),
            );
          }
        } catch (_) {}
      }
    } catch (_) {}
    return results;
  }

  bool _matchesSearch(BeneficiaryModel item, String? query) {
    if (query == null || query.trim().isEmpty) return true;
    final q = query.trim().toLowerCase();
    if (item.name.toLowerCase().contains(q)) return true;
    if (item.beneficiaryCode.toLowerCase().contains(q)) return true;
    if (item.mobile?.contains(q) == true) return true;
    return false;
  }

  // Read the exact cached page and filters, if available.
  Future<Map<String, dynamic>?> _getCachedBeneficiaries({
    required int page,
    required int perPage,
    String? search,
    int? villageId,
    String? journeyStage,
  }) async {
    final key = _beneficiaryListCacheKey(
      page: page,
      perPage: perPage,
      search: search,
      villageId: villageId,
      journeyStage: journeyStage,
    );

    return _readCache(key);
  }

  String _beneficiaryListCacheKey({
    required int page,
    required int perPage,
    String? search,
    int? villageId,
    String? journeyStage,
  }) {
    return 'beneficiaries_list'
        '_page_$page'
        '_perPage_$perPage'
        '_search_${Uri.encodeComponent(search?.trim().toLowerCase() ?? '')}'
        '_village_${villageId ?? 'all'}'
        '_stage_${journeyStage ?? 'all'}';
  }

  Future<Map<String, dynamic>> getBeneficiaries({
    int page = 1,
    int perPage = 20,
    String? search,
    int? villageId,
    String? journeyStage,
  }) async {
    final normalizedSearch = search?.trim();

    final cacheKey = _beneficiaryListCacheKey(
      page: page,
      perPage: perPage,
      search: normalizedSearch,
      villageId: villageId,
      journeyStage: journeyStage,
    );

    final localRegistrations = await _getLocalRegisteredBeneficiaries();

    try {
      final response = await _dio.get(
        '/beneficiaries',
        queryParameters: {
          'page': page,
          'per_page': perPage,
          if (normalizedSearch != null && normalizedSearch.isNotEmpty)
            'search': normalizedSearch,
          if (villageId != null) 'village_id': villageId,
          if (journeyStage != null) 'journey_stage': journeyStage,
        },
      );

      final body = Map<String, dynamic>.from(response.data as Map);

      if (body['success'] != true) {
        throw Exception(body['message'] ?? 'Unable to load beneficiaries');
      }

      final data = Map<String, dynamic>.from(body['data'] as Map);

      final serverItems = (data['items'] as List? ?? [])
          .map(
            (item) => BeneficiaryModel.fromJson(
              Map<String, dynamic>.from(item as Map),
            ),
          )
          .toList();

      final pagination = Map<String, dynamic>.from(
        data['pagination'] as Map? ?? {},
      );

      // Save server items in beneficiary_cache
      await _cacheBeneficiaries(serverItems);

      // Merge local pending items that haven't been confirmed synced on server yet
      final List<BeneficiaryModel> mergedItems = [];
      final Set<dynamic> seenIds = {};
      final Set<String> seenCodes = {};

      if (page == 1) {
        for (final local in localRegistrations) {
          if (local.recordStatus?.toLowerCase().contains('offline') == true ||
              local.recordStatus?.toLowerCase().contains('pending') == true ||
              local.recordStatus?.toLowerCase().contains('failed') == true ||
              local.id < 0) {
            if (_matchesSearch(local, normalizedSearch)) {
              mergedItems.add(local);
              seenIds.add(local.id);
              if (local.beneficiaryCode.isNotEmpty) {
                seenCodes.add(local.beneficiaryCode.toLowerCase());
              }
            }
          }
        }
      }

      for (final item in serverItems) {
        if (!seenIds.contains(item.id) &&
            (item.beneficiaryCode.isEmpty ||
                !seenCodes.contains(item.beneficiaryCode.toLowerCase()))) {
          mergedItems.add(item);
          seenIds.add(item.id);
          if (item.beneficiaryCode.isNotEmpty) {
            seenCodes.add(item.beneficiaryCode.toLowerCase());
          }
        }
      }

      final serverTotal =
          (pagination['total'] as num?)?.toInt() ?? serverItems.length;
      final totalRecords = serverTotal +
          (page == 1 ? (mergedItems.length - serverItems.length) : 0);

      final result = <String, dynamic>{
        'items': mergedItems,
        'page': (pagination['page'] as num?)?.toInt() ?? page,
        'perPage': (pagination['per_page'] as num?)?.toInt() ?? perPage,
        'total': totalRecords,
        'totalPages': (pagination['total_pages'] as num?)?.toInt() ?? 1,
      };

      // Save response for offline use
      await _saveCache(cacheKey, {
        'items': mergedItems.map((item) => item.toJson()).toList(),
        'page': result['page'],
        'perPage': result['perPage'],
        'total': result['total'],
        'totalPages': result['totalPages'],
      });

      // Update dashboard summary
      try {
        final existingSummary = await StorageService.getDashboardSummary();
        if (page == 1 &&
            (normalizedSearch == null || normalizedSearch.isEmpty)) {
          await StorageService.saveDashboardSummary(
            (existingSummary ?? const DashboardSummary()).copyWith(
              beneficiariesRegistered: totalRecords,
            ),
          );
        }
      } catch (_) {}

      return result;
    } catch (error) {
      debugPrint('Beneficiaries API failed ($error), building offline list...');

      final cached = await _getCachedBeneficiaries(
        page: page,
        perPage: perPage,
        search: normalizedSearch,
        villageId: villageId,
        journeyStage: journeyStage,
      );

      final List<BeneficiaryModel> offlineList = [];
      final Set<dynamic> seenIds = {};
      final Set<String> seenCodes = {};

      for (final local in localRegistrations) {
        if (_matchesSearch(local, normalizedSearch)) {
          offlineList.add(local);
          seenIds.add(local.id);
          if (local.beneficiaryCode.isNotEmpty) {
            seenCodes.add(local.beneficiaryCode.toLowerCase());
          }
        }
      }

      if (cached != null) {
        final cachedItems = (cached['items'] as List? ?? [])
            .map(
              (item) => BeneficiaryModel.fromJson(
                Map<String, dynamic>.from(item as Map),
              ),
            )
            .toList();

        for (final item in cachedItems) {
          if (!seenIds.contains(item.id) &&
              (item.beneficiaryCode.isEmpty ||
                  !seenCodes.contains(item.beneficiaryCode.toLowerCase()))) {
            if (_matchesSearch(item, normalizedSearch)) {
              offlineList.add(item);
              seenIds.add(item.id);
              if (item.beneficiaryCode.isNotEmpty) {
                seenCodes.add(item.beneficiaryCode.toLowerCase());
              }
            }
          }
        }
      } else {
        final serverCached = await _getCachedServerBeneficiaries();
        for (final item in serverCached) {
          if (!seenIds.contains(item.id) &&
              (item.beneficiaryCode.isEmpty ||
                  !seenCodes.contains(item.beneficiaryCode.toLowerCase()))) {
            if (_matchesSearch(item, normalizedSearch)) {
              offlineList.add(item);
              seenIds.add(item.id);
              if (item.beneficiaryCode.isNotEmpty) {
                seenCodes.add(item.beneficiaryCode.toLowerCase());
              }
            }
          }
        }
      }

      return {
        'items': offlineList,
        'page': page,
        'perPage': perPage,
        'total': offlineList.length,
        'totalPages': 1,
      };
    }
  }

  Future<Map<String, dynamic>> getBeneficiaryDetails(int id) async {
    final cacheKey = 'beneficiary_details_$id';

    if (id <= 0) {
      // Local offline beneficiary - load directly from SQLite beneficiary_records
      try {
        final db = await _db;
        final rows = await db.query(
          'beneficiary_records',
          where: 'local_id = ?',
          whereArgs: [id.abs()],
          limit: 1,
        );
        if (rows.isNotEmpty) {
          final row = rows.first;
          if (row['form_data'] != null) {
            final formData = Map<String, dynamic>.from(
              jsonDecode(row['form_data'] as String) as Map,
            );
            final payload = formData['payload'] is Map
                ? Map<String, dynamic>.from(formData['payload'] as Map)
                : formData;
            payload['id'] = id;
            payload['beneficiary_code'] = row['beneficiary_code']?.toString() ??
                payload['beneficiary_code']?.toString() ??
                'LOCAL-${id.abs().toString().padLeft(4, '0')}';
            return payload;
          }
        }
      } catch (_) {}
    }

    try {
      final response = await _dio.get('/beneficiaries/$id');
      final body = Map<String, dynamic>.from(response.data as Map);

      if (body['success'] != true) {
        throw Exception(
          body['message'] ?? 'Unable to load beneficiary details',
        );
      }

      final data = Map<String, dynamic>.from(body['data'] as Map);

      await _saveCache(cacheKey, data);
      try {
        final db = await _db;
        final currentUserId = await StorageService.getCurrentUserId();
        await db.insert('beneficiary_cache', {
          'server_id': id,
          if (currentUserId != null) 'user_id': currentUserId,
          'beneficiary_code': data['beneficiary_code']?.toString() ?? '',
          'name': data['name']?.toString() ?? '',
          'data': jsonEncode(data),
          'cached_at': _now(),
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      } catch (_) {}
      await persistProfileAttributes(id, data, source: 'api_detail');

      return data;
    } catch (error) {
      Map<String, dynamic>? localRecordPayload;
      try {
        final db = await _db;
        final rows = await db.query(
          'beneficiary_records',
          where: id > 0 ? 'server_id = ?' : 'local_id = ?',
          whereArgs: [id.abs()],
          limit: 1,
        );
        if (rows.isNotEmpty && rows.first['form_data'] != null) {
          final formData = Map<String, dynamic>.from(
            jsonDecode(rows.first['form_data'] as String) as Map,
          );
          localRecordPayload = formData['payload'] is Map
              ? Map<String, dynamic>.from(formData['payload'] as Map)
              : formData;
        }
      } catch (_) {}

      // 1. Try exact details cache key (enriched with local registration payload if needed)
      final cached = await _readCache(cacheKey);
      if (cached != null) {
        return localRecordPayload != null
            ? _mergePreservingRicherFields(localRecordPayload, cached)
            : cached;
      }

      // 2. Try beneficiary_cache SQLite table
      try {
        final db = await _db;
        final rows = await db.query(
          'beneficiary_cache',
          where: 'server_id = ?',
          whereArgs: [id],
          limit: 1,
        );
        if (rows.isNotEmpty) {
          final raw = rows.first['data'] as String;
          final json = Map<String, dynamic>.from(jsonDecode(raw) as Map);
          final enriched = localRecordPayload != null
              ? _mergePreservingRicherFields(localRecordPayload, json)
              : json;
          await _saveCache(cacheKey, enriched);
          return enriched;
        }
      } catch (_) {}

      // 3. Try local offline registrations in beneficiary_records
      if (localRecordPayload != null) {
        await _saveCache(cacheKey, localRecordPayload);
        return localRecordPayload;
      }

      // 4. Try scanning cached beneficiary lists
      try {
        final db = await _db;
        final rows = await db.query(
          'geography_cache',
          where: "cache_key LIKE 'beneficiaries_list_%'",
        );
        for (final row in rows) {
          final raw = row['data'] as String;
          final json = jsonDecode(raw);
          if (json is Map && json['items'] is List) {
            for (final item in json['items']) {
              if (item is Map &&
                  (item['id'] == id || item['server_id'] == id)) {
                final match = Map<String, dynamic>.from(item);
                await _saveCache(cacheKey, match);
                return match;
              }
            }
          }
        }
      } catch (_) {}

      throw Exception(
        'Unable to load beneficiary details. '
        'No cached details are available. Details: $error',
      );
    }
  }

  /// Fetches existing uploaded documents for the specified beneficiary.
  /// Endpoint: GET /beneficiaries/{beneficiary_id}/documents
  Future<List<BeneficiaryDocumentModel>> getBeneficiaryDocuments(int id) async {
    final cacheKey = 'beneficiary_documents_$id';

    if (id <= 0) {
      // Local offline beneficiary has no server documents yet
      return [];
    }

    try {
      final response = await _dio.get('/beneficiaries/$id/documents');
      final dynamic raw = response.data;
      List<dynamic> items = [];

      if (raw is Map) {
        final body = Map<String, dynamic>.from(raw);
        if (body['data'] is List) {
          items = body['data'] as List;
        } else if (body['data'] is Map) {
          final dataMap = body['data'] as Map;
          if (dataMap['documents'] is List) {
            items = dataMap['documents'] as List;
          } else if (dataMap['items'] is List) {
            items = dataMap['items'] as List;
          } else if (dataMap['data'] is List) {
            items = dataMap['data'] as List;
          }
        } else if (body['documents'] is List) {
          items = body['documents'] as List;
        }
      } else if (raw is List) {
        items = raw;
      }

      final docs = items
          .map((item) => BeneficiaryDocumentModel.fromJson(
                Map<String, dynamic>.from(item as Map),
              ))
          .toList();

      // Cache locally in SQLite for offline access
      await _saveCache(cacheKey, {'items': items});
      await persistUploadedDocuments(id, items);

      return docs;
    } catch (error) {
      debugPrint('Failed to fetch beneficiary documents online: $error');

      // Offline fallback: Check SQLite cache
      final cached = await _readCache(cacheKey);
      if (cached != null) {
        final dynamic cachedItems =
            cached['items'] ?? cached['data'] ?? cached['documents'];
        if (cachedItems is List) {
          return cachedItems
              .map((item) => BeneficiaryDocumentModel.fromJson(
                    Map<String, dynamic>.from(item as Map),
                  ))
              .toList();
        }
      }

      rethrow;
    }
  }

  /// Persists beneficiary profile & assessment attributes in SQLite for offline evaluation.
  Future<void> persistProfileAttributes(
    int beneficiaryId,
    Map<String, dynamic> raw, {
    String source = 'api',
  }) async {
    if (beneficiaryId == 0) return;
    try {
      final db = await _db;
      final now = _now();
      final Map<String, dynamic> flat = {};
      raw.forEach((k, v) {
        if (k == 'answers' || k == 'members' || k == '_children' || k == '_uploaded_documents') {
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

  /// Persists uploaded physical documents in SQLite for offline document matching.
  Future<void> persistUploadedDocuments(
    int beneficiaryId,
    List<dynamic> items,
  ) async {
    if (beneficiaryId == 0) return;
    try {
      final db = await _db;
      final now = _now();
      await db.transaction((txn) async {
        await txn.delete(
          'beneficiary_documents_cache',
          where: 'beneficiary_id = ?',
          whereArgs: [beneficiaryId],
        );
        final batch = txn.batch();
        for (final item in items) {
          if (item is! Map) continue;
          final map = Map<String, dynamic>.from(item);
          final id = (map['id'] as num?)?.toInt() ?? 0;
          final docTypeId = (map['document_type_id'] as num?)?.toInt() ?? 0;
          final code = (map['document_code'] ?? map['code'])?.toString();
          final name = (map['document_name'] ?? map['document_type'] ?? map['name'])?.toString();
          final status = (map['verification_status'] ?? map['status'] ?? 'Pending').toString();
          batch.insert(
            'beneficiary_documents_cache',
            {
              'id': id,
              'beneficiary_id': beneficiaryId,
              'document_type_id': docTypeId,
              'code': code,
              'document_name': name,
              'verification_status': status,
              'data': jsonEncode(map),
              'cached_at': now,
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
        await batch.commit(noResult: true);
      });
    } catch (e) {
      debugPrint('Failed to persist beneficiary_documents_cache: $e');
    }
  }
}
