import 'package:sqflite/sqflite.dart';

class InMemoryDatabase implements Database {
  final Map<String, List<Map<String, Object?>>> tables = {
    'geography_cache': [],
    'geo_states': [],
    'geo_districts': [],
    'geo_blocks': [],
    'geo_gram_panchayats': [],
    'geo_villages': [],
    'geo_states_staging': [],
    'geo_districts_staging': [],
    'geo_blocks_staging': [],
    'geo_gram_panchayats_staging': [],
    'geo_villages_staging': [],
    'geo_sync_checkpoint': [],
    'scheme_catalog': [],
    'scheme_cache': [],
    'eligibility_cache': [],
    'beneficiary_records': [],
    'beneficiary_members': [],
    'beneficiary_cache': [],
    'beneficiary_profile_attributes': [],
    'beneficiary_documents_cache': [],
    'sync_queue': [],
  };

  final Map<String, int> _autoInc = {};

  int _nextId(String table) {
    final next = (_autoInc[table] ?? 0) + 1;
    _autoInc[table] = next;
    return next;
  }

  List<Map<String, Object?>> _rowsFor(String table) {
    return tables.putIfAbsent(table, () => []);
  }

  String? _pkCol(String table) {
    switch (table) {
      case 'geography_cache':
        return 'cache_key';
      case 'geo_sync_checkpoint':
        return 'entity';
      case 'scheme_cache':
        return 'scheme_id';
      case 'beneficiary_cache':
        return 'server_id';
      case 'eligibility_cache':
        return 'beneficiary_id';
      case 'scheme_catalog':
        return 'id';
      case 'sync_queue':
        return 'id';
      case 'beneficiary_records':
      case 'beneficiary_members':
        return 'local_id';
      default:
        return 'id';
    }
  }

  @override
  Future<int> insert(
    String table,
    Map<String, Object?> values, {
    String? nullColumnHack,
    ConflictAlgorithm? conflictAlgorithm,
  }) async {
    final rows = _rowsFor(table);
    final row = Map<String, Object?>.from(values);
    final pk = _pkCol(table);

    if ((table == 'scheme_catalog' ||
            table == 'sync_queue' ||
            table == 'beneficiary_records' ||
            table == 'beneficiary_members') &&
        row[pk] == null) {
      row[pk!] = _nextId(table);
    }

    if (table == 'beneficiary_profile_attributes') {
      final idx = rows.indexWhere(
        (r) =>
            r['beneficiary_id'] == row['beneficiary_id'] &&
            r['attribute_key'] == row['attribute_key'],
      );
      if (idx >= 0) {
        if (conflictAlgorithm != ConflictAlgorithm.ignore) {
          rows[idx] = row;
        }
        return idx + 1;
      }
    } else if (table == 'beneficiary_documents_cache') {
      final idx = rows.indexWhere(
        (r) =>
            r['beneficiary_id'] == row['beneficiary_id'] &&
            r['document_type_id'] == row['document_type_id'] &&
            r['id'] == row['id'],
      );
      if (idx >= 0) {
        if (conflictAlgorithm != ConflictAlgorithm.ignore) {
          rows[idx] = row;
        }
        return idx + 1;
      }
    } else if (pk != null && row[pk] != null) {
      final idx = rows.indexWhere((r) => r[pk] == row[pk]);
      if (idx >= 0) {
        if (conflictAlgorithm == ConflictAlgorithm.replace) {
          rows[idx] = row;
        } else if (conflictAlgorithm != ConflictAlgorithm.ignore) {
          rows[idx] = row;
        }
        return (row[pk] is int) ? row[pk] as int : 1;
      }
    }

    rows.add(row);
    return (pk != null && row[pk] is int) ? row[pk] as int : rows.length;
  }

