import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kavach/core/localization/app_localizations.dart';
import 'package:kavach/data/engine/offline_eligibility_engine.dart';
import 'package:kavach/data/engine/scheme_rules_data.dart';
import 'package:kavach/data/local/app_database.dart';
import 'package:kavach/data/models/master_data_download_result.dart';
import 'package:kavach/data/providers/language_provider.dart';
import 'package:kavach/data/services/geography_service.dart';
import 'package:kavach/data/services/scheme_catalog_sync_service.dart';
import 'package:kavach/data/services/storage_service.dart';
import 'package:kavach/views/settings_screen/settings_screen.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'in_memory_db_helper.dart';

class _PreloadedLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  final AppLocalizations instance;
  const _PreloadedLocalizationsDelegate(this.instance);

  @override
  bool isSupported(Locale locale) => true;

  @override
  Future<AppLocalizations> load(Locale locale) async => instance;

  @override
  bool shouldReload(covariant LocalizationsDelegate<AppLocalizations> old) =>
      false;
}

class _MasterAndCatalogAdapter implements HttpClientAdapter {
  int statusCode = 200;
  String? forcedRawBody;
  int requestCount = 0;
  Completer<void>? gate;
  final List<String> paths = [];
  final List<Map<String, String>> masterDataQueries = [];
  final Map<String, ({int status, String body})> perPath = {};

  /// Dataset for chunked endpoints: entity -> list of rows sorted by id asc.
  Map<String, List<Map<String, dynamic>>> dataset = _defaultDataset();

  /// Optional override for summary counts (to simulate mismatch).
  Map<String, int>? summaryCountOverride;

  /// Optional per-request failure injection: key = '$entity:$afterId' -> ({status, body})
  final Map<String, ({int status, String body})> chunkOverrides = {};

  static Map<String, List<Map<String, dynamic>>> _defaultDataset({
    bool includeExtraDistrict = false,
    bool duplicateRows = false,
    bool multiChunk = false,
  }) {
    if (!multiChunk) {
      return {
        'states': [
          {'id': 36, 'name': 'Bihar'},
          if (duplicateRows) {'id': 36, 'name': 'Bihar'},
          {'id': 38, 'name': 'Uttar Pradesh'},
        ],
        'districts': [
          {'id': 501, 'state_id': 36, 'name': 'Patna'},
          if (duplicateRows) {'id': 501, 'state_id': 36, 'name': 'Patna'},
          if (includeExtraDistrict) {'id': 502, 'state_id': 36, 'name': 'Gaya'},
          {'id': 601, 'state_id': 38, 'name': 'Lucknow'},
        ],
        'blocks': [
          {'id': 7001, 'district_id': 501, 'name': 'Phulwari'},
          if (duplicateRows)
            {'id': 7001, 'district_id': 501, 'name': 'Phulwari'},
        ],
        'gram_panchayats': [
          {'id': 8001, 'block_id': 7001, 'name': 'Rampur GP'},
        ],
        'villages': [
          {
            'id': 9001,
            'block_id': 7001,
            'gram_panchayat_id': 8001,
            'name': 'Rampur Village',
            'area_type': 'Rural',
            'pincode': '801505',
          },
          if (duplicateRows)
            {
              'id': 9001,
              'block_id': 7001,
              'gram_panchayat_id': 8001,
              'name': 'Rampur Village',
              'area_type': 'Rural',
              'pincode': '801505',
            },
        ],
      };
    }

    // Multi-chunk dataset (total 22 rows, dynamic chunks across all 5 entities)
    return {
      'states': [
        {'id': 10, 'name': 'Bihar'},
        {'id': 20, 'name': 'Jharkhand'},
        {'id': 30, 'name': 'Uttar Pradesh'},
      ],
      'districts': [
        {'id': 101, 'state_id': 10, 'name': 'Patna'},
        {'id': 102, 'state_id': 10, 'name': 'Gaya'},
        {'id': 201, 'state_id': 20, 'name': 'Ranchi'},
        {'id': 301, 'state_id': 30, 'name': 'Lucknow'},
      ],
      'blocks': [
        {'id': 1001, 'district_id': 101, 'name': 'Phulwari'},
        {'id': 1002, 'district_id': 101, 'name': 'Bihta'},
        {'id': 3001, 'district_id': 301, 'name': 'Bakshi Ka Talab'},
      ],
      'gram_panchayats': [
        {'id': 5001, 'block_id': 1001, 'name': 'Rampur GP'},
        {'id': 5002, 'block_id': 1001, 'name': 'Danapur GP'},
        {'id': 5003, 'block_id': 1002, 'name': 'Bihta GP'},
        {'id': 5004, 'block_id': 3001, 'name': 'BKT East GP'},
        {'id': 5005, 'block_id': 3001, 'name': 'BKT West GP'},
      ],
      'villages': [
        {
          'id': 9001,
          'block_id': 1001,
          'gram_panchayat_id': 5001,
          'name': 'Rampur Alpha',
          'area_type': 'Rural',
          'pincode': '801505',
        },
        {
          'id': 9002,
          'block_id': 1001,
          'gram_panchayat_id': 5001,
          'name': 'Rampur Beta',
          'area_type': 'Rural',
          'pincode': '801505',
        },
        {
          'id': 9003,
          'block_id': 1001,
          'gram_panchayat_id': 5002,
          'name': 'Danapur One',
          'area_type': 'Rural',
          'pincode': '801503',
        },
        {
          'id': 9004,
          'block_id': 1002,
          'gram_panchayat_id': 5003,
          'name': 'Bihta Kala',
          'area_type': 'Rural',
          'pincode': '801103',
        },
        {
          'id': 9005,
          'block_id': 1002,
          'gram_panchayat_id': 5003,
          'name': 'Bihta Khurd',
          'area_type': 'Rural',
          'pincode': '801103',
        },
        {
          'id': 9006,
          'block_id': 3001,
          'gram_panchayat_id': 5004,
          'name': 'BKT Nagar',
          'area_type': 'Urban',
          'pincode': '226201',
        },
        {
          'id': 9007,
          'block_id': 3001,
          'gram_panchayat_id': 5005,
          'name': 'BKT Puram',
          'area_type': 'Rural',
          'pincode': '226201',
        },
      ],
    };
  }

