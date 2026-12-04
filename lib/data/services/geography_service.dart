import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import '../../core/config/app_config.dart';
import '../local/app_database.dart';
import '../models/location_model.dart';
import '../models/master_data_download_result.dart';
import 'api_service.dart';
import 'connectivity_sync_service.dart';
import 'storage_service.dart';

class GeographyDownloadException implements Exception {
  final String message;
  final String endpoint;
  final int? statusCode;
  final bool isAuthError;
  final bool isNetworkError;
  final bool isHtmlError;

  const GeographyDownloadException(
    this.message, {
    required this.endpoint,
    this.statusCode,
    this.isAuthError = false,
    this.isNetworkError = false,
    this.isHtmlError = false,
  });

  @override
  String toString() => message;
}

class MasterDataSyncProgress {
  final bool isDownloading;
  final double progress;
  final String? currentEntity;
  final String? currentEntityKey;
  final int downloadedRecords;
  final int totalRecords;
  final int chunksCompleted;
  final String? stage;
  final MasterDataDownloadResult? lastResult;
  final String? lastError;

  const MasterDataSyncProgress({
    required this.isDownloading,
    required this.progress,
    this.currentEntity,
    this.currentEntityKey,
    this.downloadedRecords = 0,
    this.totalRecords = 0,
    this.chunksCompleted = 0,
    this.stage,
    this.lastResult,
    this.lastError,
  });

  const MasterDataSyncProgress.idle({
    MasterDataDownloadResult? lastResult,
    String? lastError,
  }) : this(
          isDownloading: false,
          progress: 0.0,
          currentEntity: null,
          currentEntityKey: null,
          downloadedRecords: 0,
          totalRecords: 0,
          chunksCompleted: 0,
          stage: null,
          lastResult: lastResult,
          lastError: lastError,
        );
}

class ResolvedAddressGeography {
  final String? stateName;
  final String? districtName;
  final String? blockName;
  final String? gramPanchayatName;
  final String? villageName;
  final bool hasLocalMasterData;

  const ResolvedAddressGeography({
    this.stateName,
    this.districtName,
    this.blockName,
    this.gramPanchayatName,
    this.villageName,
    this.hasLocalMasterData = false,
  });
}

class GeographyService {
  static const List<String> masterEntities = [
    'states',
    'districts',
    'blocks',
    'gram_panchayats',
    'villages',
  ];

  static const Map<String, String> entityDisplayNames = {
    'states': 'States',
    'districts': 'Districts',
    'blocks': 'Blocks',
    'gram_panchayats': 'Gram Panchayats',
    'villages': 'Villages',
  };

  static const Map<String, String> _liveTables = {
    'states': 'geo_states',
    'districts': 'geo_districts',
    'blocks': 'geo_blocks',
    'gram_panchayats': 'geo_gram_panchayats',
    'villages': 'geo_villages',
  };

  static const Map<String, String> _stagingTables = {
    'states': 'geo_states_staging',
    'districts': 'geo_districts_staging',
    'blocks': 'geo_blocks_staging',
    'gram_panchayats': 'geo_gram_panchayats_staging',
    'villages': 'geo_villages_staging',
  };

  static const int defaultChunkSize = 5000;
  static const int maxRetriesPerChunk = 2;

  final Dio _dio;
  final AppDatabase _database;
  final Future<bool> Function()? _connectivityChecker;
  final int _chunkSize;

  GeographyService({
    Dio? dio,
    AppDatabase? database,
    Future<bool> Function()? connectivityChecker,
    int chunkSize = defaultChunkSize,
  })  : _dio = dio ?? ApiService().dio,
        _database = database ?? AppDatabase.instance,
        _connectivityChecker = connectivityChecker,
        _chunkSize = chunkSize > 0 ? chunkSize : defaultChunkSize;

  static Future<MasterDataDownloadResult>? _inFlightDownload;

  static final ValueNotifier<MasterDataSyncProgress> syncProgress =
      ValueNotifier<MasterDataSyncProgress>(
    const MasterDataSyncProgress.idle(),
  );

  static bool get isDownloadingGlobal => _inFlightDownload != null;

  @visibleForTesting
  static void resetSyncStateForTest() {
    _inFlightDownload = null;
    syncProgress.value = const MasterDataSyncProgress.idle();
  }

  String _resolveGeographyBase() {
    final base = _dio.options.baseUrl.replaceAll(RegExp(r'/+$'), '');
    if (base.endsWith('/api/mobile/user')) {
      return '${base.substring(0, base.length - '/user'.length)}/geography';
    }
    if (base.endsWith('/api/mobile')) {
      return '$base/geography';
    }
    final configBase = AppConfig.baseUrl.replaceAll(RegExp(r'/+$'), '');
    return '$configBase/geography';
  }

  String resolveSummaryEndpointUrl() => '${_resolveGeographyBase()}/master-data/summary';

  String resolveMasterDataEndpointUrl() => '${_resolveGeographyBase()}/master-data';

  Future<bool> _isConnected() async {
    if (_connectivityChecker != null) {
      return _connectivityChecker();
    }
    try {
      return await ConnectivitySyncService.instance.isConnected();
    } catch (_) {
      return false;
    }
  }

  static String _sanitizeForLog(String raw) {
    var sanitized = raw
        .replaceAll(RegExp(r'<[^>]*>'), ' ')
        .replaceAll(
          RegExp(r'(Bearer\s+)[A-Za-z0-9\-._~+/]+=*', caseSensitive: false),
          r'$1[REDACTED]',
        )
        .replaceAll(
          RegExp(
            r'("?(?:password|token|access_token|refresh_token|authorization)"?\s*[:=]\s*)"?[^",\s}]+"?',
            caseSensitive: false,
          ),
          r'$1[REDACTED]',
        )
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (sanitized.length > 220) {
      sanitized = '${sanitized.substring(0, 220)}...';
    }
    return sanitized;
  }

