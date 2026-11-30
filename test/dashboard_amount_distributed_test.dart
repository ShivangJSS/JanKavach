import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kavach/core/localization/app_localizations.dart';
import 'package:kavach/data/models/dashboard_response.dart';
import 'package:kavach/data/services/storage_service.dart';
import 'package:kavach/views/dashboard_screen/dashboard_screen.dart';
import 'package:kavach/views/widgets/app_bottom_navigation_bar.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';

class _PreloadedLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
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

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    _enLocalizations = AppLocalizations(const Locale('en'));
    await _enLocalizations.load();
  });

  setUp(() {
    AppNavigationController.activeTab.value = 0;
    SharedPreferences.setMockInitialValues({});
    databaseFactory = databaseFactorySqflitePlugin;

    const sqfliteChannel = MethodChannel('com.tekartik.sqflite');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(sqfliteChannel, (MethodCall call) async {
      switch (call.method) {
        case 'getDatabasesPath':
          return '.';
        case 'openDatabase':
          return <String, Object?>{'id': 1};
        case 'query':
          return <String, Object?>{
            'columns': ['count'],
            'rows': [
              [0]
            ],
          };
        case 'execute':
        case 'update':
        case 'insert':
        case 'delete':
        case 'closeDatabase':
          return 0;
        case 'options':
          return null;
        default:
          return null;
      }
    });

    const connectivityChannel =
        MethodChannel('dev.fluttercommunity.plus/connectivity');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(connectivityChannel, (MethodCall call) async {
      if (call.method == 'check') {
        return ['none'];
      }
      return null;
    });
  });

  testWidgets(
      'Dashboard displays formatted amount from DashboardSummary or ₹0 when zero',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 3000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // Seed cached summary with totalAmountDistributed = 1250000
    await StorageService.saveDashboardSummary(
      const DashboardSummary(
        beneficiariesRegistered: 24,
        applicationsSubmitted: 9,
        applicationsApproved: 11,
        followupsDone: 76,
        totalAmountDistributed: 1250000,
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: [
          _PreloadedLocalizationsDelegate(_enLocalizations),
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: const [Locale('en')],
        home: const DashboardScreen(),
      ),
    );

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Total Amount Distributed'), findsOneWidget);
    expect(find.text('₹12,50,000'), findsOneWidget);
  });

  testWidgets(
      'Dashboard displays ₹0 when totalAmountDistributed is zero',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 3000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // Seed cached summary with totalAmountDistributed = 0
    await StorageService.saveDashboardSummary(
      const DashboardSummary(
        beneficiariesRegistered: 5,
        applicationsSubmitted: 2,
        applicationsApproved: 1,
        followupsDone: 3,
        totalAmountDistributed: 0,
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: [
          _PreloadedLocalizationsDelegate(_enLocalizations),
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: const [Locale('en')],
        home: const DashboardScreen(),
      ),
    );

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Total Amount Distributed'), findsOneWidget);
    expect(find.text('₹0'), findsOneWidget);
  });
}