  Map<String, int> _uniqueCounts() {
    final counts = <String, int>{};
    for (final entity in GeographyService.masterEntities) {
      final rows = dataset[entity] ?? const [];
      counts[entity] = rows.map((r) => r['id']).toSet().length;
    }
    return counts;
  }

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requestCount++;
    paths.add(options.uri.path);
    if (gate != null) {
      await gate!.future;
    }

    final override = perPath[options.uri.path];
    if (override != null) {
      return ResponseBody.fromString(
        override.body,
        override.status,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      );
    }

    if (forcedRawBody != null || statusCode != 200) {
      return ResponseBody.fromString(
        forcedRawBody ?? '{}',
        statusCode,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      );
    }

    if (options.uri.path.endsWith('/geography/master-data/summary')) {
      final counts = summaryCountOverride ?? _uniqueCounts();
      final totalRecords = counts.values.fold<int>(0, (a, b) => a + b);
      final body = jsonEncode({
        'success': true,
        'message': 'Geography master data summary fetched successfully.',
        'data': {
          'counts': counts,
          'total_records': totalRecords,
          'default_chunk_size': 5000,
          'entities': GeographyService.masterEntities
              .map((e) => {'entity': e, 'count': counts[e] ?? 0})
              .toList(),
        },
      });
      return ResponseBody.fromString(
        body,
        200,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      );
    }

    if (options.uri.path.endsWith('/geography/master-data')) {
      final entity = options.queryParameters['entity']?.toString() ?? 'states';
      final afterId =
          int.tryParse(options.queryParameters['after_id']?.toString() ?? '0') ??
              0;
      final limit =
          int.tryParse(options.queryParameters['limit']?.toString() ?? '5000') ??
              5000;
      masterDataQueries.add({
        'entity': entity,
        'after_id': '$afterId',
        'limit': '$limit',
      });

      final chunkOverride = chunkOverrides['$entity:$afterId'];
      if (chunkOverride != null) {
        return ResponseBody.fromString(
          chunkOverride.body,
          chunkOverride.status,
          headers: {
            Headers.contentTypeHeader: ['application/json'],
          },
        );
      }

      final allRows = List<Map<String, dynamic>>.from(dataset[entity] ?? const [])
        ..sort((a, b) => ((a['id'] as num).toInt()).compareTo((b['id'] as num).toInt()));
      final afterRows =
          allRows.where((r) => (r['id'] as num).toInt() > afterId).toList();
      final chunk = afterRows.take(limit).toList();
      final hasMore = afterRows.length > limit;
      final lastId =
          chunk.isNotEmpty ? (chunk.last['id'] as num).toInt() : afterId;
      final nextAfterId = hasMore ? lastId : null;
      final counts = summaryCountOverride ?? _uniqueCounts();
      final total = counts[entity] ?? allRows.length;

      final body = jsonEncode({
        'success': true,
        'message': 'Geography master data fetched successfully.',
        'data': {
          'entity': entity,
          'items': chunk,
          'counts': counts,
          'pagination': {
            'mode': 'cursor',
            'limit': limit,
            'total_pages': total > 0 ? ((total + limit - 1) ~/ limit) : 0,
            'total': total,
            'returned': chunk.length,
            'after_id': afterId,
            'last_id': lastId,
            'next_after_id': nextAfterId,
            'has_more': hasMore,
          },
        },
      });
      return ResponseBody.fromString(
        body,
        200,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      );
    }

