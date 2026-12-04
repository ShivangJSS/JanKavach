import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kavach/core/localization/app_localizations.dart';
import 'package:kavach/data/models/support_center_model.dart';
import 'package:kavach/data/repository/support_center_repository.dart';
import 'package:kavach/data/services/auth_interceptor.dart';
import 'package:kavach/data/services/storage_service.dart';
import 'package:kavach/views/support_screen/support_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

class _FakeSupportAdapter implements HttpClientAdapter {
  bool isOffline = false;
  int? forceStatusCode;
  Map<String, dynamic>? overrideResponse;
  Completer<void>? fetchGate;
  String mobileNumber = '+91 98765 43210';
  String email = 'support@jankavach.in';
  String updatedAt = '2026-12-03 10:30:00';

  final List<String> requestedPaths = [];
  final List<String?> authorizationHeaders = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requestedPaths.add(options.uri.path);
    authorizationHeaders.add(options.headers['Authorization']?.toString());

    if (fetchGate != null) {
      await fetchGate!.future;
    }

    if (isOffline) {
      throw DioException(
        requestOptions: options,
        type: DioExceptionType.connectionError,
        message: 'No internet connection',
      );
    }

    if (forceStatusCode != null) {
      final status = forceStatusCode!;
      final payload = jsonEncode({
        'success': false,
        'message': status == 401
            ? 'Unauthorized token'
            : 'Internal server error',
      });
      return ResponseBody.fromString(
        payload,
        status,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );
    }

