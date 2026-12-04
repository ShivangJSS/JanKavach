import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kavach/core/localization/app_localizations.dart';
import 'package:kavach/data/local/app_database.dart';
import 'package:kavach/data/models/eligible_scheme_model.dart';
import 'package:kavach/data/models/followup_model.dart';
import 'package:kavach/data/models/pending_document_summary.dart';
import 'package:kavach/data/repository/followup_repository.dart';
import 'package:kavach/data/services/eligible_schemes_repository.dart';
import 'package:kavach/data/services/storage_service.dart';
import 'package:kavach/viewModels/Eligible_Schemes_ViewModel.dart';
import 'package:kavach/views/eligible_schemes_screen/eligible_schemes_screen.dart';
import 'package:kavach/views/eligible_schemes_screen/pending_documents_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'in_memory_db_helper.dart';

class _PreloadedLocDelegate extends LocalizationsDelegate<AppLocalizations> {
  final AppLocalizations loc;
  const _PreloadedLocDelegate(this.loc);

  @override
  bool isSupported(Locale locale) => true;

  @override
  Future<AppLocalizations> load(Locale locale) async => loc;

  @override
  bool shouldReload(covariant LocalizationsDelegate<AppLocalizations> old) =>
      false;
}

class _FakeFollowupRepository extends FollowupRepository {
  @override
  Future<BeneficiaryFollowupProfile> getBeneficiaryFollowup(
    int beneficiaryId,
  ) async =>
      const BeneficiaryFollowupProfile(
        id: 0,
        beneficiaryCode: '',
        fullName: '',
        eligibleSchemes: [],
      );
}

class _MockAdapter implements HttpClientAdapter {
  bool isOnline;
  final Map<String, dynamic> Function(RequestOptions options) handler;

