import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kavach/core/localization/app_localizations.dart';
import 'package:kavach/data/local/app_database.dart';
import 'package:kavach/data/local/beneficiary_local_dao.dart';
import 'package:kavach/data/models/followup_model.dart';
import 'package:kavach/data/repository/followup_repository.dart';
import 'package:kavach/data/services/beneficiary_sync_service.dart';
import 'package:kavach/data/services/eligible_schemes_repository.dart';
import 'package:kavach/data/services/storage_service.dart';
import 'package:kavach/viewModels/Eligible_Schemes_ViewModel.dart';
import 'package:kavach/views/eligible_schemes_screen/eligible_schemes_screen.dart';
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

class _OfflineToOnlineFollowupRepo extends FollowupRepository {
  bool failRecordCalls = false;
  final Map<int, Map<int, SchemeFollowupDetail>> serverDb = {};
  final List<RecordFollowupPayload> emittedRecords = [];

  @override
  Future<BeneficiaryFollowupProfile> getBeneficiaryFollowup(int beneficiaryId) async {
    final map = serverDb[beneficiaryId] ?? {};
    final schemes = <BeneficiaryEligibleSchemeFollowup>[
      BeneficiaryEligibleSchemeFollowup(
        schemeId: 8,
        schemeCode: 'JK-SCH-0008',
        schemeName: 'Women Helpline Number 181',
        requiredDocuments: const [],
        followup: map[8] ?? const SchemeFollowupDetail(status: 'Pending'),
      ),
      BeneficiaryEligibleSchemeFollowup(
        schemeId: 16,
        schemeCode: 'JK-SCH-0016',
        schemeName: 'Scheme B',
        requiredDocuments: const [],
        followup: map[16] ?? const SchemeFollowupDetail(status: 'Pending'),
      ),
    ];
    return BeneficiaryFollowupProfile(
      id: beneficiaryId,
      beneficiaryCode: 'BEN-SRV-$beneficiaryId',
      fullName: 'Lakshmi Devi',
      eligibleSchemes: schemes,
    );
  }

  @override
  Future<Map<String, dynamic>> recordFollowup(RecordFollowupPayload payload) async {
    if (failRecordCalls) {
      throw Exception('Simulated network error during followup save');
    }
    emittedRecords.add(payload);
    final benMap = serverDb.putIfAbsent(payload.beneficiaryId, () => {});
    benMap[payload.schemeId] = SchemeFollowupDetail(
      id: 900 + payload.schemeId,
      status: payload.status,
      pendingReason: payload.pendingReason,
      notes: payload.notes,
      receivedAmount: payload.receivedAmount ?? 0,
      lastUpdatedAt: DateTime.now().toUtc().toIso8601String(),
    );
    return {
      'followup_id': 900 + payload.schemeId,
      'status': payload.status,
    };
  }
}

class _OfflineSyncEligibilityAdapter implements HttpClientAdapter {
  bool isOffline = true;
  final _OfflineToOnlineFollowupRepo followupRepo;

  _OfflineSyncEligibilityAdapter(this.followupRepo);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (isOffline) {
      throw DioException(
        requestOptions: options,
        type: DioExceptionType.connectionError,
        message: 'Offline',
      );
    }

    final path = options.uri.path;
    final match = RegExp(r'/beneficiaries/(\d+)/eligible-schemes').firstMatch(path);
    if (match != null) {
      final benId = int.parse(match.group(1)!);
      return ResponseBody.fromString(
        jsonEncode({
          'success': true,
          'data': {
            'beneficiary': {
              'id': benId,
              'beneficiary_code': 'BEN-SRV-$benId',
              'name': 'Lakshmi Devi',
            },
            'summary': {'eligible_count': 2, 'potential_count': 0},
            'eligible_schemes': [
              {
                'scheme_id': 8,
                'scheme_code': 'JK-SCH-0008',
                'scheme_name': 'Women Helpline Number 181',
                'eligibility_status': 'Eligible',
                'match_percent': 100,
              },
              {
                'scheme_id': 16,
                'scheme_code': 'JK-SCH-0016',
                'scheme_name': 'Scheme B',
                'eligibility_status': 'Eligible',
                'match_percent': 100,
              },
            ],
          },
        }),
        200,
        headers: {Headers.contentTypeHeader: [Headers.jsonContentType]},
      );
    }

    if (path.contains('/followup/beneficiaries/')) {
      final benId = int.parse(path.split('/').last);
      final prof = await followupRepo.getBeneficiaryFollowup(benId);
      return ResponseBody.fromString(
        jsonEncode({
          'success': true,
          'data': {
            'beneficiary': {'id': benId, 'beneficiary_code': prof.beneficiaryCode, 'name': prof.fullName},
            'eligible_schemes': prof.eligibleSchemes.map((s) => {
              'scheme_id': s.schemeId,
              'scheme_code': s.schemeCode,
              'scheme_name': s.schemeName,
              'tracking': {
                'followup_id': s.followup?.id,
                'status': s.followup?.status ?? 'Pending',
                'notes': s.followup?.notes,
                'received_amount': s.followup?.receivedAmount,
                'last_updated_at': s.followup?.lastUpdatedAt,
              },
            }).toList(),
          },
        }),
        200,
        headers: {Headers.contentTypeHeader: [Headers.jsonContentType]},
      );
    }