    final payload = overrideResponse ??
        {
          'success': true,
          'data': {
            'mobile_number': mobileNumber,
            'email': email,
            'updated_at': updatedAt,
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
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppLocalizations enLocalizations;

  setUpAll(() async {
    enLocalizations = AppLocalizations(const Locale('en'));
    await enLocalizations.load();
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({
      StorageService.accessTokenKey: 'test_bearer_token_123',
      StorageService.refreshTokenKey: 'test_refresh_token_123',
    });
  });

  SupportCenterRepository createRepository(_FakeSupportAdapter adapter) {
    final dio = Dio(
      BaseOptions(
        baseUrl: 'https://example.test/public/api/mobile/user',
        headers: const {
          'Accept': 'application/json',
          'Content-Type': 'application/json',
        },
      ),
    );
    dio.interceptors.add(AuthInterceptor());
    dio.httpClientAdapter = adapter;
    return SupportCenterRepository(dio: dio);
  }

  Future<void> pumpSupportScreen(
    WidgetTester tester, {
    required SupportCenterRepository repository,
    Future<bool> Function(Uri uri)? uriLauncher,
    Key? key,
    bool isActive = true,
  }) async {
    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        supportedLocales: const [Locale('en')],
        localizationsDelegates: [
          _PreloadedLocalizationsDelegate(enLocalizations),
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: Scaffold(
          body: SupportScreen(
            key: key,
            repository: repository,
            uriLauncher: uriLauncher,
            isActive: isActive,
          ),
        ),
      ),
    );
  }

  group('Support Center Dynamic API & UI', () {
    testWidgets(
      '1,2,3,4,5,6,7,9: fetches mobile & email, reflects admin updates, dials tel:, emails mailto:, copies values & removes Demo Contact',
      (WidgetTester tester) async {
        final gate = Completer<void>();
        final adapter = _FakeSupportAdapter()
          ..fetchGate = gate
          ..mobileNumber = '+91 98765 43210'
          ..email = 'support@jankavach.in';
        final repository = createRepository(adapter);

        final launchedUris = <Uri>[];
        final copiedValues = <String>[];

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            final args = call.arguments as Map<dynamic, dynamic>;
            copiedValues.add((args['text'] ?? '').toString());
          }
          return null;
        });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, null);
        });

        final screenKey = GlobalKey<SupportScreenState>();
        await pumpSupportScreen(
          tester,
          key: screenKey,
          repository: repository,
          uriLauncher: (uri) async {
            launchedUris.add(uri);
            return true;
          },
        );

        // Advance one frame so MaterialApp mounts SupportScreen, then verify loading indicator
        await tester.pump();
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(find.text('Loading support contact details...'), findsOneWidget);

        gate.complete();
        adapter.fetchGate = null;
        await tester.pumpAndSettle();

        // Verified authenticated GET /api/mobile/support-center call
        expect(adapter.requestedPaths, equals(['/public/api/mobile/support-center']));
        expect(
          adapter.authorizationHeaders,
          equals(['Bearer test_bearer_token_123']),
        );

        // Existing Support Center UI preserved, Demo Contact removed, working hours intact
        expect(find.text('Support Center'), findsOneWidget);
        expect(find.text('Supporting Partner'), findsOneWidget);
        expect(find.text('Official Support'), findsOneWidget);
        expect(find.text('Demo Contact'), findsNothing);
        expect(find.text('Mon – Sat • 9:30 AM – 6:30 PM'), findsOneWidget);
        expect(find.text('How We Can Help'), findsOneWidget);

        // Mobile & Email displayed from API
        expect(find.text('+91 98765 43210'), findsOneWidget);
        expect(find.text('support@jankavach.in'), findsOneWidget);

        // Test Call Now -> tel:+919876543210
        await tester.tap(find.text('Call Now'));
        await tester.pumpAndSettle();
        expect(launchedUris.last, Uri(scheme: 'tel', path: '+919876543210'));

        // Test Copy Number
        await tester.tap(find.text('Copy Number'));
        await tester.pumpAndSettle();
        expect(copiedValues.last, '+91 98765 43210');
        expect(find.text('Support mobile number copied.'), findsOneWidget);

        // Test Email Now -> mailto:support@jankavach.in
        await tester.tap(find.text('Email Now'));
        await tester.pumpAndSettle();
        expect(
          launchedUris.last,
          Uri(scheme: 'mailto', path: 'support@jankavach.in'),
        );

        // Test Copy Email
        await tester.tap(find.text('Copy Email'));
        await tester.pumpAndSettle();
        expect(copiedValues.last, 'support@jankavach.in');
        expect(find.text('Support email ID copied.'), findsOneWidget);

        // Simulate Super Admin updating both mobile number & email on Web Admin
        adapter
          ..mobileNumber = '+91 91122 33445'
          ..email = 'care@jankavach.org'
          ..updatedAt = '2026-12-03 11:00:00';

        await tester.runAsync(() => screenKey.currentState!.refreshSupportContact());
        await tester.pumpAndSettle();

        expect(find.text('+91 91122 33445'), findsOneWidget);
        expect(find.text('care@jankavach.org'), findsOneWidget);
        expect(find.text('+91 98765 43210'), findsNothing);
        expect(find.text('support@jankavach.in'), findsNothing);

        // Dialer uses updated number
        await tester.tap(find.text('Call Now'));
        await tester.pumpAndSettle();
        expect(launchedUris.last, Uri(scheme: 'tel', path: '+919112233445'));
      },
    );

    testWidgets(
      '8: handles API failure with Retry, offline cache fallback, empty/invalid payload protection, and partial missing fields',
      (WidgetTester tester) async {
        final adapter = _FakeSupportAdapter()..forceStatusCode = 500;
        final repository = createRepository(adapter);

        // Case A: Initial failure with no cached data -> Error card + Retry button -> Retry succeeds
        await pumpSupportScreen(tester, repository: repository);
        await tester.pumpAndSettle();

        expect(find.byIcon(Icons.error_outline_rounded), findsOneWidget);
        expect(find.text('Retry'), findsOneWidget);

        adapter
          ..forceStatusCode = null
          ..mobileNumber = '1800-111-2222'
          ..email = 'help@jankavach.in';

        await tester.tap(find.text('Retry'));
        await tester.pumpAndSettle();

        expect(find.text('1800-111-2222'), findsOneWidget);
        expect(find.text('help@jankavach.in'), findsOneWidget);

        // Cache now holds valid server contact details
        final cachedAfterSuccess = await StorageService.getCachedSupportCenter();
        expect(cachedAfterSuccess?.mobileNumber, '1800-111-2222');
        expect(cachedAfterSuccess?.email, 'help@jankavach.in');

        // Case B: Empty/invalid API values MUST NOT overwrite valid cache!
        adapter.overrideResponse = {
          'success': true,
          'data': {
            'mobile_number': '',
            'email': 'not-an-email',
            'updated_at': '2026-12-03 11:30:00',
          },
        };

        await pumpSupportScreen(
          tester,
          key: GlobalKey<SupportScreenState>(),
          repository: repository,
        );
        await tester.pumpAndSettle();

        final cacheStillIntact = await StorageService.getCachedSupportCenter();
        expect(cacheStillIntact?.mobileNumber, '1800-111-2222');
        expect(cacheStillIntact?.email, 'help@jankavach.in');
        // Shows cached fallback + Retry notice instead of blank screen
        expect(find.text('1800-111-2222'), findsOneWidget);
        expect(find.text('help@jankavach.in'), findsOneWidget);
        expect(find.text('Saved Offline'), findsOneWidget);
        expect(find.text('Retry'), findsOneWidget);

        // Case C: Offline mode temporarily shows cached contact, then updates when online
        adapter
          ..overrideResponse = null
          ..isOffline = true;

        await pumpSupportScreen(
          tester,
          key: GlobalKey<SupportScreenState>(),
          repository: repository,
        );
        await tester.pumpAndSettle();

        expect(find.text('1800-111-2222'), findsOneWidget);
        expect(find.text('help@jankavach.in'), findsOneWidget);
        expect(
          find.text('Offline or server unreachable. Showing last saved contact details.'),
          findsOneWidget,
        );

        // Case D: Online with partial missing email handles missing field gracefully
        adapter
          ..isOffline = false
          ..overrideResponse = {
            'success': true,
            'data': {
              'mobile_number': '+91 90000 12345',
              'email': '',
            },
          };

        await tester.tap(find.text('Retry'));
        await tester.pumpAndSettle();

        expect(find.text('+91 90000 12345'), findsOneWidget);
        expect(find.text('Not available'), findsOneWidget);

        // Email cache was preserved instead of wiped by missing email
        final cachedPartial = await StorageService.getCachedSupportCenter();
        expect(cachedPartial?.mobileNumber, '+91 90000 12345');
        expect(cachedPartial?.email, 'help@jankavach.in');
      },
    );

    testWidgets(
      '8b: handles 401 auth errors cleanly and tab activation refreshes SupportScreen',
      (WidgetTester tester) async {
        final adapter = _FakeSupportAdapter()
          ..mobileNumber = '+91 98765 00001'
          ..email = 'desk@jankavach.in';
        final repository = createRepository(adapter);

        // Mount inactive first (simulates Dashboard IndexedStack startup on Home tab)
        await pumpSupportScreen(
          tester,
          repository: repository,
          isActive: false,
        );
        await tester.pumpAndSettle();
        expect(adapter.requestedPaths, isEmpty);

        // Switch active = true (simulates opening Support tab) -> fetches immediately
        await pumpSupportScreen(
          tester,
          repository: repository,
          isActive: true,
        );
        await tester.pumpAndSettle();
        expect(adapter.requestedPaths.length, 1);
        expect(find.text('+91 98765 00001'), findsOneWidget);

        // 401 Auth error does NOT fall back blindly to stale cache as valid session
        adapter.forceStatusCode = 401;
        await StorageService.saveCachedSupportCenter(
          const SupportCenterModel(
            mobileNumber: '+91 98765 00001',
            email: 'desk@jankavach.in',
          ),
        );

        await pumpSupportScreen(
          tester,
          key: GlobalKey<SupportScreenState>(),
          repository: repository,
          isActive: true,
        );
        await tester.pumpAndSettle();

        expect(
          find.text(
            'Authentication required. Please log in again to view support contact details.',
          ),
          findsOneWidget,
        );
      },
    );
  });
}