  List<Map<String, Object?>> _filterRows(
    List<Map<String, Object?>> rows,
    String? where,
    List<Object?>? whereArgs,
  ) {
    if (where == null || where.trim().isEmpty) {
      return List<Map<String, Object?>>.from(rows);
    }

    final args = List<Object?>.from(whereArgs ?? const []);
    final normalizedWhere = where.replaceAll(RegExp(r'\s+'), ' ').trim();

    return rows.where((row) {
      int argIdx = 0;
      Object? nextArg() => argIdx < args.length ? args[argIdx++] : null;

      // Split on AND cleanly for tests
      final parts = normalizedWhere.split(RegExp(r'\s+AND\s+', caseSensitive: false));
      for (final part in parts) {
        final clause = part.trim();
        if (clause.contains(' IN (')) {
          final col = clause.split(' IN ')[0].trim();
          final placeholders = RegExp(r'\?').allMatches(clause).length;
          final candidates = <Object?>[];
          for (var i = 0; i < placeholders; i++) {
            candidates.add(nextArg());
          }
          if (!candidates.contains(row[col])) return false;
        } else if (clause.toLowerCase().contains(' like ')) {
          final sides = clause.split(RegExp(r'\s+like\s+', caseSensitive: false));
          final col = sides[0].trim();
          var pat = sides[1].trim();
          if (pat == '?') {
            pat = nextArg()?.toString() ?? '';
          } else {
            pat = pat.replaceAll("'", '');
          }
          final val = row[col]?.toString() ?? '';
          if (pat.endsWith('%') && pat.startsWith('%')) {
            if (!val.contains(pat.substring(1, pat.length - 1))) return false;
          } else if (pat.endsWith('%')) {
            if (!val.startsWith(pat.substring(0, pat.length - 1))) return false;
          } else if (pat.startsWith('%')) {
            if (!val.endsWith(pat.substring(1))) return false;
          } else if (val != pat) {
            return false;
          }
        } else if (clause.contains('!=')) {
          final sides = clause.split('!=');
          final col = sides[0].trim();
          var rhs = sides[1].trim();
          final expected = rhs == '?' ? nextArg() : rhs.replaceAll("'", '');
          if (row[col] == expected) return false;
        } else if (clause.contains('=')) {
          final sides = clause.split('=');
          final col = sides[0].trim();
          var rhs = sides[1].trim();
          Object? expected;
          if (rhs == '?') {
            expected = nextArg();
          } else if (rhs == '1' || rhs == '0') {
            expected = int.parse(rhs);
          } else {
            expected = rhs.replaceAll("'", '');
          }
          if (row[col] != expected) return false;
        }
      }
      return true;
    }).toList();
  }

  @override
  Future<List<Map<String, Object?>>> query(
    String table, {
    bool? distinct,
    List<String>? columns,
    String? where,
    List<Object?>? whereArgs,
    String? groupBy,
    String? having,
    String? orderBy,
    int? limit,
    int? offset,
  }) async {
    var result = _filterRows(_rowsFor(table), where, whereArgs)
        .map((r) => Map<String, Object?>.from(r))
        .toList();

    if (orderBy != null && orderBy.trim().isNotEmpty) {
      final desc = orderBy.toLowerCase().contains(' desc');
      final col = orderBy.split(' ').first.trim();
      result.sort((a, b) {
        final av = a[col];
        final bv = b[col];
        if (av is num && bv is num) {
          return desc ? bv.compareTo(av) : av.compareTo(bv);
        }
        return desc
            ? (bv?.toString() ?? '').compareTo(av?.toString() ?? '')
            : (av?.toString() ?? '').compareTo(bv?.toString() ?? '');
      });
    }

    if (limit != null && result.length > limit) {
      result = result.sublist(0, limit);
    }
    return result;
  }

  @override
  Future<int> update(
    String table,
    Map<String, Object?> values, {
    String? where,
    List<Object?>? whereArgs,
    ConflictAlgorithm? conflictAlgorithm,
  }) async {
    final rows = _rowsFor(table);
    final matches = _filterRows(rows, where, whereArgs).toSet();
    int count = 0;
    for (final r in rows) {
      if (matches.contains(r)) {
        r.addAll(values);
        count++;
      }
    }
    return count;
  }

  @override
  Future<int> delete(
    String table, {
    String? where,
    List<Object?>? whereArgs,
  }) async {
    final rows = _rowsFor(table);
    final before = rows.length;
    if (where == null || where.trim().isEmpty) {
      rows.clear();
      return before;
    }
    final toRemove = _filterRows(rows, where, whereArgs);
    rows.removeWhere((r) => toRemove.contains(r));
    return before - rows.length;
  }

  @override
  Future<int> rawUpdate(String sql, [List<Object?>? arguments]) async {
    final norm = sql.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (norm.contains('UPDATE sync_queue SET retry_count = retry_count + 1')) {
      final error = arguments != null && arguments.isNotEmpty ? arguments[0] : null;
      final now = arguments != null && arguments.length > 1 ? arguments[1] : null;
      final rows = _rowsFor('sync_queue');
      if (norm.endsWith('WHERE id = ?')) {
        final id = arguments![2];
        for (final r in rows) {
          if (r['id'] == id) {
            r['retry_count'] = ((r['retry_count'] as num?)?.toInt() ?? 0) + 1;
            r['last_error'] = error;
            r['updated_at'] = now;
            r['status'] = 'pending';
            return 1;
          }
        }
      } else {
        final entityType = arguments![3];
        final entityLocalId = arguments[4];
        final operation = arguments[5];
        int updated = 0;
        for (final r in rows) {
          if (r['entity_type'] == entityType &&
              r['entity_local_id'] == entityLocalId &&
              r['operation'] == operation) {
            r['retry_count'] = ((r['retry_count'] as num?)?.toInt() ?? 0) + 1;
            r['last_error'] = error;
            r['updated_at'] = now;
            r['status'] = 'pending';
            updated++;
          }
        }
        return updated;
      }
    }
    return 0;
  }

