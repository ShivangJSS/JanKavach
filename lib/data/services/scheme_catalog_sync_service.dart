import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../engine/eligibility_attributes_data.dart';
import '../engine/scheme_rules_data.dart';
import '../engine/schemes_catalog_data.dart';
import '../local/app_database.dart';
import 'api_service.dart';
import 'geography_service.dart';

class SynchronizedCatalog {
  final String version;
  final String checksum;
  final int totalSchemes;
  final int totalRules;
  final List<Map<String, dynamic>> schemes;
  final List<EligibilityAttributeData> attributes;
  final Map<String, dynamic> lookups;
  final String syncedAt;
  final bool isSynchronizedFromServer;

  const SynchronizedCatalog({
    required this.version,
    required this.checksum,
    required this.totalSchemes,
    required this.totalRules,
    required this.schemes,
    required this.attributes,
    required this.lookups,
    required this.syncedAt,
    this.isSynchronizedFromServer = true,
  });
}

class SchemeCatalogSyncService {
  final Dio _dio;
  final AppDatabase _appDatabase;

  static Future<SynchronizedCatalog>? _inFlightSync;

  SchemeCatalogSyncService({
    ApiService? apiService,
    Dio? dio,
    AppDatabase? appDatabase,
  })  : _dio = dio ?? (apiService ?? ApiService()).dio,
        _appDatabase = appDatabase ?? AppDatabase.instance;

  /// Fetch active catalog from SQLite, or fallback to bundled catalog only when
  /// no synchronized catalog has been saved yet.
  Future<SynchronizedCatalog> getActiveCatalogOrDefault() async {
    final active = await getActiveCatalog();
    if (active != null) return active;

    // Bundled fallback when offline prior to first catalog sync
    return SynchronizedCatalog(
      version: 'bundled_v1',
      checksum: 'bundled_checksum',
      totalSchemes: kBundledSchemes.length,
      totalRules: kBundledSchemeRules.length,
      schemes: kBundledSchemes,
      attributes: kBundledAttributes,
      lookups: const {},
      syncedAt: DateTime.now().toIso8601String(),
      isSynchronizedFromServer: false,
    );
  }

  /// Returns true if a valid synchronized catalog from the server exists locally.
  Future<bool> hasSynchronizedCatalog() async {
    return (await getActiveCatalog()) != null;
  }

  /// Read the single currently active synchronized catalog from SQLite.
  Future<SynchronizedCatalog?> getActiveCatalog() async {
    try {
      final db = await _appDatabase.database;
      final rows = await db.query(
        'scheme_catalog',
        where: 'is_active = 1',
        orderBy: 'id DESC',
        limit: 5,
      );

      for (final row in rows) {
        final syncStatus = (row['sync_status']?.toString().trim().toLowerCase() ?? 'synced');
        if (syncStatus.isNotEmpty && syncStatus != 'synced') {
          continue;
        }

        final dynamic rawSchemesDecoded = jsonDecode(row['schemes_json'] as String);
        if (rawSchemesDecoded is! List || rawSchemesDecoded.isEmpty) {
          continue;
        }
        final schemes = rawSchemesDecoded
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        if (schemes.isEmpty) continue;

        final List<EligibilityAttributeData> attributes = [];
        try {
          final attributesJson = jsonDecode(row['attributes_json'] as String);
          if (attributesJson is List) {
            for (final a in attributesJson) {
              if (a is Map) {
                final isDoc = a['is_document'] == true ||
                    a['group_label']?.toString().toLowerCase() == 'documents';
                attributes.add(
                  EligibilityAttributeData(
                    attributeKey: a['attribute_key']?.toString() ?? '',
                    label: a['label']?.toString() ?? a['name']?.toString() ?? '',
                    dataType: a['data_type']?.toString() ?? 'string',
                    lookupKey: a['lookup_key']?.toString(),
                    source: a['source']?.toString() ?? 'beneficiary',
                    sourceColumn: a['source_column']?.toString(),
                    unit: a['unit']?.toString(),
                    groupLabel: a['group_label']?.toString() ??
                        (isDoc ? 'Documents' : null),
                    description: a['description']?.toString(),
                  ),
                );
              }
            }
          }
        } catch (_) {}

        Map<String, dynamic> lookups = <String, dynamic>{};
        try {
          final rawLookups = jsonDecode(row['lookups_json'] as String);
          if (rawLookups is Map) {
            lookups = Map<String, dynamic>.from(rawLookups);
          }
        } catch (_) {}

        return SynchronizedCatalog(
          version: row['catalog_version'] as String,
          checksum: row['checksum'] as String,
          totalSchemes: (row['total_schemes'] as num?)?.toInt() ?? schemes.length,
          totalRules: (row['total_rules'] as num?)?.toInt() ?? 0,
          schemes: schemes,
          attributes: attributes.isNotEmpty ? attributes : kBundledAttributes,
          lookups: lookups,
          syncedAt: row['synced_at'] as String,
          isSynchronizedFromServer: true,
        );
      }

      return null;
    } catch (e) {
      debugPrint('Error reading active catalog from SQLite: $e');
      return null;
    }
  }