    return ResponseBody.fromString('{"success":false}', 404);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late InMemoryDatabase fakeDb;
  late AppLocalizations enLoc;

  setUpAll(() async {
    enLoc = AppLocalizations(const Locale('en'));
    await enLoc.load();
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    fakeDb = InMemoryDatabase();
    AppDatabase.instance.setDatabaseForTest(fakeDb);
  });

  tearDown(() {
    BeneficiarySyncService.instance.setEligibleSchemesRepositoryForTest(null);
    AppDatabase.instance.setDatabaseForTest(null);
  });

  Widget wrapScreen(Widget child) {
    return MaterialApp(
      locale: const Locale('en'),
      supportedLocales: const [Locale('en')],
      localizationsDelegates: [
        _PreloadedLocalizationsDelegate(enLoc),
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: child,
    );
  }

  group('Already Applied Offline Queue -> Online Sync & Selection Screen', () {
    testWidgets(
      'offline selection + restart persists, sync resolves server ID without duplicates, handles retry, and zero-selection stays submitted',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(900, 1800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final followupRepo = _OfflineToOnlineFollowupRepo();
        final adapter = _OfflineSyncEligibilityAdapter(followupRepo)..isOffline = true;
        final dio = Dio(BaseOptions(baseUrl: 'https://example.test/api/mobile/user'))
          ..httpClientAdapter = adapter;

        // Seed bundled-like catalog with scheme 8 & 16 matching Female State 34
        final dao = BeneficiaryLocalDao(appDatabase: AppDatabase.instance);
        final localId = await dao.saveDraft(
          formData: {
            'payload': {
              'name': 'Lakshmi Devi',
              'gender': 'Female',
              'age': 28,
              'state_id': 34,
              'district_id': 1,
              'area_type': 'Rural',
            },
          },
          currentStep: 6,
        );
        await dao.submitLocally(localId);
        final offlineBenId = -localId;

        final repo = EligibleSchemesRepository(
          dio: dio,
          appDatabase: AppDatabase.instance,
          followupRepository: followupRepo,
          localDao: dao,
          allowRemoteCatalogFallback: false,
        );

        // 1. Open EligibleSchemesScreen OFFLINE for beneficiary -localId, select scheme, submit
        final vm1 = EligibleSchemesViewModel(repository: repo);
        await tester.pumpWidget(
          wrapScreen(
            EligibleSchemesScreen(
              beneficiaryId: offlineBenId,
              beneficiaryName: 'Lakshmi Devi',
              beneficiaryDetails: const {
                'id': -1,
                'name': 'Lakshmi Devi',
                'gender': 'Female',
                'age': 28,
                'state_id': 34,
                'area_type': 'Rural',
              },
              viewModel: vm1,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Have you already applied for any of these schemes?'), findsOneWidget);
        expect(find.textContaining('Women Helpline Number 181'), findsOneWidget);

        await tester.tap(find.textContaining('Women Helpline Number 181'));
        await tester.pump();
        await tester.tap(find.text('Submit (1 Applied)'));
        await tester.pumpAndSettle();

        // Verify queued in SQLite sync_queue with entity_type='already_applied'
        final queueBeforeReconnect = await dao.getPendingAlreadyAppliedQueue();
        expect(queueBeforeReconnect.length, 1);
        expect(queueBeforeReconnect.first['entity_local_id'], offlineBenId);
        expect(queueBeforeReconnect.first['decoded_payload']['scheme_codes'], equals(['JK-SCH-0008']));
        expect(queueBeforeReconnect.first['decoded_payload']['survey_completed'], isTrue);

        // 2. Simulate full app restart BEFORE reconnect -> reopen EligibleSchemesScreen
        final vm2 = EligibleSchemesViewModel(repository: repo);
        await tester.pumpWidget(
          wrapScreen(
            EligibleSchemesScreen(
              beneficiaryId: offlineBenId,
              beneficiaryName: 'Lakshmi Devi',
              beneficiaryDetails: const {
                'id': -1,
                'name': 'Lakshmi Devi',
                'gender': 'Female',
                'age': 28,
                'state_id': 34,
                'area_type': 'Rural',
              },
              viewModel: vm2,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Checklist MUST NOT reopen automatically; applied count persists
        expect(find.text('Have you already applied for any of these schemes?'), findsNothing);
        expect(find.text('1 scheme(s) already applied (excluded from follow-up)'), findsOneWidget);

        // 3. Beneficiary registration syncs on backend (simulate markSynced + migration to serverId=412)
        const serverBenId = 412;
        await dao.markSynced(
          localId: localId,
          serverId: serverBenId,
          beneficiaryCode: 'BEN-SRV-412',
        );
        await dao.migrateAlreadyAppliedQueue(
          localBeneficiaryId: offlineBenId,
          serverBeneficiaryId: serverBenId,
          beneficiaryCode: 'BEN-SRV-412',
        );
        await StorageService.migrateAppliedSchemesToServerBeneficiary(
          localBeneficiaryId: offlineBenId,
          serverBeneficiaryId: serverBenId,
          newBeneficiaryCode: 'BEN-SRV-412',
        );

        // 4. First sync attempt fails (server temporary error) -> queue stays pending with retry_count=1
        followupRepo.failRecordCalls = true;
        final failedCount = await repo.syncPendingAlreadyApplied(onlyBeneficiaryId: serverBenId);
        expect(failedCount, 0);
        final afterFailQueue = await dao.getPendingAlreadyAppliedQueue(beneficiaryId: serverBenId);
        expect(afterFailQueue.length, 1);
        expect(afterFailQueue.first['retry_count'], 1);

        // 5. Retry succeeds -> posts once using serverBenId=412 & marks queue synced
        followupRepo.failRecordCalls = false;
        adapter.isOffline = false;
        final syncedCount = await repo.syncPendingAlreadyApplied(onlyBeneficiaryId: serverBenId);
        expect(syncedCount, 1);
        expect(followupRepo.emittedRecords.length, 1);
        expect(followupRepo.emittedRecords.first.beneficiaryId, serverBenId);
        expect(followupRepo.emittedRecords.first.schemeId, 8);
        expect(followupRepo.emittedRecords.first.notes, kAlreadyAppliedNotes);
        expect(await dao.getPendingAlreadyAppliedQueue(), isEmpty);

        // Duplicate prevention: calling sync again emits ZERO additional POSTs
        await repo.syncPendingAlreadyApplied(onlyBeneficiaryId: serverBenId);
        expect(followupRepo.emittedRecords.length, 1);

        // Zero-selection submission on beneficiary 500 stays submitted across restarts
        final zeroRes = await repo.submitAlreadyAppliedSelection(
          beneficiaryId: 500,
          selectedCodes: const {},
          previousServerAppliedCodes: const {},
          genuineCompletedCodes: const {},
          eligibleSchemes: const [],
          beneficiaryCode: 'BEN-SRV-500',
        );
        expect(zeroRes.syncedFromServer, isTrue);
        expect(await StorageService.hasCompletedAppliedSurvey(500, 'BEN-SRV-500'), isTrue);

        final vmZero = EligibleSchemesViewModel(repository: repo);
        await tester.pumpWidget(
          wrapScreen(
            EligibleSchemesScreen(
              beneficiaryId: 500,
              beneficiaryName: 'Zero Ben',
              beneficiaryDetails: const {'id': 500, 'beneficiary_code': 'BEN-SRV-500'},
              viewModel: vmZero,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Have you already applied for any of these schemes?'), findsNothing);
      },
    );

    test('conflict resolution: newer Web Admin modification is NOT overwritten by older offline queue', () async {
      final followupRepo = _OfflineToOnlineFollowupRepo();
      final dao = BeneficiaryLocalDao(appDatabase: AppDatabase.instance);
      final repo = EligibleSchemesRepository(
        dio: Dio(BaseOptions(baseUrl: 'https://example.test/api/mobile/user')),
        appDatabase: AppDatabase.instance,
        followupRepository: followupRepo,
        localDao: dao,
        allowRemoteCatalogFallback: false,
      );

      // Enqueue an older offline selection for Scheme 8
      await dao.enqueueAlreadyAppliedSync(
        beneficiaryId: 777,
        schemeCodes: {'JK-SCH-0008'},
        schemeIdMap: {'JK-SCH-0008': 8},
        beneficiaryCode: 'BEN-SRV-777',
      );

      // Simulate Web Admin modifying Scheme 8 & adding Scheme 16 AFTER queued_at
      followupRepo.serverDb[777] = {
        8: SchemeFollowupDetail(
          id: 901,
          status: 'Pending',
          notes: kAlreadyAppliedClearedNotes,
          lastUpdatedAt: DateTime.now().toUtc().add(const Duration(minutes: 5)).toIso8601String(),
        ),
        16: SchemeFollowupDetail(
          id: 902,
          status: 'Complete',
          notes: kAlreadyAppliedNotes,
          receivedAmount: 0,
          lastUpdatedAt: DateTime.now().toUtc().add(const Duration(minutes: 5)).toIso8601String(),
        ),
      };

      await repo.syncPendingAlreadyApplied(onlyBeneficiaryId: 777);

      // Older offline queue MUST NOT overwrite newer Web Admin decision!
      expect(followupRepo.emittedRecords, isEmpty);
      expect(
        await StorageService.getAppliedSchemeCodes(777, 'BEN-SRV-777'),
        equals({'JK-SCH-0016'}),
      );
      expect(await dao.getPendingAlreadyAppliedQueue(), isEmpty);
    });
  });
}
