import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kavach/core/localization/app_localizations.dart';
import 'package:kavach/data/local/app_database.dart';
import 'package:kavach/data/local/beneficiary_local_dao.dart';
import 'package:kavach/data/models/%20beneficiary_model.dart';
import 'package:kavach/data/repository/beneficiary_repository.dart';
import 'package:kavach/data/models/followup_model.dart';
import 'package:kavach/data/repository/followup_repository.dart';
import 'package:kavach/data/services/eligible_schemes_repository.dart';
import 'package:kavach/data/services/geography_service.dart';
import 'package:kavach/viewModels/Eligible_Schemes_ViewModel.dart';
import 'package:kavach/views/beneficiary_detail_screen/beneficiary_detail_screen.dart';
import 'package:kavach/views/eligible_schemes_screen/eligible_schemes_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'in_memory_db_helper.dart';

class _PreloadedLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  final AppLocalizations loc;
  const _PreloadedLocalizationsDelegate(this.loc);

  @override
  bool isSupported(Locale locale) => true;

  @override
  Future<AppLocalizations> load(Locale locale) async => loc;

  @override
  bool shouldReload(covariant LocalizationsDelegate<AppLocalizations> old) =>
      false;
}

class _FakeFollowupRepository extends FollowupRepository {
  _FakeFollowupRepository();

  @override
  Future<BeneficiaryFollowupProfile> getBeneficiaryFollowup(int beneficiaryId) async =>
      const BeneficiaryFollowupProfile(
        id: 0,
        beneficiaryCode: '',
        fullName: '',
        eligibleSchemes: [],
      );

  @override
  Future<Map<String, dynamic>> submitFollowupAction({
    required int beneficiaryId,
    required String schemeCode,
    required String status,
    String? notes,
  }) async =>
      {'success': true};
}

class _MockEligibilityAdapter implements HttpClientAdapter {
  bool isOnline;
  final Map<String, dynamic> Function(RequestOptions options) handler;