  /// Safely decodes an API response without ever passing HTML/PHP error
  /// markup directly to `jsonDecode()`. Logs endpoint, HTTP status, and a
  /// sanitized preview without exposing tokens or credentials.
  static dynamic decodeJsonSafely(
    dynamic rawBody, {
    required String endpoint,
    int? statusCode,
  }) {
    if (rawBody is Map || rawBody is List) {
      return rawBody;
    }

    if (rawBody is! String) {
      debugPrint(
        '[GeographyService] Unexpected response type=${rawBody.runtimeType} '
        'endpoint=$endpoint status=${statusCode ?? 'unknown'}',
      );
      throw GeographyDownloadException(
        'Invalid response format from server.',
        endpoint: endpoint,
        statusCode: statusCode,
      );
    }

    final trimmed = rawBody.trim();
    if (trimmed.isEmpty) {
      debugPrint(
        '[GeographyService] Empty response | endpoint=$endpoint | status=${statusCode ?? 'unknown'}',
      );
      throw GeographyDownloadException(
        'Server returned an empty response.',
        endpoint: endpoint,
        statusCode: statusCode,
      );
    }

    final lower = trimmed.toLowerCase();
    final looksLikeHtml = trimmed.startsWith('<') ||
        lower.startsWith('<!doctype') ||
        lower.contains('<html') ||
        lower.contains('<br') ||
        lower.contains('<b>fatal error') ||
        lower.contains('<b>warning') ||
        lower.contains('<b>notice');

    if (looksLikeHtml) {
      final snippet = _sanitizeForLog(trimmed);
      debugPrint(
        '[GeographyService] Non-JSON HTML/PHP response | endpoint=$endpoint | '
        'status=${statusCode ?? 'unknown'} | details=$snippet',
      );
      throw GeographyDownloadException(
        'Server returned an HTML/server error response instead of valid JSON (HTTP ${statusCode ?? 'unknown'}). Please check server health or try again.',
        endpoint: endpoint,
        statusCode: statusCode,
        isHtmlError: true,
      );
    }

    try {
      return jsonDecode(trimmed);
    } on FormatException {
      final snippet = _sanitizeForLog(trimmed);
      debugPrint(
        '[GeographyService] JSON parse failed | endpoint=$endpoint | '
        'status=${statusCode ?? 'unknown'} | details=$snippet',
      );
      throw GeographyDownloadException(
        'Server returned invalid JSON data (HTTP ${statusCode ?? 'unknown'}).',
        endpoint: endpoint,
        statusCode: statusCode,
      );
    }
  }

  List<LocationModel> _deduplicateLocations(List<LocationModel> input) {
    final seen = <int>{};
    final result = <LocationModel>[];
    for (final item in input) {
      if (seen.add(item.id)) {
        result.add(item);
      }
    }
    return result;
  }