  /// Syncs catalog with backend using version checking, structural validation,
  /// and atomic SQLite replacement. If sync fails or returns non-JSON/empty,
  /// the last valid active catalog in SQLite is retained intact.
  Future<SynchronizedCatalog> syncCatalog() async {
    if (_inFlightSync != null) {
      return _inFlightSync!;
    }
    final future = _performSyncCatalog();
    _inFlightSync = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlightSync, future)) {
        _inFlightSync = null;
      }
    }
  }

  Future<SynchronizedCatalog> _performSyncCatalog() async {
    const endpoint = '/schemes/sync';
    try {
      final response = await _dio.get(
        endpoint,
        options: Options(
          responseType: ResponseType.plain,
          headers: const {'Accept': 'application/json'},
        ),
      );

      final decoded = GeographyService.decodeJsonSafely(
        response.data,
        endpoint: '${_dio.options.baseUrl}$endpoint',
        statusCode: response.statusCode,
      );

      if (decoded is! Map) {
        throw Exception('Invalid scheme sync API response format');
      }

      final body = Map<String, dynamic>.from(decoded);
      if (body['success'] != true || body['data'] is! Map) {
        throw Exception(
          'Invalid scheme sync API response: ${body['message'] ?? 'null'}',
        );
      }

      final data = Map<String, dynamic>.from(body['data'] as Map);
      final catalogVersion = data['catalog_version']?.toString().trim();
      final schemesRaw = data['schemes'];
      final attributesRaw = data['attributes'] as List? ?? [];
      final lookupsRaw =
          data['lookup_values'] is Map ? data['lookup_values'] as Map : {};
      final syncMeta =
          data['sync_metadata'] is Map ? data['sync_metadata'] as Map : {};

      if (catalogVersion == null || catalogVersion.isEmpty) {
        throw Exception('Scheme sync response missing catalog_version');
      }

      if (schemesRaw is! List || schemesRaw.isEmpty) {
        throw Exception('Scheme sync response returned empty schemes list');
      }

      final schemes = schemesRaw
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .where((s) => (s['id'] as num?)?.toInt() != null)
          .toList();

      if (schemes.isEmpty) {
        throw Exception('No valid schemes found in synchronized catalog');
      }

      // Compute & resolve checksum
      final schemesJsonString = jsonEncode(schemes);
      final serverChecksum = syncMeta['checksum']?.toString().trim();
      final computedChecksum =
          md5.convert(utf8.encode(schemesJsonString)).toString();
      final effectiveChecksum =
          (serverChecksum != null && serverChecksum.isNotEmpty)
              ? serverChecksum
              : computedChecksum;

      // Skip rewrite if identical version & checksum already active
      final active = await getActiveCatalog();
      if (active != null &&
          active.version == catalogVersion &&
          active.checksum == effectiveChecksum) {
        debugPrint('Catalog $catalogVersion is already up to date.');
        return active;
      }

      final attributesJsonString = jsonEncode(attributesRaw);
      final lookupsJsonString = jsonEncode(lookupsRaw);
      final now = DateTime.now().toUtc().toIso8601String();
      final totalSchemes =
          (syncMeta['total_schemes'] as num?)?.toInt() ?? schemes.length;
      final countedRules = schemes.fold<int>(
        0,
        (acc, s) => acc + (s['rules'] is List ? (s['rules'] as List).length : 0),
      );
      final totalRules =
          (syncMeta['total_rules'] as num?)?.toInt() ?? countedRules;

      // Atomic replacement inside SQLite transaction
      final db = await _appDatabase.database;
      await db.transaction((txn) async {
        await txn.update(
          'scheme_catalog',
          {'is_active': 0},
        );

        await txn.insert(
          'scheme_catalog',
          {
            'catalog_version': catalogVersion,
            'checksum': effectiveChecksum,
            'total_schemes': totalSchemes,
            'total_rules': totalRules,
            'schemes_json': schemesJsonString,
            'attributes_json': attributesJsonString,
            'lookups_json': lookupsJsonString,
            'is_active': 1,
            'sync_status': 'synced',
            'synced_at': now,
          },
        );
      });

      debugPrint(
        'Successfully synchronized scheme catalog: $catalogVersion ($totalSchemes schemes, $totalRules rules)',
      );

      final loaded = await getActiveCatalog();
      if (loaded != null) return loaded;
      throw Exception('Failed to read newly persisted catalog');
    } catch (e) {
      debugPrint('Catalog sync failed: $e. Retaining last active valid catalog.');
      return getActiveCatalogOrDefault();
    }
  }
}
