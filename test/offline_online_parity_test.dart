import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kavach/core/localization/app_localizations.dart';
import 'package:kavach/data/engine/document_matcher.dart';
import 'package:kavach/data/engine/offline_eligibility_engine.dart';
import 'package:kavach/data/engine/scheme_rules_data.dart';
import 'package:kavach/data/local/app_database.dart';
import 'package:kavach/data/models/eligible_scheme_model.dart';
import 'package:kavach/data/models/followup_model.dart';
import 'package:kavach/data/repository/beneficiary_repository.dart';
import 'package:kavach/data/repository/followup_repository.dart';
import 'package:kavach/data/services/eligible_schemes_repository.dart';
import 'package:kavach/data/services/scheme_catalog_sync_service.dart';
import 'package:kavach/data/services/storage_service.dart';
import 'package:kavach/viewModels/Eligible_Schemes_ViewModel.dart';
import 'package:kavach/views/eligible_schemes_screen/eligible_schemes_screen.dart';
import 'package:kavach/views/eligible_schemes_screen/scheme_details_screen.dart';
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

class _ParityHttpAdapter implements HttpClientAdapter {
  bool isOnline = false;
  Map<String, dynamic>? serverEligibleResponse;
  Map<String, dynamic>? serverCatalogResponse;
  Map<String, dynamic>? serverFollowupResponse;
  int eligibleCalls = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (!isOnline) {
      throw DioException.connectionError(
        requestOptions: options,
        reason: 'Offline',
      );
    }

    final path = options.uri.path;
    if (path.endsWith('/schemes/sync') || path.endsWith('/schemes/catalog-sync')) {
      if (serverCatalogResponse != null) {
        return ResponseBody.fromString(
          jsonEncode(serverCatalogResponse),
          200,
          headers: {
            Headers.contentTypeHeader: ['application/json'],
          },
        );
      }
    }

    if (path.contains('/followup/beneficiaries/')) {
      final body = serverFollowupResponse ??
          {
            'success': true,
            'data': {
              'beneficiary': {
                'id': 301,
                'beneficiary_code': 'BEN-0301',
                'name': 'Kavita Devi',
              },
              'eligible_schemes': [],
            },
          };
      return ResponseBody.fromString(
        jsonEncode(body),
        200,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      );
    }

    if (path.contains('/eligible-schemes')) {
      eligibleCalls++;
      if (serverEligibleResponse != null) {
        return ResponseBody.fromString(
          jsonEncode(serverEligibleResponse),
          200,
          headers: {
            Headers.contentTypeHeader: ['application/json'],
          },
        );
      }
    }