    return ResponseBody.fromString(
      '{"success": false, "message": "Not mocked"}',
      404,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late InMemoryDatabase fakeDb;
  late _MasterAndCatalogAdapter adapter;
  late Dio dio;
  bool isConnected = true;

  setUp(() {
    SharedPreferences.setMockInitialValues({
      StorageService.accessTokenKey: 'tok_master_123',
    });
    GeographyService.resetSyncStateForTest();
    fakeDb = InMemoryDatabase();
    AppDatabase.instance.setDatabaseForTest(fakeDb);
    adapter = _MasterAndCatalogAdapter();
    dio = Dio(
      BaseOptions(
        baseUrl: 'https://example.test/public/api/mobile/user',
        headers: const {'Accept': 'application/json'},
      ),
    )..httpClientAdapter = adapter;
    isConnected = true;
  });

  tearDown(() {
    AppDatabase.instance.setDatabaseForTest(null);
    GeographyService.resetSyncStateForTest();
  });

  group('Master Data Chunk Sync, Resume, Parity & Auto Sync', () {
    test('resolves summary & master-data endpoints cleanly and requests default limit=5000', () async {
      adapter.dataset = _MasterAndCatalogAdapter._defaultDataset(duplicateRows: true);
      final geo = GeographyService(
        dio: dio,
        database: AppDatabase.instance,
        connectivityChecker: () async => isConnected,
      );

      expect(
        geo.resolveSummaryEndpointUrl(),
        'https://example.test/public/api/mobile/geography/master-data/summary',
      );
      expect(
        geo.resolveMasterDataEndpointUrl(),
        'https://example.test/public/api/mobile/geography/master-data',
      );

      final res = await geo.downloadMasterData();
      expect(res.success, isTrue);
      expect(res.verified, isTrue);
      expect(res.chunksCompleted, 5); // 1 chunk per entity when total <= 5000
      expect(adapter.paths.first, endsWith('/geography/master-data/summary'));
      expect(
        adapter.masterDataQueries.map((q) => q['entity']).toList(),
        equals(['states', 'districts', 'blocks', 'gram_panchayats', 'villages']),
      );
      expect(
        adapter.masterDataQueries.every((q) => q['after_id'] == '0' && q['limit'] == '5000'),
        isTrue,
      );

      // Go offline and verify entire cascade State -> District -> Block -> GP -> Village
      isConnected = false;
      final states = await geo.getStates();
      expect(states.map((s) => s.id).toList(), equals([36, 38]));
      expect((await geo.getDistricts(36)).map((d) => d.name).toList(), equals(['Patna']));
      expect((await geo.getBlocks(501)).map((b) => b.name).toList(), equals(['Phulwari']));
      expect((await geo.getGramPanchayats(7001)).map((g) => g.name).toList(), equals(['Rampur GP']));
      final villages = await geo.getVillages(8001);
      expect(villages.map((v) => v.name).toList(), equals(['Rampur Village']));
      expect(villages.first.pincode, '801505');

      // Local DB counts match summary counts 1:1
      expect(
        await geo.getLocalDatabaseCounts(),
        equals({
          'states': 2,
          'districts': 2,
          'blocks': 1,
          'gram_panchayats': 1,
          'villages': 1,
        }),
      );

      // Reconnect & repeat with extra district -> cleanly replaced without duplicates
      isConnected = true;
      adapter.dataset = _MasterAndCatalogAdapter._defaultDataset(includeExtraDistrict: true);
      final res2 = await geo.downloadMasterData();
      expect(res2.districtCount, 3);
      isConnected = false;
      expect(
        (await geo.getDistricts(36)).map((d) => d.name).toList(),
        equals(['Gaya', 'Patna']),
      );
    });

    test('dynamically downloads multi-chunk cursors across all 5 entities, emits progress, and verifies exact DB parity', () async {
      adapter.dataset = _MasterAndCatalogAdapter._defaultDataset(multiChunk: true);
      final geo = GeographyService(
        dio: dio,
        database: AppDatabase.instance,
        connectivityChecker: () async => isConnected,
        chunkSize: 2,
      );

      final snapshots = <MasterDataSyncProgress>[];
      void listener() => snapshots.add(GeographyService.syncProgress.value);
      GeographyService.syncProgress.addListener(listener);
      addTearDown(() => GeographyService.syncProgress.removeListener(listener));

      final res = await geo.downloadMasterData();

      // Dynamic chunk counts with chunkSize=2:
      // states(3)->2, districts(4)->2, blocks(3)->2, gram_panchayats(5)->3, villages(7)->4 => 13 chunks
      expect(res.success, isTrue);
      expect(res.verified, isTrue);
      expect(res.chunksCompleted, 13);
      expect(res.stateCount, 3);
      expect(res.districtCount, 4);
      expect(res.blockCount, 3);
      expect(res.gramPanchayatCount, 5);
      expect(res.villageCount, 7);
      expect(res.totalRecords, 22);

      // Verify exact cursor progression for villages (0 -> 9002 -> 9004 -> 9006)
      final villageQueries = adapter.masterDataQueries
          .where((q) => q['entity'] == 'villages')
          .map((q) => q['after_id'])
          .toList();
      expect(villageQueries, equals(['0', '9002', '9004', '9006']));

      // Verify progress updates reported entities, downloaded/total counts, and increasing progress
      expect(snapshots.any((p) => p.currentEntity == 'States'), isTrue);
      expect(snapshots.any((p) => p.currentEntity == 'Villages'), isTrue);
      expect(snapshots.any((p) => p.downloadedRecords == 22 && p.totalRecords == 22), isTrue);

      // Verify exact SQLite DB parity & offline hierarchical dropdowns
      expect(
        await geo.getLocalDatabaseCounts(),
        equals({
          'states': 3,
          'districts': 4,
          'blocks': 3,
          'gram_panchayats': 5,
          'villages': 7,
        }),
      );
      expect(fakeDb.tables['geo_sync_checkpoint'], isEmpty);

      isConnected = false;
      expect((await geo.getBlocks(101)).length, 2);
      expect((await geo.getGramPanchayats(1001)).length, 2);
      expect((await geo.getVillages(5001)).length, 2);
      expect((await geo.getVillagesByBlock(1002)).length, 2);
    });

    test('preserves valid local data on mid-sync failure and resumes cleanly from last committed chunk', () async {
      // Seed initial valid dataset
      adapter.dataset = _MasterAndCatalogAdapter._defaultDataset();
      final initialGeo = GeographyService(
        dio: dio,
        database: AppDatabase.instance,
        connectivityChecker: () async => isConnected,
      );
      await initialGeo.downloadMasterData();
      expect((await initialGeo.getStates()).length, 2);

      // Now upgrade server dataset to multi-chunk (22 rows), fail chunk 2 of villages (after_id=9002)
      adapter.dataset = _MasterAndCatalogAdapter._defaultDataset(multiChunk: true);
      adapter.masterDataQueries.clear();
      adapter.chunkOverrides['villages:9002'] = (
        status: 500,
        body: '<br /><b>Warning</b>: Temporary failure',
      );

      final geoChunked = GeographyService(
        dio: dio,
        database: AppDatabase.instance,
        connectivityChecker: () async => isConnected,
        chunkSize: 2,
      );

      await expectLater(
        geoChunked.downloadMasterData(),
        throwsA(isA<GeographyDownloadException>()),
      );

      // Live valid tables STILL intact with previous 2 states!
      isConnected = false;
      expect((await geoChunked.getStates()).length, 2);
      expect(
        await geoChunked.getLocalDatabaseCounts(),
        equals({
          'states': 2,
          'districts': 2,
          'blocks': 1,
          'gram_panchayats': 1,
          'villages': 1,
        }),
      );

      // Verify checkpoint persisted completed entities + villages after_id=9002
      final villageCheckpoint = fakeDb.tables['geo_sync_checkpoint']!
          .firstWhere((r) => r['entity'] == 'villages');
      expect(villageCheckpoint['next_after_id'], 9002);
      expect(villageCheckpoint['downloaded_count'], 2);
      expect(villageCheckpoint['completed'], 0);

      // Reconnect and allow villages:9002 to succeed -> auto-resume without re-downloading prior entities!
      adapter.chunkOverrides.clear();
      adapter.masterDataQueries.clear();
      isConnected = true;

      final resumed = await geoChunked.ensureMasterDataSynchronized();
      expect(resumed, isNotNull);
      expect(resumed!.success, isTrue);
      expect(resumed.stateCount, 3);
      expect(resumed.villageCount, 7);

      // Must only request remaining villages chunks (9002, 9004, 9006)
      expect(
        adapter.masterDataQueries.map((q) => '${q['entity']}:${q['after_id']}').toList(),
        equals(['villages:9002', 'villages:9004', 'villages:9006']),
      );
      expect(
        await geoChunked.getLocalDatabaseCounts(),
        equals({
          'states': 3,
          'districts': 4,
          'blocks': 3,
          'gram_panchayats': 5,
          'villages': 7,
        }),
      );
    });

    test('rejects mismatched staging count vs summary count and preserves valid live data', () async {
      adapter.dataset = _MasterAndCatalogAdapter._defaultDataset();
      final geo = GeographyService(
        dio: dio,
        database: AppDatabase.instance,
        connectivityChecker: () async => isConnected,
      );
      await geo.downloadMasterData();
      final prevSummary = await StorageService.getMasterDataDownloadSummary();

      // Summary claims 99 villages, server returns 1 with has_more=false
      adapter.summaryCountOverride = {
        'states': 2,
        'districts': 2,
        'blocks': 1,
        'gram_panchayats': 1,
        'villages': 99,
      };

      await expectLater(
        geo.downloadMasterData(forceRestart: true),
        throwsA(isA<GeographyDownloadException>()),
      );

      // Live DB and stored summary remain untouched!
      expect((await geo.getLocalDatabaseCounts())['villages'], 1);
      final currentSummary = await StorageService.getMasterDataDownloadSummary();
      expect(currentSummary?.villageCount, prevSummary?.villageCount);
    });

    test('HTML/PHP <br /> error, invalid JSON, 401 auth failure, and empty payload throw GeographyDownloadException and preserve valid cached data', () async {
      adapter.dataset = _MasterAndCatalogAdapter._defaultDataset();
      final geo = GeographyService(
        dio: dio,
        database: AppDatabase.instance,
        connectivityChecker: () async => isConnected,
      );

      await geo.downloadMasterData();
      expect(await geo.hasLocalMasterData(), isTrue);

      // 1. HTML / PHP warning response starting with <br />
      adapter
        ..statusCode = 200
        ..forcedRawBody = '<br /><b>Fatal error</b>: Uncaught PDOException in GeographyController.php';

      await expectLater(
        geo.downloadMasterData(forceRestart: true),
        throwsA(
          isA<GeographyDownloadException>()
              .having((e) => e.isHtmlError, 'isHtmlError', isTrue),
        ),
      );
      isConnected = false;
      expect((await geo.getStates()).length, 2);

      // 2. Corrupted/invalid JSON
      isConnected = true;
      adapter
        ..statusCode = 200
        ..forcedRawBody = '{broken json without closing';
      await expectLater(
        geo.downloadMasterData(forceRestart: true),
        throwsA(isA<GeographyDownloadException>()),
      );
      isConnected = false;
      expect((await geo.getStates()).length, 2);

      // 3. Authentication failure (401)
      isConnected = true;
      adapter
        ..statusCode = 401
        ..forcedRawBody = jsonEncode({'success': false, 'message': 'Unauthorized'});
      await expectLater(
        geo.downloadMasterData(forceRestart: true),
        throwsA(
          isA<GeographyDownloadException>()
              .having((e) => e.isAuthError, 'isAuthError', isTrue),
        ),
      );
      isConnected = false;
      expect((await geo.getStates()).length, 2);

      // 4. Empty summary response
      isConnected = true;
      adapter
        ..statusCode = 200
        ..forcedRawBody = jsonEncode({
          'success': true,
          'data': {
            'counts': {
              'states': 0,
              'districts': 0,
              'blocks': 0,
              'gram_panchayats': 0,
              'villages': 0,
            },
          },
        });
      await expectLater(
        geo.downloadMasterData(forceRestart: true),
        throwsA(isA<GeographyDownloadException>()),
      );
      isConnected = false;
      expect((await geo.getStates()).length, 2);
    });

    test('auto-sync skips redundant downloads when fresh, refreshes when stale, and deduplicates concurrent requests', () async {
      final gate = Completer<void>();
      adapter
        ..gate = gate
        ..dataset = _MasterAndCatalogAdapter._defaultDataset();

      final geo = GeographyService(
        dio: dio,
        database: AppDatabase.instance,
        connectivityChecker: () async => true,
      );

      // Fire two concurrent downloads -> single summary request while gated!
      final f1 = geo.downloadMasterData();
      final f2 = geo.downloadMasterData();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(adapter.requestCount, 1);
      gate.complete();
      adapter.gate = null;
      await Future.wait([f1, f2]);

      // ensureMasterDataSynchronized checks summary counts; skip chunk download when counts match and interval fresh!
      adapter.masterDataQueries.clear();
      await geo.ensureMasterDataSynchronized(
        minRefreshInterval: const Duration(hours: 6),
      );
      expect(adapter.masterDataQueries, isEmpty);

      // Force triggers full chunk sync
      await geo.ensureMasterDataSynchronized(force: true);
      expect(adapter.masterDataQueries.length, 5);
    });

    testWidgets('SettingsScreen renders live chunk sync entity, counts, percentage, and chunk counter', (tester) async {
      final loc = AppLocalizations(const Locale('en'));
      await loc.load();

      await tester.pumpWidget(
        ChangeNotifierProvider(
          create: (_) => LanguageProvider(),
          child: MaterialApp(
            locale: const Locale('en'),
            supportedLocales: const [Locale('en')],
            localizationsDelegates: [
              _PreloadedLocalizationsDelegate(loc),
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            home: const SettingsScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Emit active chunk sync progress
      GeographyService.syncProgress.value = const MasterDataSyncProgress(
        isDownloading: true,
        progress: 0.45,
        stage: 'Downloading Villages',
        currentEntity: 'Villages',
        currentEntityKey: 'villages',
        downloadedRecords: 45000,
        totalRecords: 100000,
        chunksCompleted: 12,
      );
      await tester.pump();

      expect(find.textContaining('Villages'), findsWidgets);
      expect(find.textContaining('45000/100000'), findsWidgets);
      expect(find.textContaining('45%'), findsWidgets);
      expect(find.textContaining('Chunks: 12'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);

      // Complete sync -> hides progress bar and displays verified counts
      GeographyService.syncProgress.value = MasterDataSyncProgress(
        isDownloading: false,
        progress: 1.0,
        stage: 'Master data downloaded successfully',
        lastResult: MasterDataDownloadResult(
          success: true,
          message: 'Done',
          stateCount: 36,
          districtCount: 750,
          blockCount: 6500,
          gramPanchayatCount: 250000,
          villageCount: 650000,
          chunksCompleted: 190,
          downloadedAt: DateTime(2026, 12, 4, 10, 0),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(LinearProgressIndicator), findsNothing);
    });
  });

  group('Scheme Catalog Sync & Model 1 Offline Parity', () {
    test('catalog sync stores complete schema atomically and retains valid catalog when sync fails', () async {
      final catalogPayload = {
        'success': true,
        'data': {
          'catalog_version': 'v_2026_12_03',
          'schemes': [
            {
              'id': 901,
              'scheme_code': 'JK-TEST-901',
              'name': 'Domicile Senior Cash',
              'scheme_level': 'State',
              'state_id': 36,
              'priority_id': 2,
              'rules': [
                {
                  'rule_group': 1,
                  'attribute_key': 'state_id',
                  'operator': 'eq',
                  'value1': '36',
                  'is_mandatory': true,
                },
                {
                  'rule_group': 1,
                  'attribute_key': 'age',
                  'operator': 'gte',
                  'value1': '60',
                  'is_mandatory': true,
                },
                {
                  'rule_group': 1,
                  'attribute_key': 'has_aadhaar',
                  'operator': 'eq',
                  'value1': '1',
                  'is_mandatory': true,
                },
              ],
              'documents': [
                {'document_type_id': 1, 'document_name': 'Aadhaar Card', 'is_mandatory': true},
              ],
            },
          ],
          'attributes': [
            {'attribute_key': 'state_id', 'label': 'Permanent State', 'data_type': 'int', 'source': 'beneficiary'},
            {'attribute_key': 'age', 'label': 'Age', 'data_type': 'int', 'source': 'beneficiary'},
            {'attribute_key': 'has_aadhaar', 'label': 'Aadhaar Card', 'data_type': 'bool', 'group_label': 'Documents', 'source': 'beneficiary'},
            {'attribute_key': 'social_category', 'label': 'Social Category', 'data_type': 'enum', 'lookup_key': 'social_category', 'source': 'beneficiary'},
          ],
          'lookup_values': {
            'social_category': [
              {'code': 'GEN', 'label': 'General', 'numeric_value': 1},
              {'code': 'OBC', 'label': 'OBC', 'numeric_value': 2},
              {'code': 'SC', 'label': 'SC', 'numeric_value': 3},
            ],
          },
          'sync_metadata': {'total_schemes': 1, 'total_rules': 3},
        },
      };

      adapter.perPath['/public/api/mobile/user/schemes/sync'] = (
        status: 200,
        body: jsonEncode(catalogPayload),
      );

      final syncService = SchemeCatalogSyncService(
        dio: dio,
        appDatabase: AppDatabase.instance,
      );
      final synced = await syncService.syncCatalog();
      expect(synced.version, 'v_2026_12_03');
      expect(synced.isSynchronizedFromServer, isTrue);
      expect(synced.schemes.length, 1);
      expect(synced.totalRules, 3);
      expect((synced.schemes.first['rules'] as List).length, 3);
      expect((synced.schemes.first['documents'] as List).length, 1);
      expect(synced.attributes.length, 4);
      expect((synced.lookups['social_category'] as List).length, 3);

      // HTML error on subsequent sync keeps valid active catalog intact!
      adapter.perPath['/public/api/mobile/user/schemes/sync'] = (
        status: 500,
        body: '<br />Database error',
      );
      final retained = await syncService.syncCatalog();
      expect(retained.version, 'v_2026_12_03');
      expect(retained.schemes.length, 1);
    });

    test('OfflineEligibilityEngine enforces Two-Tier Model 1, AND/OR groups, ordinal lookups, 5 residence modes, child rules & exact sort order', () {
      final schemes = [
        // 1. State domicile (36), requires age >= 60, Priority 2, requires doc_aadhaar
        {
          'id': 101,
          'scheme_code': 'SCH-101',
          'name': 'Bihar Senior Benefit',
          'scheme_level': 'State',
          'state_id': 36,
          'priority_id': 2,
          'rules': [
            {'rule_group': 1, 'attribute_key': 'state_id', 'operator': 'eq', 'value1': '36', 'is_mandatory': true},
            {'rule_group': 1, 'attribute_key': 'age', 'operator': 'gte', 'value1': '60', 'is_mandatory': true},
            {'rule_group': 1, 'attribute_key': 'has_aadhaar', 'operator': 'eq', 'value1': '1', 'is_mandatory': true},
          ],
        },
        // 2. Current state accepted (38), Priority 1, ordinal lookup >= OBC
        {
          'id': 102,
          'scheme_code': 'SCH-102',
          'name': 'UP Current Residence Aid',
          'scheme_level': 'State',
          'state_id': 38,
          'priority_id': 1,
          'rules': [
            {'rule_group': 1, 'attribute_key': 'current_state_id', 'operator': 'eq', 'value1': '38', 'is_mandatory': true},
            {'rule_group': 1, 'attribute_key': 'social_category', 'operator': 'gte', 'value1': 'OBC', 'is_mandatory': false},
          ],
        },
        // 3. Either state OR-groups (permanent 20 OR current 38) + missing doc test
        {
          'id': 103,
          'scheme_code': 'SCH-103',
          'name': 'Either Residence Housing',
          'scheme_level': 'State',
          'applicable_states': [20, 38],
          'priority_id': 3,
          'rules': [
            {'rule_group': 1, 'attribute_key': 'state_id', 'operator': 'eq', 'value1': '20', 'is_mandatory': true},
            {'rule_group': 1, 'attribute_key': 'doc_income', 'operator': 'eq', 'value1': 'Yes', 'is_mandatory': true},
            {'rule_group': 2, 'attribute_key': 'current_state_id', 'operator': 'eq', 'value1': '38', 'is_mandatory': true},
            {'rule_group': 2, 'attribute_key': 'doc_income', 'operator': 'eq', 'value1': 'Yes', 'is_mandatory': true},
          ],
        },
        // 4. Child-specific National scheme (girl child age < 18)
        {
          'id': 104,
          'scheme_code': 'SCH-104',
          'name': 'National Girl Scholarship',
          'scheme_level': 'National',
          'evaluation_scope': 'member',
          'priority_id': 1,
          'rules': [
            {'rule_group': 1, 'attribute_key': 'child_gender', 'operator': 'eq', 'value1': 'Female', 'is_mandatory': true, 'rule_scope': 'member'},
            {'rule_group': 1, 'attribute_key': 'child_age', 'operator': 'lt', 'value1': '18', 'is_mandatory': true, 'rule_scope': 'member'},
            {'rule_group': 1, 'attribute_key': 'child_is_student', 'operator': 'eq', 'value1': '1', 'is_mandatory': true, 'rule_scope': 'member'},
          ],
        },
        // 5. Explicit empty rules from synced catalog -> MUST stay Needs Verification, not fall back to bundled!
        {
          'id': 8,
          'scheme_code': 'JK-SCH-0008',
          'name': 'Synced Empty Rules Scheme',
          'scheme_level': 'National',
          'rules': <Map<String, dynamic>>[],
        },
      ];

      final engine = OfflineEligibilityEngine(
        customSchemes: schemes,
        customLookups: const {
          'social_category': [
            {'code': 'GEN', 'label': 'General', 'numeric_value': 1},
            {'code': 'OBC', 'label': 'OBC', 'numeric_value': 2},
            {'code': 'SC', 'label': 'SC', 'numeric_value': 3},
          ],
        },
      );

      // Beneficiary: Permanent Bihar (36), Current UP (38), Age 65, SC, Aadhaar Yes, Income Cert No, 1 girl student age 12
      final result = engine.evaluateBeneficiary({
        'id': 50,
        'name': 'Meera',
        'state_id': 36,
        'current_state_id': 38,
        'age': 65,
        'social_category': 'SC',
        'has_aadhaar': 'Yes',
        'doc_income': 'No',
        'members': [
          {'id': 11, 'name': 'Ananya', 'relation': 'Daughter', 'gender': 'Female', 'age': 12, 'is_student': 1},
        ],
      });

      // Eligible: SCH-102 (Priority 1), SCH-104 (Priority 1, child Ananya), SCH-101 (Priority 2)
      expect(
        result.eligibleSchemes.map((s) => s.schemeCode).toList(),
        equals(['SCH-102', 'SCH-104', 'SCH-101']),
      );
      expect(result.eligibleSchemes.every((s) => s.matchPercent == 100.0), isTrue);

      // Potentially Eligible: SCH-103 via Group 2 (current_state_id 38), missing Income Certificate (100%)
      expect(result.potentiallyEligibleSchemes.map((s) => s.schemeCode).toList(), equals(['SCH-103']));
      expect(result.potentiallyEligibleSchemes.first.matchPercent, 100.0);

      // Needs Verification: JK-SCH-0008 (synced empty rules did NOT fall back to bundled!)
      expect(result.summary['verify_count'], 1);

      // Qualification fail (age 30 < 60 on SCH-101) -> Not Eligible (0%), never Potential
      final failRes = engine.evaluateBeneficiary({
        'id': 51,
        'state_id': 36,
        'current_state_id': 38,
        'age': 30,
        'social_category': 'GEN',
        'has_aadhaar': 'Yes',
        'has_children': 'No',
      });
      expect(failRes.eligibleSchemes, isEmpty);
      expect(failRes.summary['not_eligible_count'], greaterThanOrEqualTo(2));

      // Missing age on SCH-101 -> Needs Verification (0%)
      final unknownRes = engine.evaluateScheme(
        {'state_id': 36, 'has_aadhaar': 'Yes'},
        101,
        const [
          SchemeRuleData(
            schemeId: 101,
            ruleGroup: 1,
            attributeKey: 'age',
            operator: 'gte',
            value1: '60',
            isMandatory: true,
          ),
          SchemeRuleData(
            schemeId: 101,
            ruleGroup: 1,
            attributeKey: 'has_aadhaar',
            operator: 'eq',
            value1: '1',
            isMandatory: true,
          ),
        ],
      );
      expect(unknownRes['eligibility_status'], OfflineEligibilityEngine.verify);
      expect(unknownRes['match_percent'], 0.0);

      // same_as_permanent_address copies state_id -> current_state_id & residence_state_id
      final sameResProfile = engine.buildProfile({
        'state_id': 38,
        'same_as_permanent_address': 1,
      });
      expect(sameResProfile['current_state_id'], 38);
      expect(sameResProfile['permanent_state_id'], 38);
      expect(sameResProfile['residence_state_id'], contains(38));
    });
  });
}