  _MockEligibilityAdapter({
    required this.isOnline,
    required this.handler,
  });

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
    final payload = handler(options);
    return ResponseBody.fromString(
      jsonEncode(payload),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

Future<AppLocalizations> _loadLoc(String lang) async {
  final loc = AppLocalizations(Locale(lang));
  await loc.load();
  return loc;
}

Future<void> _seedMasterGeography(InMemoryDatabase fakeDb) async {
  await fakeDb.insert('geo_states', {'id': 34, 'name': 'Jharkhand'});
  await fakeDb.insert('geo_states', {'id': 18, 'name': 'Assam'});

  await fakeDb.insert('geo_districts', {
    'id': 748,
    'state_id': 34,
    'name': 'Ranchi',
  });
  await fakeDb.insert('geo_districts', {
    'id': 501,
    'state_id': 18,
    'name': 'Kamrup',
  });

  await fakeDb.insert('geo_blocks', {
    'id': 6430,
    'district_id': 748,
    'name': 'Ormanjhi',
  });
  await fakeDb.insert('geo_blocks', {
    'id': 5101,
    'district_id': 501,
    'name': 'Rani',
  });

  await fakeDb.insert('geo_gram_panchayats', {
    'id': 264087,
    'block_id': 6430,
    'name': 'Chakla',
  });
  await fakeDb.insert('geo_gram_panchayats', {
    'id': 270101,
    'block_id': 5101,
    'name': 'Azara GP',
  });

  await fakeDb.insert('geo_villages', {
    'id': 601984,
    'block_id': 6430,
    'gram_panchayat_id': 264087,
    'name': 'Pausi',
    'area_type': 'Rural',
    'pincode': '835219',
  });
  await fakeDb.insert('geo_villages', {
    'id': 610200,
    'block_id': 5101,
    'gram_panchayat_id': 270101,
    'name': 'Palashbari',
    'area_type': 'Urban',
    'pincode': '781128',
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late InMemoryDatabase fakeDb;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    fakeDb = InMemoryDatabase();
    AppDatabase.instance.setDatabaseForTest(fakeDb);
    await _seedMasterGeography(fakeDb);
  });

  tearDown(() {
    AppDatabase.instance.setDatabaseForTest(null);
  });

  group('Part A: Geography Resolution & SQLite Address Persistence', () {
    test('resolves actual SQLite hierarchy names and safely rejects invalid/mismatched IDs without guessing', () async {
      final geoService = GeographyService(database: AppDatabase.instance);

      // Valid Jharkhand hierarchy
      final valid = await geoService.resolveAddressGeography(
        stateId: 34,
        districtId: 748,
        blockId: 6430,
        gramPanchayatId: 264087,
        villageId: 601984,
      );
      expect(valid.hasLocalMasterData, isTrue);
      expect(valid.stateName, 'Jharkhand');
      expect(valid.districtName, 'Ranchi');
      expect(valid.blockName, 'Ormanjhi');
      expect(valid.gramPanchayatName, 'Chakla');
      expect(valid.villageName, 'Pausi');

      // Mismatched FK (Assam district 501 under Jharkhand state 34) + nonexistent village 999999
      final invalid = await geoService.resolveAddressGeography(
        stateId: 34,
        districtId: 501,
        blockId: 6430,
        gramPanchayatId: null,
        villageId: 999999,
      );
      expect(invalid.hasLocalMasterData, isTrue);
      expect(invalid.stateName, 'Jharkhand');
      expect(invalid.districtName, isNull);
      expect(invalid.blockName, isNull);
      expect(invalid.gramPanchayatName, isNull);
      expect(invalid.villageName, isNull);
    });

    test('persists and loads full Permanent and Current addresses for newly registered offline beneficiary & after app restart', () async {
      final dao = BeneficiaryLocalDao(appDatabase: AppDatabase.instance);
      final localId = await dao.saveDraft(
        currentStep: 6,
        userId: '10',
        formData: {
          'payload': {
            'name': 'Meera Kumari',
            'gender': 'Female',
            'age': 29,
            'state_id': 34,
            'district_id': 748,
            'block_id': 6430,
            'gram_panchayat_id': 264087,
            'village_id': 601984,
            'village_name': 'Pausi',
            'post_office': 'Ormanjhi SO',
            'address_line': 'House 12, Near School',
            'pincode': '835219',
            'area_type': 'Rural',
            'same_as_permanent_address': false,
            'current_state_id': 18,
            'current_district_id': 501,
            'current_block_id': 5101,
            'current_gram_panchayat_id': 270101,
            'current_village_id': 610200,
            'current_village_name': 'Palashbari',
            'current_post_office': 'Azara PO',
            'current_address_line': 'Lane 5, Market Road',
            'current_pincode': '781128',
            'current_area_type': 'Urban',
          },
        },
      );
      await dao.submitLocally(localId);

      // Re-create repository to simulate app restart while completely offline
      final repoAfterRestart = BeneficiaryRepository();
      final details = await repoAfterRestart.getBeneficiaryDetails(-localId);

      expect(details['state_id'], 34);
      expect(details['current_state_id'], 18);
      expect(details['post_office'], 'Ormanjhi SO');
      expect(details['current_post_office'], 'Azara PO');
      expect(details['address_line'], 'House 12, Near School');
      expect(details['current_address_line'], 'Lane 5, Market Road');
      expect(details['pincode'], '835219');
      expect(details['current_pincode'], '781128');

      // Also verify list cache preserves rich detailed fields instead of overwriting them
      await repoAfterRestart.cacheSingleBeneficiary(
        BeneficiaryModel.fromJson({
          ...details,
          'id': 555,
          'beneficiary_code': 'JK-JH-2026-000555',
        }),
        fullDetails: {...details, 'id': 555, 'beneficiary_code': 'JK-JH-2026-000555'},
      );
      final afterRestartDetails = await BeneficiaryRepository().getBeneficiaryDetails(555)
          .catchError((_) async => <String, dynamic>{});
      // Offline without live dio, getBeneficiaryDetails falls back to beneficiary_details_555 cache!
      expect(afterRestartDetails['current_post_office'], 'Azara PO');
      expect(afterRestartDetails['post_office'], 'Ormanjhi SO');
    });
  });

  group('Part A & C: BeneficiaryDetailScreen Permanent & Current Address UI + Localizations', () {
    void setPhoneViewport(WidgetTester tester) {
      tester.view.physicalSize = const Size(412, 2600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
    }

    testWidgets('displays Permanent and Current Address with resolved SQLite names (never numeric IDs) when different', (tester) async {
      setPhoneViewport(tester);
      final loc = await _loadLoc('en');

      const ben = BeneficiaryModel(
        id: 77,
        beneficiaryCode: 'JK-JH-2026-000077',
        name: 'Sita Devi',
        stateId: 34,
        districtId: 748,
        blockId: 6430,
        gramPanchayatId: 264087,
        villageId: 601984,
      );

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
          home: BeneficiaryDetailScreen(
            beneficiary: ben,
            geographyService: GeographyService(database: AppDatabase.instance),
            availableDocsLoader: (_) async => const [],
            detailsLoader: (_) async => {
              'id': 77,
              'beneficiary_code': 'JK-JH-2026-000077',
              'name': 'Sita Devi',
              'gender': 'Female',
              'age': 32,
              'state_id': 34,
              'district_id': 748,
              'block_id': 6430,
              'gram_panchayat_id': 264087,
              'village_id': 601984,
              'post_office': 'Ormanjhi SO',
              'address_line': 'Ward 2',
              'pincode': '835219',
              'area_type': 'Rural',
              'same_as_permanent_address': false,
              'current_state_id': 18,
              'current_district_id': 501,
              'current_block_id': 5101,
              'current_gram_panchayat_id': 270101,
              'current_village_id': 610200,
              'current_post_office': 'Azara PO',
              'current_address_line': 'Airport Road',
              'current_pincode': '781128',
              'current_area_type': 'Urban',
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Both section headers
      expect(find.text('Permanent Address'), findsOneWidget);
      expect(find.text('Current Address'), findsOneWidget);

      // Actual resolved names from SQLite master tables
      expect(find.text('Jharkhand'), findsOneWidget);
      expect(find.text('Ranchi'), findsOneWidget);
      expect(find.text('Ormanjhi'), findsOneWidget);
      expect(find.text('Chakla'), findsOneWidget);
      expect(find.text('Pausi'), findsOneWidget);
      expect(find.text('Ormanjhi SO'), findsOneWidget);
      expect(find.text('Ward 2'), findsOneWidget);
      expect(find.text('835219'), findsOneWidget);
      expect(find.text('Rural'), findsOneWidget);

      expect(find.text('Assam'), findsOneWidget);
      expect(find.text('Kamrup'), findsOneWidget);
      expect(find.text('Rani'), findsOneWidget);
      expect(find.text('Azara GP'), findsOneWidget);
      expect(find.text('Palashbari'), findsOneWidget);
      expect(find.text('Azara PO'), findsOneWidget);
      expect(find.text('Airport Road'), findsOneWidget);
      expect(find.text('781128'), findsOneWidget);
      expect(find.text('Urban'), findsOneWidget);

      // Raw numeric IDs or "State ID" labels must NEVER appear
      expect(find.text('State ID'), findsNothing);
      expect(find.text('District ID'), findsNothing);
      expect(find.text('Block ID'), findsNothing);
      expect(find.text('Gram Panchayat ID'), findsNothing);
      expect(find.text('Village ID'), findsNothing);
      expect(find.text('34'), findsNothing);
      expect(find.text('748'), findsNothing);
      expect(find.text('6430'), findsNothing);
      expect(find.text('264087'), findsNothing);
      expect(find.text('601984'), findsNothing);
    });

    testWidgets('displays BOTH Permanent and Current sections when same_as_permanent_address is true, and never assumes current when false/null', (tester) async {
      setPhoneViewport(tester);
      final loc = await _loadLoc('en');

      const ben = BeneficiaryModel(
        id: 78,
        beneficiaryCode: 'JK-JH-2026-000078',
        name: 'Kiran Devi',
      );

      // Case 1: same_as_permanent_address = true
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
          home: BeneficiaryDetailScreen(
            beneficiary: ben,
            geographyService: GeographyService(database: AppDatabase.instance),
            availableDocsLoader: (_) async => const [],
            detailsLoader: (_) async => {
              'id': 78,
              'name': 'Kiran Devi',
              'state_id': 34,
              'district_id': 748,
              'block_id': 6430,
              'gram_panchayat_id': 264087,
              'village_id': 601984,
              'post_office': 'Ormanjhi SO',
              'address_line': 'Plot 9',
              'pincode': '835219',
              'area_type': 'Rural',
              'same_as_permanent_address': true,
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Permanent Address'), findsOneWidget);
      expect(find.text('Current Address'), findsOneWidget);
      expect(find.text('Jharkhand'), findsNWidgets(2));
      expect(find.text('Ranchi'), findsNWidgets(2));
      expect(find.text('Ormanjhi'), findsNWidgets(2));
      expect(find.text('Chakla'), findsNWidgets(2));
      expect(find.text('Pausi'), findsNWidgets(2));

      // Case 2: same_as_permanent_address omitted/false and invalid current IDs -> Current stays Not provided
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('diff-missing'),
          locale: const Locale('en'),
          supportedLocales: const [Locale('en')],
          localizationsDelegates: [
            _PreloadedLocalizationsDelegate(loc),
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: BeneficiaryDetailScreen(
            key: const ValueKey('screen-missing'),
            beneficiary: ben,
            geographyService: GeographyService(database: AppDatabase.instance),
            availableDocsLoader: (_) async => const [],
            detailsLoader: (_) async => {
              'id': 78,
              'name': 'Kiran Devi',
              'state_id': 34,
              'district_id': 748,
              'block_id': 999999, // Invalid block ID!
              'gram_panchayat_id': 264087,
              'village_id': 601984,
              'area_type': 'Rural',
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Jharkhand'), findsOneWidget);
      expect(find.text('Ranchi'), findsOneWidget);
      expect(find.text('999999'), findsNothing);
    });

    testWidgets('translates Permanent Address, Current Address, and all 9 address labels in Hindi and Assamese', (tester) async {
      setPhoneViewport(tester);

      for (final entry in {
        'hi': {
          'perm': 'स्थायी पता',
          'curr': 'वर्तमान पता',
          'state': 'राज्य',
          'dist': 'ज़िला',
          'block': 'ब्लॉक',
          'gp': 'ग्राम पंचायत',
          'village': 'गाँव',
          'po': 'डाकघर',
          'addr': 'पता',
          'pin': 'पिन कोड',
          'area': 'ग्रामीण / शहरी',
        },
        'as': {
          'perm': 'স্থায়ী ঠিকনা',
          'curr': 'বৰ্তমান ঠিকনা',
          'state': 'ৰাজ্য',
          'dist': 'জিলা',
          'block': 'ব্লক / খণ্ড',
          'gp': 'গ্ৰাম পঞ্চায়ত',
          'village': 'গাঁও',
          'po': 'ডাকঘৰ',
          'addr': 'ঠিকনা',
          'pin': "পিন ক'ড",
          'area': 'গ্ৰাম্য / চহৰীয়া',
        },
      }.entries) {
        final lang = entry.key;
        final expected = entry.value;
        final loc = await _loadLoc(lang);

        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey('loc-$lang'),
            locale: Locale(lang),
            supportedLocales: [Locale(lang)],
            localizationsDelegates: [
              _PreloadedLocalizationsDelegate(loc),
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            home: BeneficiaryDetailScreen(
              beneficiary: const BeneficiaryModel(
                id: 79,
                beneficiaryCode: 'JK-AS-01',
                name: 'Anita Das',
              ),
              geographyService: GeographyService(database: AppDatabase.instance),
              availableDocsLoader: (_) async => const [],
              detailsLoader: (_) async => {
                'id': 79,
                'name': 'Anita Das',
                'state_id': 18,
                'district_id': 501,
                'block_id': 5101,
                'gram_panchayat_id': 270101,
                'village_id': 610200,
                'same_as_permanent_address': false,
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text(expected['perm']!), findsOneWidget);
        expect(find.text(expected['curr']!), findsOneWidget);
        expect(find.text(expected['state']!), findsNWidgets(2));
        expect(find.text(expected['dist']!), findsNWidgets(2));
        expect(find.text(expected['block']!), findsNWidgets(2));
        expect(find.text(expected['gp']!), findsNWidgets(2));
        expect(find.text(expected['village']!), findsNWidgets(2));
        expect(find.text(expected['po']!), findsNWidgets(2));
        expect(find.text(expected['addr']!), findsNWidgets(2));
        expect(find.text(expected['pin']!), findsNWidgets(2));
        expect(find.text(expected['area']!), findsNWidgets(2));
        expect(find.text('Assam'), findsOneWidget);
        expect(find.text('Kamrup'), findsOneWidget);
      }
    });
  });

  group('Part B & C: EligibleSchemesScreen Always Shows Potentially Eligible Summary Card', () {
    Future<void> pumpSummaryScreen(
      WidgetTester tester, {
      required String lang,
      required bool isOnline,
      required int totalEvaluated,
      required int eligibleCount,
      required int potentialCount,
    }) async {
      tester.view.physicalSize = const Size(360, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final loc = await _loadLoc(lang);
      final eligibleList = List.generate(
        eligibleCount,
        (i) => {
          'scheme_id': 100 + i,
          'scheme_code': 'SCH-E-$i',
          'scheme_name': 'Eligible Scheme ${i + 1}',
          'eligibility_status': 'Eligible',
          'match_percent': 100.0,
          'missing_documents': const [],
        },
      );
      final potentialList = List.generate(
        potentialCount,
        (i) => {
          'scheme_id': 200 + i,
          'scheme_code': 'SCH-P-$i',
          'scheme_name': 'Potential Scheme ${i + 1}',
          'eligibility_status': 'Potentially Eligible',
          'match_percent': 100.0,
          'missing_documents': const ['Income Certificate'],
        },
      );

      final dio = Dio(BaseOptions(baseUrl: 'https://example.test/api/mobile/user'));
      dio.httpClientAdapter = _MockEligibilityAdapter(
        isOnline: isOnline,
        handler: (_) => {
          'success': true,
          'data': {
            'summary': {
              'total_evaluated': totalEvaluated,
              'eligible_count': eligibleCount,
              'potential_count': potentialCount,
            },
            'eligible_schemes': eligibleList,
            'potentially_eligible_schemes': potentialList,
          },
        },
      );

      if (!isOnline) {
        await fakeDb.insert('eligibility_cache', {
          'beneficiary_id': 888,
          'data': jsonEncode({
            'summary': {
              'total_evaluated': totalEvaluated,
              'eligible_count': eligibleCount,
              'potential_count': potentialCount,
            },
            'eligible_schemes': eligibleList,
            'potentially_eligible_schemes': potentialList,
          }),
          'cached_at': '2026-12-04T00:00:00Z',
        });
      }

      final repo = EligibleSchemesRepository(
        dio: dio,
        appDatabase: AppDatabase.instance,
        followupRepository: _FakeFollowupRepository(),
        allowRemoteCatalogFallback: false,
      );
      final vm = EligibleSchemesViewModel(repository: repo);

      await tester.pumpWidget(
        MaterialApp(
          key: ValueKey('elig-$lang-$isOnline-$potentialCount'),
          locale: Locale(lang),
          supportedLocales: [Locale(lang)],
          localizationsDelegates: [
            _PreloadedLocalizationsDelegate(loc),
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: EligibleSchemesScreen(
            beneficiaryId: 888,
            beneficiaryName: 'avsnsj',
            viewModel: vm,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Dismiss/bypass Already Applied survey when eligible > 0 so summary cards render
      final submitBtn = find.textContaining('Submit');
      if (submitBtn.evaluate().isNotEmpty) {
        await tester.tap(submitBtn.first);
        await tester.pumpAndSettle();
      }
    }

    testWidgets('shows Evaluated, Eligible, and Potentially Eligible cards when potential count is 0 (online)', (tester) async {
      await pumpSummaryScreen(
        tester,
        lang: 'en',
        isOnline: true,
        totalEvaluated: 103,
        eligibleCount: 21,
        potentialCount: 0,
      );

      final summaryRow = find.byType(IntrinsicHeight);
      expect(find.descendant(of: summaryRow, matching: find.text('Evaluated')), findsOneWidget);
      expect(find.descendant(of: summaryRow, matching: find.text('Eligible')), findsOneWidget);
      expect(find.descendant(of: summaryRow, matching: find.text('Potentially Eligible')), findsOneWidget);
      expect(find.descendant(of: summaryRow, matching: find.text('103')), findsOneWidget);
      expect(find.descendant(of: summaryRow, matching: find.text('21')), findsOneWidget);
      expect(find.descendant(of: summaryRow, matching: find.text('0')), findsOneWidget);
    });

    testWidgets('shows all 3 cards when potential count > 0 in offline mode too', (tester) async {
      await pumpSummaryScreen(
        tester,
        lang: 'en',
        isOnline: false,
        totalEvaluated: 103,
        eligibleCount: 0,
        potentialCount: 4,
      );

      expect(find.text('Evaluated'), findsOneWidget);
      expect(find.text('Eligible'), findsOneWidget);
      expect(find.text('Potentially Eligible'), findsOneWidget);
      expect(find.text('103'), findsOneWidget);
      expect(find.text('0'), findsOneWidget);
      expect(find.text('4'), findsOneWidget);
    });

    testWidgets('translates all 3 summary cards cleanly in Hindi and Assamese when potential is 0 without overflow', (tester) async {
      await pumpSummaryScreen(
        tester,
        lang: 'hi',
        isOnline: true,
        totalEvaluated: 103,
        eligibleCount: 0,
        potentialCount: 0,
      );
      expect(find.text('मूल्यांकित'), findsOneWidget);
      expect(find.text('पात्र'), findsOneWidget);
      expect(find.text('संभावित पात्र'), findsOneWidget);
      expect(find.text('103'), findsOneWidget);

      await pumpSummaryScreen(
        tester,
        lang: 'as',
        isOnline: true,
        totalEvaluated: 103,
        eligibleCount: 0,
        potentialCount: 0,
      );
      expect(find.text('মূল্যায়িত'), findsOneWidget);
      expect(find.text('যোগ্য'), findsOneWidget);
      expect(find.text('সম্ভাব্য যোগ্য'), findsOneWidget);
      expect(find.text('103'), findsOneWidget);
    });
  });
}
