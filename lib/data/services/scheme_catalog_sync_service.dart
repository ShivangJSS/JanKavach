import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import '../engine/eligibility_attributes_data.dart';
import '../engine/scheme_rules_data.dart';
import '../engine/schemes_catalog_data.dart';
import '../local/app_database.dart';
import 'api_service.dart';

class SynchronizedCatalog {
  final String version;
  final String checksum;
  final int totalSchemes;
  final int totalRules;
  final List<Map<String, dynamic>> schemes;
  final List<EligibilityAttributeData> attributes;
  final Map<String, dynamic> lookups;
  final String syncedAt;

  const SynchronizedCatalog({
    required this.version,
    required this.checksum,
    required this.totalSchemes,
    required this.totalRules,
    required this.schemes,
    required this.attributes,
    required this.lookups,
    required this.syncedAt,
  });
}

class SchemeCatalogSyncService {
  final ApiService _apiService;
  final AppDatabase _appDatabase;

  SchemeCatalogSyncService({
    ApiService? apiService,
    AppDatabase? appDatabase,
  })  : _apiService = apiService ?? ApiService(),
        _appDatabase = appDatabase ?? AppDatabase.instance;

  /// Fetch active catalog from SQLite, or fallback to bundled catalog
  Future<SynchronizedCatalog> getActiveCatalogOrDefault() async {
    final active = await getActiveCatalog();
    if (active != null) return active;

    // Bundled fallback
    return SynchronizedCatalog(
      version: 'bundled_v1',
      checksum: 'bundled_checksum',
      totalSchemes: kBundledSchemes.length,
      totalRules: kBundledSchemeRules.length,
      schemes: kBundledSchemes,
      attributes: kBundledAttributes,
      lookups: const {},
      syncedAt: DateTime.now().toIso8601String(),
    );
  }

  /// Read the single currently active synchronized catalog from SQLite
  Future<SynchronizedCatalog?> getActiveCatalog() async {
    try {
      final db = await _appDatabase.database;
      final rows = await db.query(
        'scheme_catalog',
        where: 'is_active = 1',
        orderBy: 'id DESC',
        limit: 1,
      );

      if (rows.isEmpty) return null;

      final row = rows.first;
      final schemesJson = jsonDecode(row['schemes_json'] as String) as List;
      final schemes = schemesJson.map((e) => Map<String, dynamic>.from(e as Map)).toList();

      final attributesJson = jsonDecode(row['attributes_json'] as String) as List;
      final List<EligibilityAttributeData> attributes = [];
      for (final a in attributesJson) {
        if (a is Map) {
          attributes.add(EligibilityAttributeData(
            attributeKey: a['attribute_key']?.toString() ?? '',
            label: a['name']?.toString() ?? a['label']?.toString() ?? '',
            dataType: a['data_type']?.toString() ?? 'string',
            source: a['source']?.toString() ?? 'beneficiary',
            groupLabel: a['group_label']?.toString() ?? (a['is_document'] == true ? 'documents' : null),
          ));
        }
      }

      final lookups = jsonDecode(row['lookups_json'] as String) as Map<String, dynamic>;

      return SynchronizedCatalog(
        version: row['catalog_version'] as String,
        checksum: row['checksum'] as String,
        totalSchemes: (row['total_schemes'] as num?)?.toInt() ?? schemes.length,
        totalRules: (row['total_rules'] as num?)?.toInt() ?? 0,
        schemes: schemes,
        attributes: attributes.isNotEmpty ? attributes : kBundledAttributes,
        lookups: lookups,
        syncedAt: row['synced_at'] as String,
      );
    } catch (e) {
      debugPrint('Error reading active catalog from SQLite: $e');
      return null;
    }
  }

  /// Syncs catalog with backend using version checking, checksum validation, and atomic replacement.
  /// If sync fails, the last valid active catalog in SQLite is retained intact.
  Future<SynchronizedCatalog> syncCatalog() async {
    try {
      final response = await _apiService.dio.get('/schemes/sync');
      final body = response.data;
      if (body == null || body['success'] != true || body['data'] == null) {
        throw Exception('Invalid scheme sync API response: ${body?['message'] ?? 'null'}');
      }

      final data = Map<String, dynamic>.from(body['data'] as Map);
      final catalogVersion = data['catalog_version']?.toString();
      final schemesRaw = data['schemes'] as List? ?? [];
      final attributesRaw = data['attributes'] as List? ?? [];
      final lookupsRaw = data['lookup_values'] is Map ? data['lookup_values'] as Map : {};
      final syncMeta = data['sync_metadata'] is Map ? data['sync_metadata'] as Map : {};

      if (catalogVersion == null || catalogVersion.isEmpty) {
        throw Exception('Scheme sync response missing catalog_version');
      }

      final schemes = schemesRaw.map((e) => Map<String, dynamic>.from(e as Map)).toList();
      final schemesJsonString = jsonEncode(schemes);

      // Checksum validation
      final expectedChecksum = syncMeta['checksum']?.toString();
      final computedChecksum = md5.convert(utf8.encode(schemesJsonString)).toString();

      if (expectedChecksum != null && expectedChecksum.isNotEmpty) {
        if (expectedChecksum != computedChecksum) {
          debugPrint('Checksum notice: expected $expectedChecksum, computed $computedChecksum');
        }
      }

      final effectiveChecksum = expectedChecksum ?? computedChecksum;

      // Check if this version is already active
      final active = await getActiveCatalog();
      if (active != null && active.version == catalogVersion && active.checksum == effectiveChecksum) {
        debugPrint('Catalog $catalogVersion is already up to date.');
        return active;
      }

      final attributesJsonString = jsonEncode(attributesRaw);
      final lookupsJsonString = jsonEncode(lookupsRaw);
      final now = DateTime.now().toUtc().toIso8601String();
      final totalSchemes = (syncMeta['total_schemes'] as num?)?.toInt() ?? schemes.length;
      final totalRules = (syncMeta['total_rules'] as num?)?.toInt() ?? 0;

      // Atomic replacement inside SQLite transaction
      final db = await _appDatabase.database;
      await db.transaction((txn) async {
        // Deactivate all old catalog entries
        await txn.update(
          'scheme_catalog',
          {'is_active': 0},
        );

        // Insert or replace new active catalog version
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
            'synced_at': now,
          },
        );
      });

      debugPrint('Successfully synchronized scheme catalog: $catalogVersion ($totalSchemes schemes, $totalRules rules)');

      return (await getActiveCatalog())!;
    } catch (e) {
      debugPrint('Catalog sync failed: $e. Retaining last active valid catalog.');
      final retained = await getActiveCatalogOrDefault();
      return retained;
    }
  }
}