  Future<bool> _hasRelationalMasterData() async {
    try {
      final db = await _database.database;
      final rows = await db.query('geo_states', columns: ['id'], limit: 1);
      return rows.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  Future<bool> _hasPendingResumeCheckpoint() async {
    try {
      final db = await _database.database;
      final rows = await db.query(
        'geo_sync_checkpoint',
        where: 'completed = 0',
        limit: 1,
      );
      return rows.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  Future<int> _tableCount(DatabaseExecutor db, String table) async {
    final rows = await db.rawQuery('SELECT COUNT(*) AS cnt FROM $table');
    if (rows.isEmpty) {
      final list = await db.query(table, columns: ['id']);
      return list.length;
    }
    final raw = rows.first['cnt'] ?? rows.first.values.first;
    return (raw as num?)?.toInt() ?? int.tryParse(raw?.toString() ?? '') ?? 0;
  }

  /// Returns live relational SQLite row counts for all 5 geography entities.
  Future<Map<String, int>> getLocalDatabaseCounts() async {
    final result = <String, int>{};
    final db = await _database.database;
    for (final entity in masterEntities) {
      result[entity] = await _tableCount(db, _liveTables[entity]!);
    }
    return result;
  }

  /// Checks if usable offline geography master data exists locally.
  Future<bool> hasLocalMasterData() async {
    if (await _hasRelationalMasterData()) {
      return true;
    }
    try {
      final db = await _database.database;
      final rows = await db.query(
        'geography_cache',
        columns: ['data'],
        where: 'cache_key IN (?, ?)',
        whereArgs: ['/geography/states', '/geography/master-data'],
        limit: 2,
      );
      for (final r in rows) {
        final raw = r['data']?.toString() ?? '';
        if (raw.isEmpty) continue;
        final decoded = jsonDecode(raw);
        if (decoded is List && decoded.isNotEmpty) return true;
        if (decoded is Map &&
            decoded['states'] is List &&
            (decoded['states'] as List).isNotEmpty) {
          return true;
        }
      }
    } catch (_) {}
    return false;
  }

  /// Automatically initiates chunked master data synchronization when local data
  /// is missing, an interrupted checkpoint is waiting to resume, or cached data
  /// is stale/out-of-sync with backend summary counts.
  Future<MasterDataDownloadResult?> ensureMasterDataSynchronized({
    bool force = false,
    Duration minRefreshInterval = const Duration(hours: 6),
  }) async {
    final existingSummary = await StorageService.getMasterDataDownloadSummary();
    final hasLocal = await hasLocalMasterData();
    final hasPendingResume = await _hasPendingResumeCheckpoint();
    final isOnline = await _isConnected();

    if (!isOnline) {
      return existingSummary;
    }

    if (!force &&
        hasLocal &&
        !hasPendingResume &&
        existingSummary != null &&
        existingSummary.success &&
        existingSummary.verified) {
      final age = DateTime.now().difference(existingSummary.downloadedAt);
      if (age < minRefreshInterval) {
        return existingSummary;
      }
    }

    try {
      return await downloadMasterData();
    } catch (e) {
      debugPrint('Background master data synchronization skipped/failed: $e');
      return existingSummary;
    }
  }

  /// Runs complete summary-driven, cursor-paginated chunk synchronization across
  /// all 5 geography entities (`states`, `districts`, `blocks`, `gram_panchayats`,
  /// `villages`).
  /// - Prevents simultaneous duplicate downloads via single-flight lock.
  /// - Preserves live local master data in `geo_*` until every entity finishes
  ///   with `has_more = false` and staging counts match summary counts.
  /// - Commits each chunk + checkpoint atomically so failures can safely resume.
  Future<MasterDataDownloadResult> downloadMasterData({
    bool forceRestart = false,
  }) async {
    if (_inFlightDownload != null) {
      return _inFlightDownload!;
    }

    final future = _performChunkedMasterDataSync(forceRestart: forceRestart);
    _inFlightDownload = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlightDownload, future)) {
        _inFlightDownload = null;
      }
    }
  }

  void _emitProgress({
    required bool isDownloading,
    required double progress,
    String? currentEntity,
    String? currentEntityKey,
    int downloadedRecords = 0,
    int totalRecords = 0,
    int chunksCompleted = 0,
    String? stage,
    MasterDataDownloadResult? lastResult,
    String? lastError,
  }) {
    syncProgress.value = MasterDataSyncProgress(
      isDownloading: isDownloading,
      progress: progress.clamp(0.0, 1.0),
      currentEntity: currentEntity,
      currentEntityKey: currentEntityKey,
      downloadedRecords: downloadedRecords,
      totalRecords: totalRecords,
      chunksCompleted: chunksCompleted,
      stage: stage,
      lastResult: lastResult ?? syncProgress.value.lastResult,
      lastError: lastError,
    );
  }

  Future<Map<String, int>> _fetchSummaryCounts() async {
    final summaryUrl = resolveSummaryEndpointUrl();
    final Response response = await _getWithRetry(summaryUrl);

    final dynamic rawBody = decodeJsonSafely(
      response.data,
      endpoint: summaryUrl,
      statusCode: response.statusCode,
    );

    if (rawBody is! Map) {
      throw GeographyDownloadException(
        'Invalid master data summary format from server.',
        endpoint: summaryUrl,
        statusCode: response.statusCode,
      );
    }

    final body = Map<String, dynamic>.from(rawBody);
    if (body['success'] != true || body['data'] is! Map) {
      final msg = body['message']?.toString().trim();
      throw GeographyDownloadException(
        (msg != null && msg.isNotEmpty)
            ? msg
            : 'Failed to fetch master data summary.',
        endpoint: summaryUrl,
        statusCode: response.statusCode,
      );
    }

    final data = Map<String, dynamic>.from(body['data'] as Map);
    final rawCounts = data['counts'];
    if (rawCounts is! Map) {
      throw GeographyDownloadException(
        'Summary response missing active entity counts.',
        endpoint: summaryUrl,
        statusCode: response.statusCode,
      );
    }

    final counts = <String, int>{};
    for (final entity in masterEntities) {
      final val = int.tryParse(rawCounts[entity]?.toString() ?? '0') ?? 0;
      counts[entity] = val < 0 ? 0 : val;
    }

    if ((counts['states'] ?? 0) <= 0) {
      throw GeographyDownloadException(
        'Server summary reported empty states list. Previous offline data was preserved.',
        endpoint: summaryUrl,
        statusCode: response.statusCode,
      );
    }

    return counts;
  }

  Future<Response> _getWithRetry(
    String url, {
    Map<String, dynamic>? queryParameters,
  }) async {
    int attempt = 0;
    while (true) {
      try {
        return await _dio.get(
          url,
          queryParameters: queryParameters,
          options: Options(
            responseType: ResponseType.plain,
            headers: const {'Accept': 'application/json'},
          ),
        );
      } on DioException catch (e) {
        final mapped = _mapDioException(e, url);
        final status = mapped.statusCode;
        final isRetryable = mapped.isNetworkError || (status != null && status >= 500);
        if (!isRetryable || attempt >= maxRetriesPerChunk) {
          throw mapped;
        }
        attempt++;
        await Future<void>.delayed(Duration(milliseconds: 250 * attempt));
      }
    }
  }

  Future<MasterDataDownloadResult> _performChunkedMasterDataSync({
    bool forceRestart = false,
  }) async {
    final summaryUrl = resolveSummaryEndpointUrl();
    final masterDataUrl = resolveMasterDataEndpointUrl();

    _emitProgress(
      isDownloading: true,
      progress: 0.0,
      stage: 'Checking master data summary...',
    );

    try {
      final summaryCounts = await _fetchSummaryCounts();
      final totalExpected = summaryCounts.values.fold<int>(0, (a, b) => a + b);

      final db = await _database.database;
      final nowIso = DateTime.now().toUtc().toIso8601String();

      // Determine if an interrupted staging checkpoint matches current server counts
      final existingCheckpoints = await db.query('geo_sync_checkpoint');
      final cpByEntity = <String, Map<String, Object?>>{
        for (final row in existingCheckpoints)
          if (row['entity'] != null) row['entity'].toString(): row,
      };

      bool canResume = !forceRestart && cpByEntity.length == masterEntities.length;
      if (canResume) {
        bool anyIncomplete = false;
        for (final entity in masterEntities) {
          final cp = cpByEntity[entity];
          final expected = (cp?['expected_count'] as num?)?.toInt() ?? -1;
          final completed = (cp?['completed'] as num?)?.toInt() ?? 0;
          if (expected != summaryCounts[entity]) {
            canResume = false;
            break;
          }
          if (completed == 0) {
            anyIncomplete = true;
          }
        }
        if (!anyIncomplete) {
          canResume = false;
        }
      }

      if (!canResume) {
        await db.transaction((txn) async {
          for (final entity in masterEntities) {
            await txn.delete(_stagingTables[entity]!);
          }
          await txn.delete('geo_sync_checkpoint');
          final summaryJson = jsonEncode(summaryCounts);
          for (final entity in masterEntities) {
            final expected = summaryCounts[entity] ?? 0;
            await txn.insert(
              'geo_sync_checkpoint',
              {
                'entity': entity,
                'next_after_id': 0,
                'downloaded_count': 0,
                'expected_count': expected,
                'chunks_completed': 0,
                'has_more': expected > 0 ? 1 : 0,
                'completed': expected == 0 ? 1 : 0,
                'summary_json': summaryJson,
                'updated_at': nowIso,
              },
              conflictAlgorithm: ConflictAlgorithm.replace,
            );
          }
        });
      }

      // Compute initial progress counts from committed staging tables
      final Map<String, int> entityDownloaded = {};
      final Map<String, int> entityChunks = {};
      final Map<String, int> entityNextAfterId = {};
      final Map<String, bool> entityCompleted = {};

      final refreshedCheckpoints = await db.query('geo_sync_checkpoint');
      for (final row in refreshedCheckpoints) {
        final entity = row['entity']?.toString() ?? '';
        if (!_stagingTables.containsKey(entity)) continue;
        final stagingCount = await _tableCount(db, _stagingTables[entity]!);
        entityDownloaded[entity] = stagingCount;
        entityChunks[entity] = (row['chunks_completed'] as num?)?.toInt() ?? 0;
        entityNextAfterId[entity] = (row['next_after_id'] as num?)?.toInt() ?? 0;
        entityCompleted[entity] = ((row['completed'] as num?)?.toInt() ?? 0) == 1;
      }

      int totalDownloadedNow() =>
          entityDownloaded.values.fold<int>(0, (a, b) => a + b);
      int totalChunksNow() =>
          entityChunks.values.fold<int>(0, (a, b) => a + b);

      // Download remaining chunks entity-by-entity using dynamic cursor pagination
      for (final entity in masterEntities) {
        final expected = summaryCounts[entity] ?? 0;
        final label = entityDisplayNames[entity] ?? entity;

        if (entityCompleted[entity] == true || expected == 0) {
          if (expected == 0 && entityCompleted[entity] != true) {
            await db.update(
              'geo_sync_checkpoint',
              {
                'has_more': 0,
                'completed': 1,
                'updated_at': DateTime.now().toUtc().toIso8601String(),
              },
              where: 'entity = ?',
              whereArgs: [entity],
            );
          }
          continue;
        }

        int afterId = entityNextAfterId[entity] ?? 0;
        bool hasMore = true;

        while (hasMore) {
          final currentDownloaded = totalDownloadedNow();
          final pct = totalExpected > 0
              ? (currentDownloaded / totalExpected).clamp(0.0, 0.99)
              : 0.0;

          _emitProgress(
            isDownloading: true,
            progress: pct,
            currentEntity: label,
            currentEntityKey: entity,
            downloadedRecords: currentDownloaded,
            totalRecords: totalExpected,
            chunksCompleted: totalChunksNow(),
            stage: 'Downloading $label ($currentDownloaded / $totalExpected)...',
          );

          final response = await _getWithRetry(
            masterDataUrl,
            queryParameters: {
              'entity': entity,
              'after_id': afterId,
              'limit': _chunkSize,
            },
          );

          final dynamic rawBody = decodeJsonSafely(
            response.data,
            endpoint: '$masterDataUrl?entity=$entity&after_id=$afterId&limit=$_chunkSize',
            statusCode: response.statusCode,
          );

          if (rawBody is! Map) {
            throw GeographyDownloadException(
              'Invalid chunk response format for $label.',
              endpoint: masterDataUrl,
              statusCode: response.statusCode,
            );
          }

          final body = Map<String, dynamic>.from(rawBody);
          if (body['success'] != true || body['data'] is! Map) {
            throw GeographyDownloadException(
              body['message']?.toString() ?? 'Failed to download $label chunk.',
              endpoint: masterDataUrl,
              statusCode: response.statusCode,
            );
          }

          final data = Map<String, dynamic>.from(body['data'] as Map);
          final rawItems = data['items'];
          final rawPagination = data['pagination'];

          if (rawItems is! List || rawPagination is! Map) {
            throw GeographyDownloadException(
              'Invalid chunk payload structure for $label.',
              endpoint: masterDataUrl,
              statusCode: response.statusCode,
            );
          }

          final pagination = Map<String, dynamic>.from(rawPagination);
          hasMore = pagination['has_more'] == true;
          int? nextAfterId = int.tryParse(
            pagination['next_after_id']?.toString() ?? '',
          );

          // Deduplicate and normalize rows in this chunk
          final dedupChunkRows = <int, Map<String, Object?>>{};
          int maxIdInChunk = afterId;
          for (final raw in rawItems) {
            if (raw is! Map) continue;
            final m = Map<String, dynamic>.from(raw);
            final id = int.tryParse(m['id']?.toString() ?? '');
            if (id == null || id <= 0) continue;
            if (id > maxIdInChunk) maxIdInChunk = id;

            final normalized = _normalizeStagingRow(entity, id, m);
            if (normalized != null) {
              dedupChunkRows[id] = normalized;
            }
          }

          nextAfterId ??= maxIdInChunk;

          if (hasMore && dedupChunkRows.isEmpty) {
            throw GeographyDownloadException(
              'Server pagination stalled for $label: empty chunk with has_more=true.',
              endpoint: masterDataUrl,
              statusCode: response.statusCode,
            );
          }

          if (hasMore && nextAfterId <= afterId) {
            if (maxIdInChunk > afterId) {
              nextAfterId = maxIdInChunk;
            } else {
              throw GeographyDownloadException(
                'Invalid cursor progression for $label (after_id=$afterId, next_after_id=$nextAfterId).',
                endpoint: masterDataUrl,
                statusCode: response.statusCode,
              );
            }
          }

          // Commit this chunk + checkpoint atomically so failures resume cleanly
          final stagingTable = _stagingTables[entity]!;
          final newChunkCount = (entityChunks[entity] ?? 0) + 1;
          final chunkTs = DateTime.now().toUtc().toIso8601String();

          int updatedStagingCount = 0;
          await db.transaction((txn) async {
            final batch = txn.batch();
            for (final row in dedupChunkRows.values) {
              batch.insert(
                stagingTable,
                row,
                conflictAlgorithm: ConflictAlgorithm.replace,
              );
            }
            await batch.commit(noResult: true);

            updatedStagingCount = await _tableCount(txn, stagingTable);

            await txn.update(
              'geo_sync_checkpoint',
              {
                'next_after_id': nextAfterId,
                'downloaded_count': updatedStagingCount,
                'chunks_completed': newChunkCount,
                'has_more': hasMore ? 1 : 0,
                'completed': hasMore ? 0 : 1,
                'updated_at': chunkTs,
              },
              where: 'entity = ?',
              whereArgs: [entity],
            );
          });

          entityDownloaded[entity] = updatedStagingCount;
          entityChunks[entity] = newChunkCount;
          entityNextAfterId[entity] = nextAfterId;
          entityCompleted[entity] = !hasMore;
          afterId = nextAfterId;

          final updatedTotalDownloaded = totalDownloadedNow();
          final updatedPct = totalExpected > 0
              ? (updatedTotalDownloaded / totalExpected).clamp(0.0, 0.99)
              : 0.99;

          _emitProgress(
            isDownloading: true,
            progress: updatedPct,
            currentEntity: label,
            currentEntityKey: entity,
            downloadedRecords: updatedTotalDownloaded,
            totalRecords: totalExpected,
            chunksCompleted: totalChunksNow(),
            stage: 'Downloaded $label ($updatedTotalDownloaded / $totalExpected)',
          );
        }
      }

      // Verify exact record counts across all 5 entities against summary before promotion
      final verifiedCounts = <String, int>{};
      for (final entity in masterEntities) {
        final actual = await _tableCount(db, _stagingTables[entity]!);
        final expected = summaryCounts[entity] ?? 0;
        verifiedCounts[entity] = actual;
        if (actual != expected) {
          // Discard mismatched snapshot staging while leaving live tables intact
          await db.transaction((txn) async {
            for (final e in masterEntities) {
              await txn.delete(_stagingTables[e]!);
            }
            await txn.delete('geo_sync_checkpoint');
          });
          throw GeographyDownloadException(
            'Master data count verification failed for ${entityDisplayNames[entity]} '
            '(expected $expected, downloaded $actual). Previous offline data was preserved.',
            endpoint: summaryUrl,
          );
        }
      }

      _emitProgress(
        isDownloading: true,
        progress: 0.99,
        currentEntity: 'Verifying & saving offline database',
        downloadedRecords: totalDownloadedNow(),
        totalRecords: totalExpected,
        chunksCompleted: totalChunksNow(),
        stage: 'Finalizing verified offline master data...',
      );

      // Atomically promote verified staging tables into live relational tables
      await db.transaction((txn) async {
        for (final entity in masterEntities) {
          final live = _liveTables[entity]!;
          final staging = _stagingTables[entity]!;
          await txn.delete(live);
          await _copyStagingToLive(txn, entity, staging, live);
          await txn.delete(staging);
        }
        await txn.delete('geo_sync_checkpoint');
        await txn.delete(
          'geography_cache',
          where: "cache_key LIKE '/geography/%'",
        );
      });

      final checksum = md5
          .convert(
            utf8.encode(
              jsonEncode({
                'counts': verifiedCounts,
                'chunks': totalChunksNow(),
              }),
            ),
          )
          .toString();

      final result = MasterDataDownloadResult(
        success: true,
        message: 'Geography master data downloaded and verified successfully',
        stateCount: verifiedCounts['states'] ?? 0,
        districtCount: verifiedCounts['districts'] ?? 0,
        blockCount: verifiedCounts['blocks'] ?? 0,
        gramPanchayatCount: verifiedCounts['gram_panchayats'] ?? 0,
        villageCount: verifiedCounts['villages'] ?? 0,
        downloadedAt: DateTime.now(),
        checksum: checksum,
        chunksCompleted: totalChunksNow(),
        expectedCounts: summaryCounts,
        verified: true,
      );

      await StorageService.saveMasterDataDownloadSummary(result);

      _emitProgress(
        isDownloading: false,
        progress: 1.0,
        currentEntity: null,
        currentEntityKey: null,
        downloadedRecords: result.totalRecords,
        totalRecords: totalExpected,
        chunksCompleted: result.chunksCompleted,
        lastResult: result,
        lastError: null,
      );

      return result;
    } on GeographyDownloadException catch (e) {
      _emitProgress(isDownloading: false, progress: 0.0, lastError: e.message);
      rethrow;
    } catch (e) {
      final ex = GeographyDownloadException(
        'Failed to synchronize master data: $e',
        endpoint: masterDataUrl,
      );
      _emitProgress(isDownloading: false, progress: 0.0, lastError: ex.message);
      throw ex;
    }
  }

  Map<String, Object?>? _normalizeStagingRow(
    String entity,
    int id,
    Map<String, dynamic> m,
  ) {
    final name = m['name']?.toString() ?? '';
    switch (entity) {
      case 'states':
        return {'id': id, 'name': name};
      case 'districts':
        final stateId = int.tryParse(m['state_id']?.toString() ?? '');
        if (stateId == null) return null;
        return {'id': id, 'state_id': stateId, 'name': name};
      case 'blocks':
        final districtId = int.tryParse(m['district_id']?.toString() ?? '');
        if (districtId == null) return null;
        return {'id': id, 'district_id': districtId, 'name': name};
      case 'gram_panchayats':
        final blockId = int.tryParse(m['block_id']?.toString() ?? '');
        if (blockId == null) return null;
        return {'id': id, 'block_id': blockId, 'name': name};
      case 'villages':
        final blockId = int.tryParse(m['block_id']?.toString() ?? '');
        final gpId = int.tryParse(m['gram_panchayat_id']?.toString() ?? '');
        return {
          'id': id,
          'block_id': blockId,
          'gram_panchayat_id': gpId,
          'name': name,
          'area_type': m['area_type']?.toString(),
          'pincode': m['pincode']?.toString(),
        };
      default:
        return null;
    }
  }

  Future<void> _copyStagingToLive(
    Transaction txn,
    String entity,
    String staging,
    String live,
  ) async {
    final rows = await txn.query(staging);
    if (rows.isEmpty) return;

    const batchSize = 2000;
    for (var offset = 0; offset < rows.length; offset += batchSize) {
      final end = (offset + batchSize < rows.length) ? offset + batchSize : rows.length;
      final batch = txn.batch();
      for (var i = offset; i < end; i++) {
        batch.insert(
          live,
          Map<String, Object?>.from(rows[i]),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      await batch.commit(noResult: true);
    }
  }

  GeographyDownloadException _mapDioException(
    DioException e,
    String fullEndpoint,
  ) {
    final status = e.response?.statusCode;
    final dynamic data = e.response?.data;
    String rawSnippet = '';

    if (data is String) {
      rawSnippet = _sanitizeForLog(data);
    } else if (data is Map) {
      rawSnippet = _sanitizeForLog(data['message']?.toString() ?? jsonEncode(data));
    }

    debugPrint(
      '[GeographyService] Request failed | endpoint=$fullEndpoint | '
      'status=${status ?? 'none'} | type=${e.type} | details=$rawSnippet',
    );

    if (status == 401 || status == 403) {
      return GeographyDownloadException(
        'Authentication failed or session expired (HTTP $status). Please log in again online.',
        endpoint: fullEndpoint,
        statusCode: status,
        isAuthError: true,
      );
    }

    if (data is String) {
      final trimmed = data.trim().toLowerCase();
      if (trimmed.startsWith('<') ||
          trimmed.contains('<!doctype') ||
          trimmed.contains('<html') ||
          trimmed.contains('<br')) {
        return GeographyDownloadException(
          'Server returned an HTML/PHP error response instead of JSON (HTTP ${status ?? 'unknown'}).',
          endpoint: fullEndpoint,
          statusCode: status,
          isHtmlError: true,
        );
      }
    }

    if (data is Map && data['message'] != null) {
      final msg = data['message'].toString().trim();
      if (msg.isNotEmpty) {
        return GeographyDownloadException(
          msg,
          endpoint: fullEndpoint,
          statusCode: status,
        );
      }
    }

    final isOffline = e.type == DioExceptionType.connectionError ||
        e.type == DioExceptionType.connectionTimeout ||
        e.type == DioExceptionType.receiveTimeout ||
        e.type == DioExceptionType.sendTimeout ||
        e.error is SocketException;

    if (isOffline) {
      return GeographyDownloadException(
        'Cannot connect to server. Please check your internet connection.',
        endpoint: fullEndpoint,
        statusCode: status,
        isNetworkError: true,
      );
    }

    return GeographyDownloadException(
      'Unable to download master data (HTTP ${status ?? 'error'}).',
      endpoint: fullEndpoint,
      statusCode: status,
    );
  }

  /// Queries live indexed SQLite geography tables directly for fast offline dropdowns.
  Future<List<LocationModel>?> _readFromRelationalTables(String endpoint) async {
    try {
      final db = await _database.database;
      final hasRel = await _hasRelationalMasterData();
      if (!hasRel) return null;

      if (endpoint == '/geography/states') {
        final rows = await db.query('geo_states', orderBy: 'name ASC');
        return _deduplicateLocations(
          rows.map((r) => LocationModel.fromJson(Map<String, dynamic>.from(r))).toList(),
        );
      }

      final uriParts = endpoint.split('/');
      if (uriParts.length >= 4) {
        final entity = uriParts[2];
        final id = int.tryParse(uriParts[3]);
        if (id == null) return null;

        List<Map<String, Object?>> rows = const [];
        if (entity == 'districts') {
          rows = await db.query(
            'geo_districts',
            where: 'state_id = ?',
            whereArgs: [id],
            orderBy: 'name ASC',
          );
        } else if (entity == 'blocks') {
          rows = await db.query(
            'geo_blocks',
            where: 'district_id = ?',
            whereArgs: [id],
            orderBy: 'name ASC',
          );
        } else if (entity == 'gram-panchayats') {
          rows = await db.query(
            'geo_gram_panchayats',
            where: 'block_id = ?',
            whereArgs: [id],
            orderBy: 'name ASC',
          );
        } else if (entity == 'villages') {
          rows = await db.query(
            'geo_villages',
            where: 'gram_panchayat_id = ?',
            whereArgs: [id],
            orderBy: 'name ASC',
          );
        } else if (entity == 'villages_by_block') {
          rows = await db.query(
            'geo_villages',
            where: 'block_id = ?',
            whereArgs: [id],
            orderBy: 'name ASC',
          );
        } else {
          return null;
        }

        return _deduplicateLocations(
          rows.map((r) => LocationModel.fromJson(Map<String, dynamic>.from(r))).toList(),
        );
      }
    } catch (e) {
      debugPrint('Relational geography read error for $endpoint: $e');
    }
    return null;
  }

  /// Fetches locations from local verified SQLite geography tables first,
  /// or falls back to API / legacy `geography_cache` when relational tables
  /// have not been synced yet.
  Future<List<LocationModel>> getLocations(String endpoint) async {
    final relational = await _readFromRelationalTables(endpoint);
    if (relational != null) {
      return relational;
    }

    final isOnline = await _isConnected();

    if (!isOnline) {
      try {
        final cachedLocations = await _readFromCache(endpoint);
        if (cachedLocations != null) {
          final deduped = _deduplicateLocations(cachedLocations);
          debugPrint(
            'Offline: loaded ${deduped.length} locations for $endpoint from cache',
          );
          return deduped;
        }
      } catch (cacheError) {
        debugPrint('Geography offline cache read error for $endpoint: $cacheError');
      }
      return [];
    }

    try {
      final response = await _dio.get(
        endpoint,
        options: Options(
          responseType: ResponseType.plain,
          headers: const {'Accept': 'application/json'},
          sendTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 5),
        ),
      );

      final rawBody = decodeJsonSafely(
        response.data,
        endpoint: endpoint,
        statusCode: response.statusCode,
      );

      if (rawBody is! Map) {
        throw GeographyDownloadException(
          'Invalid location API response format.',
          endpoint: endpoint,
          statusCode: response.statusCode,
        );
      }

      final body = Map<String, dynamic>.from(rawBody);
      if (body['success'] != true) {
        throw GeographyDownloadException(
          body['message']?.toString() ?? 'Failed to load locations.',
          endpoint: endpoint,
          statusCode: response.statusCode,
        );
      }

      final rawData = body['data'];
      if (rawData is! List) {
        throw GeographyDownloadException(
          'Invalid location API response list.',
          endpoint: endpoint,
          statusCode: response.statusCode,
        );
      }

      final locations = _deduplicateLocations(
        rawData
            .whereType<Map>()
            .map((item) => LocationModel.fromJson(Map<String, dynamic>.from(item)))
            .toList(),
      );

      try {
        await _saveToCache(endpoint, locations);
      } catch (cacheError) {
        debugPrint('Geography cache save failed: $cacheError');
      }

      return locations;
    } catch (error) {
      debugPrint('Geography API request failed for $endpoint: $error');

      try {
        final cachedLocations = await _readFromCache(endpoint);
        if (cachedLocations != null) {
          final deduped = _deduplicateLocations(cachedLocations);
          debugPrint(
            'Using cached locations for $endpoint (${deduped.length} items)',
          );
          return deduped;
        }
      } catch (cacheError) {
        debugPrint('Geography cache read failed: $cacheError');
      }

      return [];
    }
  }

  Future<void> _saveToCache(
    String endpoint,
    List<LocationModel> locations,
  ) async {
    final db = await _database.database;

    final data = jsonEncode(
      locations.map((location) => location.toJson()).toList(),
    );

    await db.insert(
      'geography_cache',
      {
        'cache_key': endpoint,
        'data': data,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<LocationModel>?> _readFromCache(String endpoint) async {
    final db = await _database.database;

    final rows = await db.query(
      'geography_cache',
      where: 'cache_key = ?',
      whereArgs: [endpoint],
      limit: 1,
    );

    if (rows.isNotEmpty) {
      try {
        final decoded = jsonDecode(rows.first['data'] as String);

        if (decoded is List) {
          return _deduplicateLocations(
            decoded
                .whereType<Map>()
                .map((item) => LocationModel.fromJson(Map<String, dynamic>.from(item)))
                .toList(),
          );
        }
      } catch (e) {
        debugPrint('Failed to decode cached data for $endpoint: $e');
      }
    }

    return _extractFromMasterDataCache(db, endpoint);
  }

  /// Dynamic extraction from the master-data JSON blob for backward compatibility
  /// with legacy cached entries.
  Future<List<LocationModel>?> _extractFromMasterDataCache(
    Database db,
    String endpoint,
  ) async {
    try {
      final rows = await db.query(
        'geography_cache',
        where: 'cache_key = ?',
        whereArgs: ['/geography/master-data'],
        limit: 1,
      );

      if (rows.isEmpty) return null;

      final decoded = jsonDecode(rows.first['data'] as String);
      if (decoded is! Map) return null;

      final dataMap = Map<String, dynamic>.from(decoded);

      if (endpoint == '/geography/states') {
        final states = (dataMap['states'] as List? ?? []);
        return _deduplicateLocations(
          states
              .whereType<Map>()
              .map((item) => LocationModel.fromJson(Map<String, dynamic>.from(item)))
              .toList(),
        );
      }

      final uriParts = endpoint.split('/');
      if (uriParts.length >= 4) {
        final entity = uriParts[2];
        final id = int.tryParse(uriParts[3]);
        if (id == null) return null;

        if (entity == 'districts') {
          final districts = (dataMap['districts'] as List? ?? []);
          return _deduplicateLocations(
            districts
                .where((item) => item is Map && int.tryParse(item['state_id']?.toString() ?? '') == id)
                .map((item) => LocationModel.fromJson(Map<String, dynamic>.from(item as Map)))
                .toList(),
          );
        }

        if (entity == 'blocks') {
          final blocks = (dataMap['blocks'] as List? ?? []);
          return _deduplicateLocations(
            blocks
                .where((item) => item is Map && int.tryParse(item['district_id']?.toString() ?? '') == id)
                .map((item) => LocationModel.fromJson(Map<String, dynamic>.from(item as Map)))
                .toList(),
          );
        }

        if (entity == 'gram-panchayats') {
          final gps = (dataMap['gram_panchayats'] as List? ?? []);
          return _deduplicateLocations(
            gps
                .where((item) => item is Map && int.tryParse(item['block_id']?.toString() ?? '') == id)
                .map((item) => LocationModel.fromJson(Map<String, dynamic>.from(item as Map)))
                .toList(),
          );
        }

        if (entity == 'villages') {
          final villages = (dataMap['villages'] as List? ?? []);
          return _deduplicateLocations(
            villages
                .where((item) => item is Map && int.tryParse(item['gram_panchayat_id']?.toString() ?? '') == id)
                .map((item) => LocationModel.fromJson(Map<String, dynamic>.from(item as Map)))
                .toList(),
          );
        }

        if (entity == 'villages_by_block') {
          final villages = (dataMap['villages'] as List? ?? []);
          return _deduplicateLocations(
            villages
                .where((item) => item is Map && int.tryParse(item['block_id']?.toString() ?? '') == id)
                .map((item) => LocationModel.fromJson(Map<String, dynamic>.from(item as Map)))
                .toList(),
          );
        }
      }
    } catch (e) {
      debugPrint('Failed to extract $endpoint from master-data cache: $e');
    }

    return null;
  }

  Future<List<LocationModel>> getStates() =>
      getLocations('/geography/states');

  Future<List<LocationModel>> getDistricts(int stateId) =>
      getLocations('/geography/districts/$stateId');

  Future<List<LocationModel>> getBlocks(int districtId) =>
      getLocations('/geography/blocks/$districtId');

  Future<List<LocationModel>> getGramPanchayats(int blockId) =>
      getLocations('/geography/gram-panchayats/$blockId');

  Future<List<LocationModel>> getVillages(int gpId) =>
      getLocations('/geography/villages/$gpId');

  /// Fetches villages by block ID from relational SQLite / legacy cache.
  Future<List<LocationModel>> getVillagesByBlock(int blockId) async {
    final relational = await _readFromRelationalTables('/geography/villages_by_block/$blockId');
    if (relational != null) return relational;
    final cached = await _readFromCache('/geography/villages_by_block/$blockId');
    return cached != null ? _deduplicateLocations(cached) : [];
  }

  /// Returns true when [raw] is a genuine non-numeric geography display name.
  static bool isValidDisplayName(String? raw) {
    if (raw == null) return false;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return false;
    final lower = trimmed.toLowerCase();
    if (lower == 'null' || lower == 'na' || lower == 'n/a') return false;
    if (RegExp(r'^\d+$').hasMatch(trimmed)) return false;
    return true;
  }

  String? _pickValidName(String? raw) {
    if (!isValidDisplayName(raw)) return null;
    return raw!.trim();
  }

  Future<String?> _querySingleGeoName(
    Database db,
    String table, {
    required String where,
    required List<Object?> whereArgs,
  }) async {
    try {
      final rows = await db.query(
        table,
        columns: const ['name'],
        where: where,
        whereArgs: whereArgs,
        limit: 1,
      );
      if (rows.isEmpty) return null;
      return _pickValidName(rows.first['name']?.toString());
    } catch (_) {
      return null;
    }
  }

  Future<String?> _findCachedNameById(String endpoint, int targetId) async {
    try {
      final list = await _readFromCache(endpoint);
      if (list == null) return null;
      for (final item in list) {
        if (item.id == targetId) {
          return _pickValidName(item.name);
        }
      }
    } catch (_) {}
    return null;
  }

  /// Resolves actual geography names (State, District, Block, Gram Panchayat, Village)
  /// from local SQLite master data using ID and foreign-key relationships.
  /// Never guesses or returns raw numeric IDs when missing or invalid.
  Future<ResolvedAddressGeography> resolveAddressGeography({
    int? stateId,
    int? districtId,
    int? blockId,
    int? gramPanchayatId,
    int? villageId,
  }) async {
    final validStateId = (stateId != null && stateId > 0) ? stateId : null;
    final validDistrictId = (districtId != null && districtId > 0) ? districtId : null;
    final validBlockId = (blockId != null && blockId > 0) ? blockId : null;
    final validGpId = (gramPanchayatId != null && gramPanchayatId > 0) ? gramPanchayatId : null;
    final validVillageId = (villageId != null && villageId > 0) ? villageId : null;

    try {
      final db = await _database.database;
      final hasRel = await _hasRelationalMasterData();

      if (hasRel) {
        String? stateName;
        String? districtName;
        String? blockName;
        String? gpName;
        String? villageName;

        if (validStateId != null) {
          stateName = await _querySingleGeoName(
            db,
            'geo_states',
            where: 'id = ?',
            whereArgs: [validStateId],
          );
        }
        if (validDistrictId != null) {
          districtName = validStateId != null
              ? await _querySingleGeoName(
                  db,
                  'geo_districts',
                  where: 'id = ? AND state_id = ?',
                  whereArgs: [validDistrictId, validStateId],
                )
              : await _querySingleGeoName(
                  db,
                  'geo_districts',
                  where: 'id = ?',
                  whereArgs: [validDistrictId],
                );
        }
        if (validBlockId != null) {
          blockName = validDistrictId != null
              ? await _querySingleGeoName(
                  db,
                  'geo_blocks',
                  where: 'id = ? AND district_id = ?',
                  whereArgs: [validBlockId, validDistrictId],
                )
              : await _querySingleGeoName(
                  db,
                  'geo_blocks',
                  where: 'id = ?',
                  whereArgs: [validBlockId],
                );
        }
        if (validGpId != null) {
          gpName = validBlockId != null
              ? await _querySingleGeoName(
                  db,
                  'geo_gram_panchayats',
                  where: 'id = ? AND block_id = ?',
                  whereArgs: [validGpId, validBlockId],
                )
              : await _querySingleGeoName(
                  db,
                  'geo_gram_panchayats',
                  where: 'id = ?',
                  whereArgs: [validGpId],
                );
        }
        if (validVillageId != null) {
          if (validGpId != null) {
            villageName = await _querySingleGeoName(
              db,
              'geo_villages',
              where: 'id = ? AND gram_panchayat_id = ?',
              whereArgs: [validVillageId, validGpId],
            );
          } else if (validBlockId != null) {
            villageName = await _querySingleGeoName(
              db,
              'geo_villages',
              where: 'id = ? AND block_id = ?',
              whereArgs: [validVillageId, validBlockId],
            );
          } else {
            villageName = await _querySingleGeoName(
              db,
              'geo_villages',
              where: 'id = ?',
              whereArgs: [validVillageId],
            );
          }
        }

        return ResolvedAddressGeography(
          stateName: stateName,
          districtName: districtName,
          blockName: blockName,
          gramPanchayatName: gpName,
          villageName: villageName,
          hasLocalMasterData: true,
        );
      }

      // Fallback to legacy geography_cache if relational tables aren't synced yet
      final hasCachedMaster = await hasLocalMasterData();
      if (!hasCachedMaster) {
        return const ResolvedAddressGeography(hasLocalMasterData: false);
      }

      String? stateName;
      String? districtName;
      String? blockName;
      String? gpName;
      String? villageName;

      if (validStateId != null) {
        stateName = await _findCachedNameById('/geography/states', validStateId);
      }
      if (validDistrictId != null && validStateId != null) {
        districtName = await _findCachedNameById(
          '/geography/districts/$validStateId',
          validDistrictId,
        );
      }
      if (validBlockId != null && validDistrictId != null) {
        blockName = await _findCachedNameById(
          '/geography/blocks/$validDistrictId',
          validBlockId,
        );
      }
      if (validGpId != null && validBlockId != null) {
        gpName = await _findCachedNameById(
          '/geography/gram-panchayats/$validBlockId',
          validGpId,
        );
      }
      if (validVillageId != null) {
        if (validGpId != null) {
          villageName = await _findCachedNameById(
            '/geography/villages/$validGpId',
            validVillageId,
          );
        } else if (validBlockId != null) {
          villageName = await _findCachedNameById(
            '/geography/villages_by_block/$validBlockId',
            validVillageId,
          );
        }
      }

      return ResolvedAddressGeography(
        stateName: stateName,
        districtName: districtName,
        blockName: blockName,
        gramPanchayatName: gpName,
        villageName: villageName,
        hasLocalMasterData: true,
      );
    } catch (_) {
      return const ResolvedAddressGeography(hasLocalMasterData: false);
    }
  }
}