  _MockAdapter({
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late InMemoryDatabase fakeDb;
  late Map<String, AppLocalizations> preloadedLocs;

  setUpAll(() async {
    final locEn = AppLocalizations(const Locale('en'));
    final locHi = AppLocalizations(const Locale('hi'));
    final locAs = AppLocalizations(const Locale('as'));
    await Future.wait([locEn.load(), locHi.load(), locAs.load()]);
    preloadedLocs = {'en': locEn, 'hi': locHi, 'as': locAs};
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    fakeDb = InMemoryDatabase();
    AppDatabase.instance.setDatabaseForTest(fakeDb);
  });

  tearDown(() {
    AppDatabase.instance.setDatabaseForTest(null);
  });

  group('PendingDocumentsAggregator Unit Tests', () {
    test('counts Income Certificate missing in 3 schemes ONCE and attaches all 3 affected schemes', () {
      final schemes = [
        EligibleSchemeModel.fromJson({
          'scheme_id': 1,
          'scheme_code': 'SCH-1',
          'scheme_name': 'Post Matric Scholarship',
          'eligibility_status': 'Potentially Eligible',
          'match_percent': 100,
          'department_name': 'Education',
          'documents': {
            'available_documents': [],
            'missing_documents': [
              {
                'document_type_id': 14,
                'code': 'INCOME_CERT',
                'document_name': 'Income Certificate',
                'is_mandatory': true,
              },
            ],
          },
        }),
        EligibleSchemeModel.fromJson({
          'scheme_id': 2,
          'scheme_code': 'SCH-2',
          'scheme_name': 'State Housing Aid',
          'eligibility_status': 'Potentially Eligible',
          'match_percent': 100,
          'department_name': 'Housing',
          'documents': {
            'available_documents': [],
            'missing_documents': [
              {
                'document_type_id': 14,
                'code': 'INCOME_CERT',
                'document_name': 'Income Certificate',
                'is_mandatory': true,
              },
            ],
          },
        }),
        EligibleSchemeModel.fromJson({
          'scheme_id': 3,
          'scheme_code': 'SCH-3',
          'scheme_name': 'Marriage Assistance Scheme',
          'eligibility_status': 'Eligible',
          'match_percent': 100,
          'department_name': 'Women & Child',
          'missing_documents': ['Income Certificate'],
        }),
      ];

      final groups = PendingDocumentsAggregator.aggregate(schemes: schemes);
      expect(groups.length, 1);
      expect(groups.first.canonicalKey, 'code:INCOME_CERT');
      expect(groups.first.documentName, 'Income Certificate');
      expect(groups.first.schemes.length, 3);
      expect(
        groups.first.schemes.map((s) => s.schemeCode).toList(),
        equals(['SCH-1', 'SCH-2', 'SCH-3']),
      );
    });

    test('collapses duplicate aliases (BANK_PASSBOOK / BANK_PASS_BOOK / BANK_DETAILS) and excludes optional, available, and uploaded documents', () {
      final schemes = [
        EligibleSchemeModel.fromJson({
          'scheme_id': 10,
          'scheme_code': 'SCH-10',
          'scheme_name': 'Scheme Ten',
          'eligibility_status': 'Potentially Eligible',
          'match_percent': 100,
          'documents': {
            'available_documents': [
              {
                'document_type_id': 1,
                'code': 'AADHAAR',
                'document_name': 'Aadhaar Card',
                'is_mandatory': true,
              },
            ],
            'missing_documents': [
              {
                'document_type_id': 17,
                'code': 'BANK_PASSBOOK',
                'document_name': 'Bank Passbook',
                'is_mandatory': true,
              },
              {
                'document_type_id': 99,
                'code': 'BANK_PASS_BOOK',
                'document_name': 'Bank Pass Book',
                'is_mandatory': true,
              },
              {
                'document_type_id': 4,
                'code': 'PHOTO',
                'document_name': 'Passport Size Photograph',
                'is_mandatory': false, // optional -> must be excluded
              },
              {
                'document_type_id': 14,
                'code': 'INCOME_CERT',
                'document_name': 'Income Certificate',
                'is_mandatory': true,
              },
            ],
          },
        }),
        EligibleSchemeModel.fromJson({
          'scheme_id': 11,
          'scheme_code': 'SCH-11',
          'scheme_name': 'Scheme Eleven',
          'eligibility_status': 'Potentially Eligible',
          'match_percent': 100,
          'documents': {
            'available_documents': [],
            'missing_documents': [
              {
                'document_type_id': 17,
                'code': 'BANK_DETAILS',
                'document_name': 'Bank Account Details',
                'is_mandatory': true,
              },
              {
                'document_type_id': 1,
                'code': 'AADHAAR',
                'document_name': 'Aadhaar Card',
                'is_mandatory': true, // available in scheme 10 -> excluded
              },
            ],
          },
        }),
      ];

      // Uploaded Income Certificate (Verified) + Rejected Caste Cert
      final uploaded = [
        {
          'document_type_id': 14,
          'code': 'INCOME_CERT',
          'document_name': 'Income Certificate',
          'verification_status': 'Verified',
        },
        {
          'document_type_id': 15,
          'code': 'CASTE_CERT',
          'document_name': 'Caste Certificate',
          'verification_status': 'Rejected',
        },
      ];

      final groups = PendingDocumentsAggregator.aggregate(
        schemes: schemes,
        uploadedDocuments: uploaded,
      );

      // Only Bank Account Details remains pending (counted once across both schemes!)
      expect(groups.length, 1);
      expect(groups.first.code, 'BANK_DETAILS');
      expect(groups.first.documentName, 'Bank Account Details');
      expect(groups.first.schemes.length, 2);
      expect(
        groups.first.schemes.map((s) => s.schemeCode).toList(),
        equals(['SCH-10', 'SCH-11']),
      );
    });
  });

  group('EligibleSchemesScreen Documents Pending Card & Detail View Parity', () {
    Map<String, dynamic> buildSampleApiResponse() {
      return {
        'success': true,
        'data': {
          'summary': {
            'total_evaluated': 103,
            'eligible_count': 1,
            'potential_count': 2,
          },
          'eligible_schemes': [
            {
              'scheme_id': 201,
              'scheme_code': 'SCH-201',
              'scheme_name': 'Scheme Alpha',
              'eligibility_status': 'Eligible',
              'match_percent': 100.0,
              'department_name': 'Welfare',
              'application_mode': 'Online',
              'documents': {
                'available_documents': [
                  {
                    'document_type_id': 1,
                    'code': 'AADHAAR',
                    'document_name': 'Aadhaar Card',
                    'is_mandatory': true,
                  },
                ],
                'missing_documents': [
                  {
                    'document_type_id': 14,
                    'code': 'INCOME_CERT',
                    'document_name': 'Income Certificate',
                    'is_mandatory': true,
                  },
                  {
                    'document_type_id': 4,
                    'code': 'PHOTO',
                    'document_name': 'Passport Size Photograph',
                    'is_mandatory': false,
                  },
                ],
              },
            },
          ],
          'potentially_eligible_schemes': [
            {
              'scheme_id': 202,
              'scheme_code': 'SCH-202',
              'scheme_name': 'Scheme Beta',
              'eligibility_status': 'Potentially Eligible',
              'match_percent': 100.0,
              'department_name': 'Education',
              'application_mode': 'Offline',
              'documents': {
                'available_documents': [],
                'missing_documents': [
                  {
                    'document_type_id': 14,
                    'code': 'INCOME_CERT',
                    'document_name': 'Income Certificate',
                    'is_mandatory': true,
                  },
                  {
                    'document_type_id': 17,
                    'code': 'BANK_PASSBOOK',
                    'document_name': 'Bank Passbook',
                    'is_mandatory': true,
                  },
                ],
              },
            },
            {
              'scheme_id': 203,
              'scheme_code': 'SCH-203',
              'scheme_name': 'Scheme Gamma',
              'eligibility_status': 'Potentially Eligible',
              'match_percent': 100.0,
              'department_name': 'Housing',
              'application_mode': 'Both',
              'documents': {
                'available_documents': [],
                'missing_documents': [
                  {
                    'document_type_id': 14,
                    'code': 'INCOME_CERT',
                    'document_name': 'Income Certificate',
                    'is_mandatory': true,
                  },
                ],
              },
            },
          ],
        },
      };
    }

    Future<void> pumpEligibleScreen(
      WidgetTester tester, {
      required String lang,
      required bool isOnline,
    }) async {
      tester.view.physicalSize = const Size(520, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await StorageService.markAppliedSurveyCompleted(701, true);
      final payload = buildSampleApiResponse();

      final dio = Dio(BaseOptions(baseUrl: 'https://example.test/api/mobile/user'));
      dio.httpClientAdapter = _MockAdapter(
        isOnline: isOnline,
        handler: (_) => payload,
      );

      if (!isOnline) {
        await fakeDb.insert('eligibility_cache', {
          'beneficiary_id': 701,
          'data': jsonEncode(payload),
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
          key: ValueKey('pending-$lang-$isOnline'),
          locale: Locale(lang),
          supportedLocales: [Locale(lang)],
          localizationsDelegates: [
            _PreloadedLocDelegate(preloadedLocs[lang]!),
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: EligibleSchemesScreen(
            beneficiaryId: 701,
            beneficiaryName: 'Sunny',
            viewModel: vm,
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('online & offline show identical unique Documents Pending count (2) and clickable detail view with all 3 affected schemes', (tester) async {
      // 1. Online check
      await pumpEligibleScreen(tester, lang: 'en', isOnline: true);

      expect(find.text('Documents Pending'), findsOneWidget);
      // 2 unique mandatory documents: Income Certificate (across 3 schemes) + Bank Account Details (across 1 scheme)
      // Optional Passport Size Photograph & Available Aadhaar Card are excluded.
      expect(find.text('2'), findsWidgets);

      // Tap Documents Pending card -> opens PendingDocumentsScreen
      await tester.tap(find.text('Documents Pending'));
      await tester.pumpAndSettle();

      expect(find.byType(PendingDocumentsScreen), findsOneWidget);
      expect(find.text('Income Certificate'), findsOneWidget);
      expect(find.text('Bank Account Details'), findsOneWidget);
      expect(find.text('Passport Size Photograph'), findsNothing);
      expect(find.text('Aadhaar Card'), findsNothing);
      expect(find.text('Required in 3 scheme(s)'), findsOneWidget);
      expect(find.text('Required in 1 scheme(s)'), findsOneWidget);
      expect(find.text('Scheme Alpha'), findsOneWidget);
      expect(find.text('Scheme Beta'), findsNWidgets(2));
      expect(find.text('Scheme Gamma'), findsOneWidget);

      // 2. Offline check with uploaded Income Certificate in SQLite -> count refreshes cleanly to 1 (Bank Account Details)
      await fakeDb.insert('beneficiary_documents_cache', {
        'id': 50,
        'beneficiary_id': 701,
        'document_type_id': 14,
        'code': 'INCOME_CERT',
        'document_name': 'Income Certificate',
        'verification_status': 'Pending',
        'data': jsonEncode({
          'id': 50,
          'document_type_id': 14,
          'code': 'INCOME_CERT',
          'document_name': 'Income Certificate',
          'verification_status': 'Pending',
        }),
        'cached_at': '2026-12-04T00:00:00Z',
      });

      await pumpEligibleScreen(tester, lang: 'en', isOnline: false);
      expect(find.text('Documents Pending'), findsOneWidget);
      await tester.tap(find.text('Documents Pending'));
      await tester.pumpAndSettle();

      expect(find.text('Bank Account Details'), findsOneWidget);
      expect(find.text('Income Certificate'), findsNothing);
    });

    testWidgets('translates Documents Pending card and detail view cleanly in Hindi and Assamese', (tester) async {
      // Hindi
      await pumpEligibleScreen(tester, lang: 'hi', isOnline: true);
      expect(find.text('लंबित दस्तावेज़'), findsOneWidget);
      await tester.tap(find.text('लंबित दस्तावेज़'));
      await tester.pumpAndSettle();
      expect(find.text('आय प्रमाण पत्र'), findsOneWidget);
      expect(find.text('बैंक खाता विवरण'), findsOneWidget);
      expect(find.text('3 योजना(ओं) में आवश्यक'), findsOneWidget);

      // Assamese
      await pumpEligibleScreen(tester, lang: 'as', isOnline: true);
      expect(find.text('বাকী থকা নথিপত্ৰ'), findsOneWidget);
      await tester.tap(find.text('বাকী থকা নথিপত্ৰ'));
      await tester.pumpAndSettle();
      expect(find.text('উপাৰ্জনৰ প্ৰমাণপত্ৰ'), findsOneWidget);
      expect(find.text('বেংক একাউণ্টৰ বিৱৰণ'), findsOneWidget);
      expect(find.text('3টা আঁচনিত প্ৰয়োজনীয়'), findsOneWidget);
    });
  });
}