    return ResponseBody.fromString(
      jsonEncode({'success': false, 'message': 'Not mocked: $path'}),
      404,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _FakeFollowupRepository extends FollowupRepository {
  final Dio _testDio;
  _FakeFollowupRepository(this._testDio);

  @override
  Future<BeneficiaryFollowupProfile> getBeneficiaryFollowup(int beneficiaryId) async {
    final res = await _testDio.get('/followup/beneficiaries/$beneficiaryId');
    return BeneficiaryFollowupProfile.fromJson(
      Map<String, dynamic>.from(res.data as Map),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Map<String, dynamic> livePhpSnapshot;
  late List<Map<String, dynamic>> catalogSchemes;
  late List<Map<String, dynamic>> customSchemes;

  setUpAll(() {
    final snapFile = File('test/fixtures/live_php_parity_snapshot.json');
    expect(snapFile.existsSync(), isTrue);
    livePhpSnapshot = jsonDecode(snapFile.readAsStringSync()) as Map<String, dynamic>;

    final catFile = File('test/fixtures/catalog_sync_schemes.json');
    expect(catFile.existsSync(), isTrue);
    catalogSchemes = (jsonDecode(catFile.readAsStringSync()) as List)
        .cast<Map<String, dynamic>>();

    customSchemes = (livePhpSnapshot['custom_schemes'] as List)
        .cast<Map<String, dynamic>>();
  });

  void assertMatchesPhpScenario({
    required OfflineEligibilityEngine engine,
    required Map<String, dynamic> rawProfile,
    required List<Map<String, dynamic>> schemes,
    required Map<String, dynamic> phpResult,
    List<Map<String, dynamic>> uploadedDocs = const [],
  }) {
    final profileWithUploads = Map<String, dynamic>.from(rawProfile);
    if (uploadedDocs.isNotEmpty) {
      profileWithUploads['_uploaded_documents'] = uploadedDocs;
    }

    final dartResp = engine.evaluateBeneficiary(
      profileWithUploads,
      availableSchemes: schemes,
    );
    final dartAll = engine.evaluateAllOutcomes(
      profileWithUploads,
      availableSchemes: schemes,
    );

    final phpSummary = Map<String, dynamic>.from(phpResult['summary'] as Map);
    final phpAll = (phpResult['all'] as List).cast<Map<String, dynamic>>();

    // Summary counts parity (fields 12, 13, 14, 15)
    expect(dartResp.summary['total_evaluated'], equals(phpSummary['total_evaluated']));
    expect(dartResp.summary['eligible_count'], equals(phpSummary['eligible_count']));
    expect(dartResp.summary['potential_count'], equals(phpSummary['potential_count']));
    expect(dartResp.summary['verify_count'], equals(phpSummary['verify_count']));
    expect(dartResp.summary['not_eligible_count'], equals(phpSummary['not_eligible_count']));

    expect(dartAll.length, equals(phpAll.length));

    // Exact field-by-field parity across EVERY scheme in exact sorted order!
    for (int i = 0; i < phpAll.length; i++) {
      final p = phpAll[i];
      final d = dartAll[i];

      // 1. Scheme ID and ordering
      expect(d.schemeId, equals(p['scheme_id']), reason: 'Scheme ID mismatch at index $i');
      // 2. Eligibility status
      expect(d.eligibilityStatus, equals(p['eligibility_status']), reason: 'Status mismatch at scheme ${d.schemeId}');
      // 3. Match percentage
      expect(d.matchPercent, equals((p['match_percent'] as num).toDouble()), reason: 'Match% mismatch at scheme ${d.schemeId}');
      // 10 & 11. Household & child-specific fields
      expect(d.memberId, equals(p['member_id']), reason: 'memberId mismatch at scheme ${d.schemeId}');
      expect(d.memberName, equals(p['member_name']), reason: 'memberName mismatch at scheme ${d.schemeId}');
      expect(d.isChildSpecific, equals(p['is_child_specific']), reason: 'isChildSpecific mismatch at scheme ${d.schemeId}');
      // 8 & 9. Failed and Unknown rule counts + rule metrics
      expect(d.rules['total'], equals(p['rules_total']), reason: 'rules_total mismatch at scheme ${d.schemeId}');
      expect(d.rules['passed'], equals(p['rules_passed']), reason: 'rules_passed mismatch at scheme ${d.schemeId}');
      expect(d.rules['failed'], equals(p['rules_failed']), reason: 'rules_failed mismatch at scheme ${d.schemeId}');
      expect(d.rules['unknown'], equals(p['rules_unknown']), reason: 'rules_unknown mismatch at scheme ${d.schemeId}');
      expect(d.failedReasons.length, equals(p['failed_count']), reason: 'failedReasons mismatch at scheme ${d.schemeId}');
      expect(d.unknownReasons.length, equals(p['unknown_count']), reason: 'unknownReasons mismatch at scheme ${d.schemeId}');

      // 4, 5, 6, 7. Available & Missing documents, canonical codes, and mandatory/optional metadata
      final pDocs = p['documents'] as Map<String, dynamic>;
      final pAvail = (pDocs['available_documents'] as List).cast<Map<String, dynamic>>();
      final pMissItems = (pDocs['missing_documents'] as List).cast<Map<String, dynamic>>();

      expect(d.availableDocuments.length, equals(pAvail.length), reason: 'availableDocuments len mismatch at scheme ${d.schemeId}');
      for (int k = 0; k < pAvail.length; k++) {
        expect(d.availableDocuments[k].documentTypeId, equals(pAvail[k]['document_type_id']));
        expect(d.availableDocuments[k].code, equals(pAvail[k]['code']));
        expect(d.availableDocuments[k].documentName, equals(pAvail[k]['document_name']));
        expect(d.availableDocuments[k].isMandatory, equals(pAvail[k]['is_mandatory']));
        expect(d.availableDocuments[k].isAvailable, equals(true));
      }

      expect(d.missingDocumentItems.length, equals(pMissItems.length), reason: 'missingDocumentItems len mismatch at scheme ${d.schemeId}');
      for (int k = 0; k < pMissItems.length; k++) {
        expect(d.missingDocumentItems[k].documentTypeId, equals(pMissItems[k]['document_type_id']));
        expect(d.missingDocumentItems[k].code, equals(pMissItems[k]['code']));
        expect(d.missingDocumentItems[k].documentName, equals(pMissItems[k]['document_name']));
        expect(d.missingDocumentItems[k].isMandatory, equals(pMissItems[k]['is_mandatory']));
        expect(d.missingDocumentItems[k].isAvailable, equals(false));
      }

      // Mutual exclusivity & deduplication check
      final availCodes = d.availableDocuments.map((x) => x.code).where((c) => c.isNotEmpty).toSet();
      final missCodes = d.missingDocumentItems.map((x) => x.code).where((c) => c.isNotEmpty).toSet();
      expect(availCodes.intersection(missCodes), isEmpty, reason: 'Overlap between available & missing at scheme ${d.schemeId}');

      // Top-level missing_documents & count
      expect(d.missingDocuments, equals((p['missing_documents'] as List).cast<String>()), reason: 'missing_documents mismatch at scheme ${d.schemeId}');
      expect(d.missingDocCount, equals(p['missing_doc_count']), reason: 'missing_doc_count mismatch at scheme ${d.schemeId}');
    }
  }

  group('Online/Offline Exact Field-by-Field Parity vs Live PHP Engine', () {
    test('91-scheme full synchronized catalog parity across all 15 required fields', () {
      final file = File('test/fixtures/backend_parity_fixtures.json');
      final fixtures = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      final profile = Map<String, dynamic>.from(fixtures['test17_18']['profile'] as Map);

      final engine = OfflineEligibilityEngine(customSchemes: catalogSchemes);
      assertMatchesPhpScenario(
        engine: engine,
        rawProfile: profile,
        schemes: catalogSchemes,
        phpResult: livePhpSnapshot['test17_18'] as Map<String, dynamic>,
      );
    });

    test('Bank Account Details: Yes, No, Unknown/NA/N/A, Aadhaar, Uploaded Passbook, Duplicates, Child & Household parity', () {
      final engine = OfflineEligibilityEngine(customSchemes: customSchemes);

      // 1. bank_yes (has_bank_account = Yes + aliases BANK_DETAILS / BANK_PASSBOOK deduplicated)
      final bankYes = livePhpSnapshot['bank_yes'] as Map<String, dynamic>;
      assertMatchesPhpScenario(
        engine: engine,
        rawProfile: Map<String, dynamic>.from(bankYes['profile'] as Map),
        schemes: customSchemes,
        phpResult: bankYes['result'] as Map<String, dynamic>,
      );

      // 2. bank_no (has_bank_account = No -> missing Bank Account Details, Potentially Eligible)
      final bankNo = livePhpSnapshot['bank_no'] as Map<String, dynamic>;
      assertMatchesPhpScenario(
        engine: engine,
        rawProfile: Map<String, dynamic>.from(bankNo['profile'] as Map),
        schemes: customSchemes,
        phpResult: bankNo['result'] as Map<String, dynamic>,
      );

      // 3. bank_unknown (Unknown / NA / N/A -> never treated as Yes or No!)
      final bankUnk = livePhpSnapshot['bank_unknown'] as Map<String, dynamic>;
      assertMatchesPhpScenario(
        engine: engine,
        rawProfile: Map<String, dynamic>.from(bankUnk['profile'] as Map),
        schemes: customSchemes,
        phpResult: bankUnk['result'] as Map<String, dynamic>,
      );

      // Also verify NA & N/A produce the exact same result as Unknown
      for (final token in ['NA', 'N/A', 'NULL', '', null]) {
        final tokenProfile = Map<String, dynamic>.from(bankUnk['profile'] as Map)
          ..['has_bank_account'] = token;
        assertMatchesPhpScenario(
          engine: engine,
          rawProfile: tokenProfile,
          schemes: customSchemes,
          phpResult: bankUnk['result'] as Map<String, dynamic>,
        );
      }

      // 4. Uploaded Bank Passbook satisfies BANK_DETAILS even when attribute is No!
      final uploadedCase = livePhpSnapshot['uploaded_bank_passbook'] as Map<String, dynamic>;
      final uploadedDocs = (uploadedCase['uploaded_docs'] as List).cast<Map<String, dynamic>>();
      assertMatchesPhpScenario(
        engine: engine,
        rawProfile: Map<String, dynamic>.from(uploadedCase['profile'] as Map),
        schemes: customSchemes,
        phpResult: uploadedCase['result'] as Map<String, dynamic>,
        uploadedDocs: uploadedDocs,
      );
    });
  });

  group('Shared DocumentMatcher Canonicalization & Mutual Exclusivity', () {
    test('BANK_PASSBOOK / BANK_PASS_BOOK / bank passbook / bank account aliases collapse to BANK_DETAILS / Bank Account Details', () {
      final scheme = {
        'id': 501,
        'documents': [
          {'document_type_id': 91, 'code': 'BANK_PASSBOOK', 'document_name': 'Bank Passbook', 'is_mandatory': false},
          {'document_type_id': 92, 'code': 'BANK_PASS_BOOK', 'document_name': 'bank account', 'is_mandatory': true},
          {'document_type_id': 17, 'code': 'BANK_DETAILS', 'document_name': 'Bank Account Details', 'is_mandatory': false},
          {'document_type_id': 1, 'code': 'AADHAAR_CARD', 'document_name': 'Aadhaar Card', 'is_mandatory': true},
          {'document_type_id': 1, 'code': 'AADHAAR', 'document_name': 'Aadhaar', 'is_mandatory': false},
          {'document_type_id': 14, 'code': '', 'document_name': 'Income Certificate', 'is_mandatory': true},
        ],
      };

      // When Bank + Aadhaar are available and Income Cert is genuinely missing
      final built = DocumentMatcher.buildSchemeDocuments(
        scheme: scheme,
        profile: {
          'has_bank_account': 'Yes',
          'has_aadhaar': 1,
          'has_income_certificate': 'No',
        },
      );

      expect(built.availableDocuments.length, 2);
      expect(built.availableDocuments.map((d) => d.code).toList(), ['BANK_DETAILS', 'AADHAAR']);
      expect(built.availableDocuments.first.documentName, 'Bank Account Details');
      expect(built.availableDocuments.first.documentTypeId, 17);
      expect(built.availableDocuments.first.isMandatory, isTrue);

      expect(built.missingDocuments.length, 1);
      expect(built.missingDocuments.first.code, 'INCOME_CERT');
      expect(built.missingDocuments.first.documentName, 'Income Certificate');
      expect(built.missingDocuments.first.isMandatory, isTrue);

      // Available and Missing never overlap
      final availSet = built.availableDocuments.map((e) => e.code).toSet();
      final missSet = built.missingDocuments.map((e) => e.code).toSet();
      expect(availSet.intersection(missSet), isEmpty);

      // Unknown bank account is NOT available and IS in missingDocuments once
      final unknownBuilt = DocumentMatcher.buildSchemeDocuments(
        scheme: scheme,
        profile: {'has_bank_account': 'Unknown', 'has_aadhaar': 'Yes'},
      );
      expect(unknownBuilt.availableDocuments.map((d) => d.code).toList(), ['AADHAAR']);
      expect(unknownBuilt.missingDocuments.map((d) => d.code).toList(), ['BANK_DETAILS', 'INCOME_CERT']);
    });

    test('Rule-level canonical deduplication prevents Bank Account Details appearing in both Available and Missing', () {
      final rules = [
        const SchemeRuleData(
          schemeId: 777,
          ruleGroup: 1,
          attributeKey: 'age',
          operator: 'gte',
          value1: '18',
          isMandatory: true,
        ),
        const SchemeRuleData(
          schemeId: 777,
          ruleGroup: 1,
          attributeKey: 'has_bank_account',
          operator: 'eq',
          value1: '1',
          isMandatory: true,
        ),
        const SchemeRuleData(
          schemeId: 777,
          ruleGroup: 1,
          attributeKey: 'doc_bank_passbook',
          operator: 'eq',
          value1: 'Yes',
          isMandatory: false,
        ),
      ];

      final engine = OfflineEligibilityEngine(customRules: rules);
      final res = engine.evaluateScheme({
        'age': 25,
        'has_bank_account': 'Yes',
        'doc_bank_passbook': null,
      }, 777, rules);

      expect(res['eligibility_status'], OfflineEligibilityEngine.eligible);
      expect(res['available_documents'], equals(['Bank Account Details']));
      expect(res['missing_documents'], isEmpty);
    });

    test('Retired attribute derivations, ordinal comparisons, and all rule operators match backend', () {
      final engine = OfflineEligibilityEngine(
        customLookups: const {
          'education_level': [
            {'code': 'NONE', 'label': 'None', 'numeric_value': 0},
            {'code': 'PRIMARY', 'label': 'Primary', 'numeric_value': 1},
            {'code': 'SECONDARY', 'label': 'Secondary', 'numeric_value': 2},
            {'code': 'GRADUATE', 'label': 'Graduate', 'numeric_value': 3},
          ],
        },
      );

      final derived = engine.buildProfile({
        'marital_status': 'Widowed',
        'occupation': 'WEAVER',
        'vulnerability_group': 'ORPHAN, MIGRANT',
      });
      expect(derived['widow_status'], 1);
      expect(derived['worker_category'], 'WEAVER');
      expect(derived['handloom_weaver'], 1);
      expect(derived['is_student'], 0);
      expect(derived['is_orphan'], 1);
      expect(derived['violence_survivor'], 0);

      final rules = [
        const SchemeRuleData(schemeId: 88, ruleGroup: 1, attributeKey: 'widow_status', operator: 'eq', value1: '1'),
        const SchemeRuleData(schemeId: 88, ruleGroup: 1, attributeKey: 'education_level', operator: 'gte', value1: 'PRIMARY'),
        const SchemeRuleData(schemeId: 88, ruleGroup: 1, attributeKey: 'handloom_weaver', operator: 'is_set'),
        const SchemeRuleData(schemeId: 88, ruleGroup: 1, attributeKey: 'annual_income', operator: 'between', value1: '0', value2: '100000'),
        const SchemeRuleData(schemeId: 88, ruleGroup: 1, attributeKey: 'occupation', operator: 'not_in', valueList: 'GOVT_JOB, RETIRED'),
      ];
      final eval = engine.evaluateScheme({
        ...derived,
        'education_level': 'SECONDARY',
        'annual_income': 50000,
      }, 88, rules);
      expect(eval['eligibility_status'], OfflineEligibilityEngine.eligible);
      expect(eval['match_percent'], 100.0);
    });
  });

  group('SQLite Offline Recalculation, Restart Persistence, Catalog Rules & Fallback', () {
    late InMemoryDatabase fakeDb;
    late _ParityHttpAdapter adapter;
    late Dio dio;

    setUp(() {
      SharedPreferences.setMockInitialValues({
        StorageService.accessTokenKey: 'tok_parity_123',
      });
      fakeDb = InMemoryDatabase();
      AppDatabase.instance.setDatabaseForTest(fakeDb);
      adapter = _ParityHttpAdapter();
      dio = Dio(
        BaseOptions(
          baseUrl: 'https://example.test/public/api/mobile/user',
          headers: const {'Accept': 'application/json'},
        ),
      )..httpClientAdapter = adapter;
    });

    tearDown(() {
      AppDatabase.instance.setDatabaseForTest(null);
    });

    test('offline recalculation reads SQLite attributes/documents/catalog freshly, preserves empty rule lists, survives restart, and marks genuine missing-profile fallback as outdated', () async {
      final catalogPayload = {
        'success': true,
        'data': {
          'catalog_version': 'v_prod_2026_12_04',
          'schemes': [
            {
              'id': 1,
              'scheme_code': 'JK-SCH-0001',
              'name': 'Bank Supported Scheme',
              'scheme_level': 'National',
              'priority_id': 1,
              'rules': [
                {'id': 1, 'rule_group': 1, 'attribute_key': 'gender', 'operator': 'eq', 'value1': 'Female', 'is_mandatory': true},
                {'id': 2, 'rule_group': 1, 'attribute_key': 'has_bank_account', 'operator': 'eq', 'value1': '1', 'is_mandatory': true},
              ],
              'documents': [
                {'document_type_id': 17, 'code': 'BANK_DETAILS', 'document_name': 'Bank Account Details', 'is_mandatory': true},
                {'document_type_id': 14, 'code': 'INCOME_CERT', 'document_name': 'Income Certificate', 'is_mandatory': false},
              ],
            },
            {
              'id': 8,
              'scheme_code': 'JK-SCH-0008',
              'name': 'Explicitly Empty Synced Rules Scheme',
              'scheme_level': 'National',
              'rules': <Map<String, dynamic>>[],
            },
          ],
          'attributes': [
            {'attribute_key': 'gender', 'label': 'Gender', 'data_type': 'string', 'source': 'beneficiary'},
            {'attribute_key': 'has_bank_account', 'label': 'Bank Account Details', 'data_type': 'bool', 'group_label': 'Documents', 'source': 'beneficiary'},
          ],
          'lookup_values': {},
          'sync_metadata': {'total_schemes': 2, 'total_rules': 2},
        },
      };

      adapter.isOnline = true;
      adapter.serverCatalogResponse = catalogPayload;

      final syncService = SchemeCatalogSyncService(
        dio: dio,
        appDatabase: AppDatabase.instance,
      );
      final synced = await syncService.syncCatalog();
      expect(synced.version, 'v_prod_2026_12_04');
      expect(await syncService.hasSynchronizedCatalog(), isTrue);

      // Failed subsequent sync MUST NOT overwrite newer synced catalog with bundled catalog
      adapter.serverCatalogResponse = {'success': false, 'message': 'Error'};
      final afterFail = await syncService.syncCatalog();
      expect(afterFail.version, 'v_prod_2026_12_04');
      expect(afterFail.isSynchronizedFromServer, isTrue);

      // Store beneficiary attributes & uploaded Income Certificate in SQLite
      final benRepo = BeneficiaryRepository();
      await benRepo.persistProfileAttributes(301, {
        'id': 301,
        'name': 'Kavita Devi',
        'gender': 'Female',
        'age': 28,
        'state_id': 36,
        'has_bank_account': 'Yes',
      });
      await benRepo.persistUploadedDocuments(301, [
        {'id': 50, 'document_type_id': 14, 'document_code': 'INCOME_CERT', 'document_name': 'Income Certificate', 'verification_status': 'Verified'},
      ]);

      // Put stale old server result in eligibility_cache that would claim 0 schemes
      await fakeDb.insert('eligibility_cache', {
        'beneficiary_id': 301,
        'data': jsonEncode({
          'success': true,
          'data': {
            'summary': {'total_evaluated': 65, 'eligible_count': 0, 'potential_count': 0},
            'eligible_schemes': [],
            'potentially_eligible_schemes': [],
          },
        }),
        'cached_at': '2026-11-01T00:00:00Z',
      });

      // Go OFFLINE & evaluate via Repository -> must run FRESH offline calculation, NOT return old stale cache!
      adapter.isOnline = false;
      final repo = EligibleSchemesRepository(
        dio: dio,
        appDatabase: AppDatabase.instance,
        followupRepository: _FakeFollowupRepository(dio),
        allowRemoteCatalogFallback: false,
      );

      final offlineRes = await repo.checkEligibility(beneficiaryId: 301);
      expect(repo.lastResultFromCache, isTrue);
      expect(repo.lastResultOfflineCalculated, isTrue);
      expect(repo.lastResultOutdatedFallback, isFalse);

      // Scheme 1 is Eligible, has BOTH Bank Account Details & Income Certificate available
      expect(offlineRes.eligibleSchemes.map((s) => s.schemeId).toList(), [1]);
      expect(
        offlineRes.eligibleSchemes.first.availableDocuments.map((d) => d.code).toList(),
        equals(['BANK_DETAILS', 'INCOME_CERT']),
      );
      expect(offlineRes.eligibleSchemes.first.missingDocuments, isEmpty);
      // Scheme 8 with explicitly empty rules remained Needs Verification (not Eligible via bundled fallback!)
      expect(offlineRes.summary['verify_count'], 1);

      // Simulate app restart (clear in-memory handle, re-attach persistent DB tables) -> catalog + calculation still identical!
      AppDatabase.instance.setDatabaseForTest(fakeDb);
      final restartedCatalog = await SchemeCatalogSyncService(appDatabase: AppDatabase.instance).getActiveCatalog();
      expect(restartedCatalog?.version, 'v_prod_2026_12_04');
      final afterRestartRes = await repo.checkEligibility(beneficiaryId: 301);
      expect(afterRestartRes.eligibleSchemes.first.schemeId, 1);

      // Beneficiary #999 has NO profile/attributes in DB (fresh local calculation genuinely cannot run) -> outdated fallback cache used & marked!
      await fakeDb.insert('eligibility_cache', {
        'beneficiary_id': 999,
        'data': jsonEncode({
          'success': true,
          'data': {
            'summary': {'total_evaluated': 70, 'eligible_count': 1, 'potential_count': 0},
            'eligible_schemes': [
              {'scheme_id': 1, 'scheme_code': 'JK-SCH-0001', 'scheme_name': 'Old Cached Scheme', 'eligibility_status': 'Eligible', 'match_percent': 100},
            ],
            'potentially_eligible_schemes': [],
          },
        }),
        'cached_at': '2026-11-01T00:00:00Z',
      });
      final fallbackRes = await repo.checkEligibility(beneficiaryId: 999);
      expect(repo.lastResultFromCache, isTrue);
      expect(repo.lastResultOfflineCalculated, isFalse);
      expect(repo.lastResultOutdatedFallback, isTrue);
      expect(fallbackRes.eligibleSchemes.first.schemeName, 'Old Cached Scheme');

      // Reconnect internet -> fetches fresh online backend response and clears offline/fallback flags
      adapter.isOnline = true;
      adapter.serverEligibleResponse = {
        'success': true,
        'data': {
          'beneficiary': {'id': 301, 'beneficiary_code': 'BEN-0301', 'name': 'Kavita Devi'},
          'summary': {'total_evaluated': 2, 'eligible_count': 1, 'potential_count': 0, 'verify_count': 1, 'not_eligible_count': 0},
          'eligible_schemes': [
            {
              'scheme_id': 1,
              'scheme_code': 'JK-SCH-0001',
              'scheme_name': 'Fresh Server Result',
              'eligibility_status': 'Eligible',
              'match_percent': 100,
              'documents': {
                'available_documents': [
                  {'document_type_id': 17, 'code': 'BANK_DETAILS', 'document_name': 'Bank Account Details', 'is_mandatory': true, 'is_available': true},
                ],
                'missing_documents': [],
              },
              'missing_documents': [],
              'missing_doc_count': 0,
            },
          ],
          'potentially_eligible_schemes': [],
        },
      };
      final onlineRes = await repo.checkEligibility(beneficiaryId: 301);
      expect(repo.lastResultFromCache, isFalse);
      expect(repo.lastResultOfflineCalculated, isFalse);
      expect(repo.lastResultOutdatedFallback, isFalse);
      expect(onlineRes.eligibleSchemes.first.schemeName, 'Fresh Server Result');
    });

    testWidgets('EligibleSchemesScreen & SchemeDetailsScreen display consistent canonical document counts and labels', (tester) async {
      final loc = AppLocalizations(const Locale('en'));
      await loc.load();

      // Normalized from mixed aliases / duplicates
      final model = EligibleSchemeModel.fromJson({
        'scheme_id': 901,
        'scheme_code': 'PAR-901',
        'scheme_name': 'Bank Parity Aid',
        'eligibility_status': 'Potentially Eligible',
        'match_percent': 100,
        'missing_documents': ['Income Certificate', 'Bank Account Details', 'Bank Passbook'],
        'documents': {
          'available_documents': [
            {'document_type_id': 17, 'code': 'BANK_PASSBOOK', 'document_name': 'Bank Passbook', 'is_mandatory': true, 'is_available': true},
            {'document_type_id': 99, 'code': 'BANK_DETAILS', 'document_name': 'Bank Account Details', 'is_mandatory': true, 'is_available': true},
          ],
          'missing_documents': [
            {'document_type_id': 14, 'code': 'INCOME_CERT', 'document_name': 'Income Certificate', 'is_mandatory': true, 'is_available': false},
            {'document_type_id': 17, 'code': 'BANK_PASS_BOOK', 'document_name': 'Bank Pass Book', 'is_mandatory': true, 'is_available': false},
          ],
        },
      });

      // Bank Account Details is available (deduped) and NEVER in missing
      expect(model.availableDocuments.length, 1);
      expect(model.availableDocuments.first.code, 'BANK_DETAILS');
      expect(model.availableDocuments.first.documentName, 'Bank Account Details');
      expect(model.missingDocuments, equals(['Income Certificate']));
      expect(model.missingDocumentItems.length, 1);
      expect(model.missingDocumentItems.first.documentName, 'Income Certificate');
      expect(model.missingDocCount, 1);

      tester.view.physicalSize = const Size(800, 3000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          supportedLocales: const [Locale('en')],
          localizationsDelegates: [
            _PreloadedLocalizationsDelegate(loc),
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: SchemeDetailsScreen(scheme: model),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('1 Document(s) Needed'), findsOneWidget);
      expect(find.text('Bank Account Details'), findsOneWidget);
      expect(find.text('Income Certificate'), findsNWidgets(2)); // Documents to check + Missing card

      // Also verify EligibleSchemesScreen renders offline fresh calculation banner vs outdated banner cleanly
      adapter.isOnline = false;
      final fakeRepo = EligibleSchemesRepository(
        dio: dio,
        appDatabase: AppDatabase.instance,
        followupRepository: _FakeFollowupRepository(dio),
        allowRemoteCatalogFallback: false,
      );
      await fakeDb.insert('beneficiary_records', {
        'local_id': 10,
        'beneficiary_code': 'LOCAL-0010',
        'form_data': jsonEncode({
          'payload': {'name': 'Seema', 'gender': 'Female', 'age': 35, 'state_id': 36, 'has_bank_account': 'Yes'},
        }),
        'current_step': 2,
        'record_state': 'pending_sync',
        'created_at': '2026-12-04T00:00:00Z',
        'updated_at': '2026-12-04T00:00:00Z',
      });
      await SchemeCatalogSyncService(dio: dio, appDatabase: AppDatabase.instance).getActiveCatalogOrDefault();
      final vm = EligibleSchemesViewModel(repository: fakeRepo);

      tester.view.physicalSize = const Size(800, 3000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          supportedLocales: const [Locale('en')],
          localizationsDelegates: [
            _PreloadedLocalizationsDelegate(loc),
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: EligibleSchemesScreen(
            beneficiaryId: -10,
            beneficiaryName: 'Seema',
            viewModel: vm,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(vm.isOfflineEvaluated, isTrue);
      expect(vm.isOutdatedFallback, isFalse);
    });
  });
}