  @override
  Future<List<Map<String, Object?>>> rawQuery(
    String sql, [
    List<Object?>? arguments,
  ]) async {
    final norm = sql.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (norm.contains('COUNT(*) as count FROM beneficiary_records')) {
      final rows = _rowsFor('beneficiary_records').where((r) {
        final state = r['record_state'];
        return state == 'pending_sync' || state == 'sync_failed';
      }).length;
      return [
        {'count': rows}
      ];
    }
    final countMatch = RegExp(
      r'^SELECT\s+COUNT\(\*\)\s+(?:AS\s+(\w+)\s+)?FROM\s+(\w+)$',
      caseSensitive: false,
    ).firstMatch(norm);
    if (countMatch != null) {
      final alias = countMatch.group(1) ?? 'cnt';
      final table = countMatch.group(2)!;
      return [
        {alias: _rowsFor(table).length}
      ];
    }
    return [];
  }

  @override
  Future<void> execute(String sql, [List<Object?>? arguments]) async {}

  @override
  Future<T> transaction<T>(
    Future<T> Function(Transaction txn) action, {
    bool? exclusive,
  }) async {
    final snapshot = <String, List<Map<String, Object?>>>{
      for (final entry in tables.entries)
        entry.key: entry.value
            .map((row) => Map<String, Object?>.from(row))
            .toList(),
    };
    final txn = _InMemoryTransaction(this);
    try {
      return await action(txn);
    } catch (_) {
      tables
        ..clear()
        ..addAll(snapshot);
      rethrow;
    }
  }

  @override
  Batch batch() => _InMemoryBatch(this);

  @override
  Future<void> close() async {}

  @override
  bool get isOpen => true;

  @override
  String get path => ':memory:';

  @override
  Database get database => this;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _InMemoryTransaction implements Transaction {
  final InMemoryDatabase _db;
  _InMemoryTransaction(this._db);

  @override
  Database get database => _db;

  @override
  Batch batch() => _InMemoryBatch(_db);

  @override
  Future<int> delete(String table, {String? where, List<Object?>? whereArgs}) =>
      _db.delete(table, where: where, whereArgs: whereArgs);

  @override
  Future<void> execute(String sql, [List<Object?>? arguments]) =>
      _db.execute(sql, arguments);

  @override
  Future<int> insert(
    String table,
    Map<String, Object?> values, {
    String? nullColumnHack,
    ConflictAlgorithm? conflictAlgorithm,
  }) =>
      _db.insert(
        table,
        values,
        nullColumnHack: nullColumnHack,
        conflictAlgorithm: conflictAlgorithm,
      );

  @override
  Future<List<Map<String, Object?>>> query(
    String table, {
    bool? distinct,
    List<String>? columns,
    String? where,
    List<Object?>? whereArgs,
    String? groupBy,
    String? having,
    String? orderBy,
    int? limit,
    int? offset,
  }) =>
      _db.query(
        table,
        distinct: distinct,
        columns: columns,
        where: where,
        whereArgs: whereArgs,
        groupBy: groupBy,
        having: having,
        orderBy: orderBy,
        limit: limit,
        offset: offset,
      );

  @override
  Future<List<Map<String, Object?>>> rawQuery(
    String sql, [
    List<Object?>? arguments,
  ]) =>
      _db.rawQuery(sql, arguments);

  @override
  Future<int> rawUpdate(String sql, [List<Object?>? arguments]) =>
      _db.rawUpdate(sql, arguments);

  @override
  Future<int> update(
    String table,
    Map<String, Object?> values, {
    String? where,
    List<Object?>? whereArgs,
    ConflictAlgorithm? conflictAlgorithm,
  }) =>
      _db.update(
        table,
        values,
        where: where,
        whereArgs: whereArgs,
        conflictAlgorithm: conflictAlgorithm,
      );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _InMemoryBatch implements Batch {
  final InMemoryDatabase _db;
  final List<Future<Object?> Function()> _ops = [];

  _InMemoryBatch(this._db);

  @override
  void insert(
    String table,
    Map<String, Object?> values, {
    String? nullColumnHack,
    ConflictAlgorithm? conflictAlgorithm,
  }) {
    _ops.add(
      () => _db.insert(
        table,
        values,
        nullColumnHack: nullColumnHack,
        conflictAlgorithm: conflictAlgorithm,
      ),
    );
  }

  @override
  Future<List<Object?>> commit({
    bool? exclusive,
    bool? noResult,
    bool? continueOnError,
  }) async {
    final results = <Object?>[];
    for (final op in _ops) {
      final res = await op();
      if (noResult != true) {
        results.add(res);
      }
    }
    return results;
  }

  @override
  int get length => _ops.length;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
