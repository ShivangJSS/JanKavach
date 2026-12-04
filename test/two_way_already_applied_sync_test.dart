import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kavach/core/localization/app_localizations.dart';
import 'package:kavach/data/models/followup_model.dart';
import 'package:kavach/data/repository/followup_repository.dart';
import 'package:kavach/data/services/eligible_schemes_repository.dart';
import 'package:kavach/data/services/storage_service.dart';
import 'package:kavach/viewModels/Eligible_Schemes_ViewModel.dart';
import 'package:kavach/viewModels/followup_viewmodel.dart';
import 'package:kavach/views/eligible_schemes_screen/eligible_schemes_screen.dart';
import 'package:kavach/views/followup/beneficiary_followup_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _PreloadedLocalizationsDelegate extends LocalizationsDelegate<AppLocalizations> {
  final AppLocalizations localizations;
  const _PreloadedLocalizationsDelegate(this.localizations);

  @override
  bool isSupported(Locale locale) => true;

  @override
  Future<AppLocalizations> load(Locale locale) =>
      SynchronousFuture<AppLocalizations>(localizations);

  @override
  bool shouldReload(_PreloadedLocalizationsDelegate old) => false;
}

late AppLocalizations _enLocalizations;

Widget _wrapTestApp(Widget child) {
  return MaterialApp(
    locale: const Locale('en'),
    supportedLocales: const [Locale('en'), Locale('hi'), Locale('as')],
    localizationsDelegates: [
      _PreloadedLocalizationsDelegate(_enLocalizations),
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    home: child,
  );
}

class _ServerSchemeMeta {
  final int schemeId;
  final String schemeCode;
  final String schemeName;

  const _ServerSchemeMeta({
    required this.schemeId,
    required this.schemeCode,
    required this.schemeName,
  });
}

class _InMemoryFollowupState {
  String status;
  String? pendingReason;
  String? notes;
  num receivedAmount;
  String? benefitReceivedDate;

  _InMemoryFollowupState({
    this.status = 'Pending',
    this.pendingReason = 'Not applied yet',
    this.notes,
    this.receivedAmount = 0,
    this.benefitReceivedDate,
  });
}

/// Simulates the live JanKavach PHP backend database (`beneficiary_scheme_matches` +
/// `mobile_scheme_followups`) for both Mobile API and Web Admin mutations.
class _SimulatedBackendFollowupRepo extends FollowupRepository {
  bool isOffline = false;
  final int beneficiaryId = 349;
  final String beneficiaryCode = 'JK-WB-2026-000349';

  final List<_ServerSchemeMeta> eligibleSchemes = const [
    _ServerSchemeMeta(schemeId: 8, schemeCode: 'JK-SCH-0008', schemeName: 'Scheme A'),
    _ServerSchemeMeta(schemeId: 16, schemeCode: 'JK-SCH-0016', schemeName: 'Scheme B'),
    _ServerSchemeMeta(schemeId: 32, schemeCode: 'JK-SCH-0032', schemeName: 'Scheme C'),
    _ServerSchemeMeta(schemeId: 46, schemeCode: 'JK-SCH-0046', schemeName: 'Scheme D'),
    _ServerSchemeMeta(schemeId: 60, schemeCode: 'JK-SCH-0060', schemeName: 'Scheme E (Genuine Benefit)'),
  ];

  final Map<int, _ServerSchemeMeta> _byId = {};
  final Map<String, int> _codeToId = {};
  final Map<int, _InMemoryFollowupState> dbFollowups = {};
  final List<RecordFollowupPayload> recordedPayloads = [];

  _SimulatedBackendFollowupRepo() {
    for (final s in eligibleSchemes) {
      _byId[s.schemeId] = s;
      _codeToId[s.schemeCode] = s.schemeId;
    }
  }

  /// Simulates Web Admin toggling schemes in MatchingController::saveAlreadyApplied()
  /// (exact behavior of MobileFollowupService::syncAlreadyAppliedSchemes).
  void simulateWebAdminSetAlreadyApplied(Set<String> selectedCodes) {
    for (final s in eligibleSchemes) {
      final existing = dbFollowups[s.schemeId];
      // Preserve genuine benefit-received records!
      if (existing != null &&
          isGenuineBenefitRecord(
            status: existing.status,
            notes: existing.notes,
            receivedAmount: existing.receivedAmount,
          )) {
        continue;
      }

      if (selectedCodes.contains(s.schemeCode)) {
        dbFollowups[s.schemeId] = _InMemoryFollowupState(
          status: 'Complete',
          pendingReason: null,
          notes: kAlreadyAppliedNotes,
          receivedAmount: 0.0,
          benefitReceivedDate: '2026-12-02',
        );
      } else if (existing != null &&
          isAlreadyAppliedRecord(
            status: existing.status,
            notes: existing.notes,
            receivedAmount: existing.receivedAmount,
          )) {
        dbFollowups[s.schemeId] = _InMemoryFollowupState(
          status: 'Pending',
          pendingReason: 'Not applied yet',
          notes: 'Already applied status cleared by admin',
          receivedAmount: 0.0,
          benefitReceivedDate: null,
        );
      }
    }
  }

  void seedGenuineBenefitReceived(String schemeCode, {num amount = 30000}) {
    final sid = _codeToId[schemeCode]!;
    dbFollowups[sid] = _InMemoryFollowupState(
      status: 'Complete',
      pendingReason: null,
      notes: 'Financial assistance of Rs. $amount credited.',
      receivedAmount: amount,
      benefitReceivedDate: '2026-11-25',
    );
  }

  DioException _offlineError(String path) => DioException(
        requestOptions: RequestOptions(path: path),
        type: DioExceptionType.connectionError,
        message: 'No internet connection',
      );

  @override
  Future<FollowupDashboardData> getDashboardMetrics() async {
    if (isOffline) throw _offlineError('/followup/dashboard');
    int completeCount = 0;
    int pendingCount = 0;
    for (final s in eligibleSchemes) {
      final fu = dbFollowups[s.schemeId];
      if (fu?.status == 'Complete') {
        completeCount++;
      } else {
        pendingCount++;
      }
    }
    return FollowupDashboardData(
      totalUsersRegistered: 1,
      totalApplied: 0,
      pending: pendingCount,
      complete: completeCount,
      notAppliedYet: pendingCount,
      applicationPending: 0,
      documentIssue: 0,
      verificationPending: 0,
      overdue: 0,
      today: 0,
      upcoming: 0,
    );
  }

  @override
  Future<BeneficiaryFollowupProfile> getBeneficiaryFollowup(int bId) async {
    if (isOffline) throw _offlineError('/followup/beneficiaries/$bId');
    return BeneficiaryFollowupProfile(
      id: bId,
      beneficiaryCode: beneficiaryCode,
      fullName: 'Sita Devi',
      eligibleSchemes: eligibleSchemes.map((s) {
        final fu = dbFollowups[s.schemeId];
        return BeneficiaryEligibleSchemeFollowup(
          schemeId: s.schemeId,
          schemeCode: s.schemeCode,
          schemeName: s.schemeName,
          requiredDocuments: const [],
          followup: fu == null
              ? const SchemeFollowupDetail(
                  id: null,
                  status: 'Pending',
                  pendingReason: 'Not applied yet',
                )
              : SchemeFollowupDetail(
                  id: 500 + s.schemeId,
                  status: fu.status,
                  pendingReason: fu.pendingReason,
                  notes: fu.notes,
                  receivedAmount: fu.receivedAmount,
                  benefitReceivedDate: fu.benefitReceivedDate,
                ),
        );
      }).toList(),
    );
  }

  @override
  Future<FollowupRegisterResponse> getRegister({
    int page = 1,
    int perPage = 20,
    String status = 'all',
    String? search,
    String? pendingReason,
    String dueFilter = 'all',
  }) async {
    if (isOffline) throw _offlineError('/followup/register');
    final items = <FollowupRegisterItem>[];
    for (final s in eligibleSchemes) {
      final fu = dbFollowups[s.schemeId];
      final effectiveStatus = fu?.status ?? 'Pending';
      if (status != 'all' && effectiveStatus != status) continue;
      items.add(
        FollowupRegisterItem(
          followupId: fu == null ? null : 500 + s.schemeId,
          beneficiaryId: beneficiaryId,
          beneficiaryCode: beneficiaryCode,
          beneficiaryName: 'Sita Devi',
          schemeId: s.schemeId,
          schemeCode: s.schemeCode,
          schemeName: s.schemeName,
          eligibilityStatus: 'Eligible',
          status: effectiveStatus,
          pendingReason: fu?.pendingReason ?? 'Not applied yet',
          notes: fu?.notes,
          receivedAmount: fu?.receivedAmount ?? 0.0,
          benefitReceivedDate: fu?.benefitReceivedDate,
        ),
      );
    }
    return FollowupRegisterResponse(
      items: items,
      currentPage: 1,
      totalItems: items.length,
      totalPages: 1,
    );
  }

  @override
  Future<Map<String, dynamic>> recordFollowup(RecordFollowupPayload payload) async {
    if (isOffline) throw _offlineError('/followup/record');
    recordedPayloads.add(payload);

    final status = payload.status;
    dbFollowups[payload.schemeId] = _InMemoryFollowupState(
      status: status,
      pendingReason: status == 'Pending' ? (payload.pendingReason ?? 'Not applied yet') : null,
      notes: payload.notes,
      receivedAmount: payload.receivedAmount ?? 0.0,
      benefitReceivedDate: status == 'Complete' ? payload.benefitReceivedDate : null,
    );
    return {'status': status};
  }
}

class _FakeEligibilityAdapter implements HttpClientAdapter {
  final _SimulatedBackendFollowupRepo backend;

  _FakeEligibilityAdapter(this.backend);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (backend.isOffline) {
      throw DioException(
        requestOptions: options,
        type: DioExceptionType.connectionError,
        message: 'No internet connection',
      );
    }

    final payload = {
      'success': true,
      'message': 'Eligible schemes fetched successfully.',
      'data': {
        'beneficiary': {
          'id': backend.beneficiaryId,
          'beneficiary_code': backend.beneficiaryCode,
          'name': 'Sita Devi',
          'gender': 'Female',
          'age': 35,
          'state_id': 36,
          'area_type': 'Rural',
        },
        'summary': {
          'total_evaluated': 90,
          'eligible_count': backend.eligibleSchemes.length,
          'potential_count': 0,
        },
        // Intentionally matches backend EligibleSchemesService behavior:
        // eligible-schemes endpoint returns beneficiary_scheme_matches without followup tracking!
        'eligible_schemes': backend.eligibleSchemes
            .map((s) => {
                  'scheme_id': s.schemeId,
                  'scheme_code': s.schemeCode,
                  'scheme_name': s.schemeName,
                  'eligibility_status': 'Eligible',
                  'match_percent': 100.0,
                  'missing_documents': <String>[],
                })
            .toList(),
      },
    };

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
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    _enLocalizations = AppLocalizations(const Locale('en'));
    await _enLocalizations.load();
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Two-Way Already Applied Scheme Synchronization', () {
    testWidgets(
      'Scenarios 1-7 & Genuine Benefit Guard: Mobile <-> Web Admin sync lifecycle',
      (tester) async {
        tester.view.physicalSize = const Size(900, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final backend = _SimulatedBackendFollowupRepo();
        // Seed Scheme E as a genuine benefit-received completion (NOT already-applied)
        backend.seedGenuineBenefitReceived('JK-SCH-0060', amount: 30000);

        final dio = Dio(BaseOptions(baseUrl: 'https://example.test/api/mobile/user'));
        dio.httpClientAdapter = _FakeEligibilityAdapter(backend);

        final eligibilityRepo = EligibleSchemesRepository(
          dio: dio,
          followupRepository: backend,
          allowRemoteCatalogFallback: false,
        );
        final viewModel = EligibleSchemesViewModel(repository: eligibilityRepo);

        // Open EligibleSchemesScreen for the first time
        await tester.pumpWidget(
          _wrapTestApp(
            EligibleSchemesScreen(
              beneficiaryId: backend.beneficiaryId,
              beneficiaryName: 'Sita Devi',
              beneficiaryDetails: {
                'id': backend.beneficiaryId,
                'beneficiary_code': backend.beneficiaryCode,
                'name': 'Sita Devi',
                'gender': 'Female',
                'age': 35,
                'state_id': 36,
                'area_type': 'Rural',
              },
              viewModel: viewModel,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // First load shows survey checklist, with Scheme E locked as Benefit Received
        expect(find.text('Have you already applied for any of these schemes?'), findsOneWidget);
        expect(find.text('Benefit Received'), findsOneWidget);

        // ============================================================
        // SCENARIO 1: Mobile selects Scheme A & Scheme B -> Backend & Web see both
        // ============================================================
        await tester.tap(find.text('Scheme A'));
        await tester.tap(find.text('Scheme B'));
        await tester.pump();

        await tester.tap(find.text('Submit (2 Applied)'));
        await tester.pumpAndSettle();

        expect(backend.dbFollowups[8]?.status, 'Complete');
        expect(backend.dbFollowups[8]?.notes, kAlreadyAppliedNotes);
        expect(backend.dbFollowups[16]?.status, 'Complete');
        expect(backend.dbFollowups[16]?.notes, kAlreadyAppliedNotes);
        expect(
          await StorageService.getAppliedSchemeCodes(backend.beneficiaryId, backend.beneficiaryCode),
          equals({'JK-SCH-0008', 'JK-SCH-0016'}),
        );

        // ============================================================
        // SCENARIO 2: Web Admin ADDS Scheme C -> Mobile refresh shows A, B, C selected
        // ============================================================
        backend.simulateWebAdminSetAlreadyApplied({'JK-SCH-0008', 'JK-SCH-0016', 'JK-SCH-0032'});

        await tester.runAsync(() => viewModel.checkEligibility(backend.beneficiaryId));
        await tester.pumpAndSettle();

        expect(
          await StorageService.getAppliedSchemeCodes(backend.beneficiaryId, backend.beneficiaryCode),
          equals({'JK-SCH-0008', 'JK-SCH-0016', 'JK-SCH-0032'}),
        );
        expect(find.text('3 scheme(s) already applied (excluded from follow-up)'), findsOneWidget);

        // ============================================================
        // SCENARIO 3 & 4: Web Admin REMOVES Scheme A & B, ADDS Scheme D
        // Backend now has ONLY {Scheme C, Scheme D} (+ genuine Benefit Scheme E)
        // Mobile refresh MUST replace local cache completely (no merge!)
        // ============================================================
        backend.simulateWebAdminSetAlreadyApplied({'JK-SCH-0032', 'JK-SCH-0046'});

        await tester.runAsync(() => viewModel.checkEligibility(backend.beneficiaryId));
        await tester.pumpAndSettle();

        expect(
          await StorageService.getAppliedSchemeCodes(backend.beneficiaryId, backend.beneficiaryCode),
          equals({'JK-SCH-0032', 'JK-SCH-0046'}),
        );
        expect(find.text('2 scheme(s) already applied (excluded from follow-up)'), findsOneWidget);

        // Verify Scheme A & Scheme B reappeared in Eligible Schemes list while Scheme C & D are hidden
        expect(find.text('Scheme A'), findsOneWidget);
        expect(find.text('Scheme B'), findsOneWidget);
        expect(find.text('Scheme C'), findsNothing);
        expect(find.text('Scheme D'), findsNothing);

        // Genuine Benefit Received record (Scheme E) MUST remain preserved in DB!
        expect(backend.dbFollowups[60]?.status, 'Complete');
        expect(backend.dbFollowups[60]?.receivedAmount, 30000);
        expect(backend.dbFollowups[60]?.notes, contains('30000'));

        // ============================================================
        // SCENARIO 7: Repeated refreshes do NOT restore old {A, B} selections
        // ============================================================
        await tester.runAsync(() => viewModel.checkEligibility(backend.beneficiaryId));
        await tester.pumpAndSettle();
        await tester.runAsync(() => viewModel.checkEligibility(backend.beneficiaryId));
        await tester.pumpAndSettle();

        expect(
          await StorageService.getAppliedSchemeCodes(backend.beneficiaryId, backend.beneficiaryCode),
          equals({'JK-SCH-0032', 'JK-SCH-0046'}),
        );
        expect(find.text('Scheme A'), findsOneWidget);
        expect(find.text('Scheme C'), findsNothing);

        // ============================================================
        // SCENARIO 5: Mobile goes offline -> cached state {C, D} remains available
        // ============================================================
        backend.isOffline = true;
        await tester.runAsync(
          () => viewModel.checkEligibility(
            backend.beneficiaryId,
            beneficiaryProfile: {
              'id': backend.beneficiaryId,
              'beneficiary_code': backend.beneficiaryCode,
              'name': 'Sita Devi',
              'gender': 'Female',
              'age': 35,
              'state_id': 36,
              'area_type': 'Rural',
            },
          ),
        );
        await tester.pumpAndSettle();

        expect(viewModel.didSyncAppliedFromServer, isFalse);
        expect(viewModel.syncedAppliedSchemeCodes, equals({'JK-SCH-0032', 'JK-SCH-0046'}));
        expect(
          await StorageService.getAppliedSchemeCodes(backend.beneficiaryId, backend.beneficiaryCode),
          equals({'JK-SCH-0032', 'JK-SCH-0046'}),
        );

        // ============================================================
        // SCENARIO 6: While offline, Web Admin removes Scheme C & D and adds Scheme A.
        // Mobile reconnects and refreshes -> server {A} replaces stale cache {C, D}!
        // ============================================================
        backend.simulateWebAdminSetAlreadyApplied({'JK-SCH-0008'});
        backend.isOffline = false;

        await tester.runAsync(() => viewModel.checkEligibility(backend.beneficiaryId));
        await tester.pumpAndSettle();

        expect(
          await StorageService.getAppliedSchemeCodes(backend.beneficiaryId, backend.beneficiaryCode),
          equals({'JK-SCH-0008'}),
        );
        expect(find.text('1 scheme(s) already applied (excluded from follow-up)'), findsOneWidget);
        // Scheme A is now excluded; Schemes B, C, D are back in Eligible list!
        expect(find.text('Scheme A'), findsNothing);
        expect(find.text('Scheme B'), findsOneWidget);
        expect(find.text('Scheme C'), findsOneWidget);
        expect(find.text('Scheme D'), findsOneWidget);

        // ============================================================
        // ALSO verify Mobile unchecking Scheme A & checking Scheme B reverts Scheme A on server
        // without touching genuine Benefit Received (Scheme E)!
        // ============================================================
        await tester.tap(find.text('Change'));
        await tester.pumpAndSettle();

        await tester.tap(find.text('Scheme A')); // uncheck A
        await tester.tap(find.text('Scheme B')); // check B
        await tester.pump();
        await tester.tap(find.text('Submit (1 Applied)'));
        await tester.pumpAndSettle();

        expect(backend.dbFollowups[8]?.status, 'Pending');
        expect(backend.dbFollowups[8]?.notes, kAlreadyAppliedClearedNotes);
        expect(backend.dbFollowups[16]?.status, 'Complete');
        expect(backend.dbFollowups[16]?.notes, kAlreadyAppliedNotes);
        expect(backend.dbFollowups[60]?.status, 'Complete');
        expect(backend.dbFollowups[60]?.receivedAmount, 30000);
      },
    );

    testWidgets(
      'BeneficiaryFollowupScreen & FollowupViewModel reconcile Web Admin changes and never re-push stale exclusions',
      (tester) async {
        tester.view.physicalSize = const Size(900, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final backend = _SimulatedBackendFollowupRepo();
        backend.seedGenuineBenefitReceived('JK-SCH-0060', amount: 30000);

        // Pre-populate stale local SharedPreferences claiming Scheme A & B were applied earlier
        await StorageService.saveAppliedSchemeCodes(
          backend.beneficiaryId,
          {'JK-SCH-0008', 'JK-SCH-0016'},
          backend.beneficiaryCode,
        );

        // Seed server initially with {A, B}, then Web Admin removes A, keeps B, adds C
        backend.simulateWebAdminSetAlreadyApplied({'JK-SCH-0008', 'JK-SCH-0016'});
        backend.simulateWebAdminSetAlreadyApplied({'JK-SCH-0016', 'JK-SCH-0032'});

        // 1. FollowupViewModel loads register -> reconciles cache & does NOT re-push Scheme A!
        final followupVm = FollowupViewModel(repository: backend);
        await followupVm.initialize();

        // Crucially, ZERO POST /followup/record calls should be emitted for Scheme A!
        expect(backend.recordedPayloads, isEmpty);
        expect(backend.dbFollowups[8]?.status, 'Pending');

        // Register items must exclude B & C (already applied prior),
        // INCLUDE A (cleared by admin) and D (pending), AND PRESERVE E (genuine benefit received)!
        final registerCodes = followupVm.registerItems.map((e) => e.schemeCode).toSet();
        expect(registerCodes, containsAll(['JK-SCH-0008', 'JK-SCH-0046', 'JK-SCH-0060']));
        expect(registerCodes, isNot(contains('JK-SCH-0016')));
        expect(registerCodes, isNot(contains('JK-SCH-0032')));

        // Local SharedPreferences has been replaced with server truth {B, C}
        expect(
          await StorageService.getAppliedSchemeCodes(backend.beneficiaryId, backend.beneficiaryCode),
          equals({'JK-SCH-0016', 'JK-SCH-0032'}),
        );

        // 2. Now Web Admin clears Scheme B as well -> only {C} remains
        backend.simulateWebAdminSetAlreadyApplied({'JK-SCH-0032'});

        await tester.pumpWidget(
          _wrapTestApp(
            BeneficiaryFollowupScreen(
              beneficiaryId: backend.beneficiaryId,
              beneficiaryName: 'Sita Devi',
              repository: backend,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Scheme A, B, D, E visible; Scheme C excluded!
        expect(find.text('Scheme A'), findsOneWidget);
        expect(find.text('Scheme B'), findsOneWidget);
        expect(find.text('Scheme C'), findsNothing);
        expect(find.text('Scheme D'), findsOneWidget);
        expect(find.text('Scheme E (Genuine Benefit)'), findsOneWidget);

        expect(
          await StorageService.getAppliedSchemeCodes(backend.beneficiaryId, backend.beneficiaryCode),
          equals({'JK-SCH-0032'}),
        );
      },
    );
  });
}
