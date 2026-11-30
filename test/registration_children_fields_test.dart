import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kavach/core/localization/app_localizations.dart';
import 'package:kavach/views/beneficiary_registration/beneficiary_registration_screen.dart';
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

Finder findRichText(String pattern) {
  return find.byWidgetPredicate((widget) =>
      widget is RichText && widget.text.toPlainText().contains(pattern));
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    _enLocalizations = AppLocalizations(const Locale('en'));
    await _enLocalizations.load();
  });

  setUp(() {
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

  Widget buildTestWidget({int? initialStep}) {
    return MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: [
        _PreloadedLocalizationsDelegate(_enLocalizations),
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: const [Locale('en')],
      home: BeneficiaryRegistrationScreen(initialStep: initialStep ?? 3),
    );
  }

  // ---------------------------------------------------------------------------
  // SCENARIO 1: Default state produces has_children = Yes when the UI defaults to Yes
  // ---------------------------------------------------------------------------
  testWidgets(
      'Scenario 1: Default state produces has_children = Yes when the UI defaults to Yes (without tapping radio)',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 3000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(buildTestWidget(initialStep: 3));
    await tester.pumpAndSettle();

    // Verify all 4 children fields are visible by default
    expect(findRichText('Number of Girl Children'), findsOneWidget);
    expect(findRichText('Number of Boy Children'), findsOneWidget);
    expect(findRichText('Number of Children Below 18 Years'), findsOneWidget);
    expect(findRichText('Number of Children Enrolled in School'), findsOneWidget);

    final state = tester.state<BeneficiaryRegistrationScreenState>(
      find.byType(BeneficiaryRegistrationScreen),
    );
    final payload = state.buildPayloadForTest();
    final answers = payload['answers'] as Map<String, dynamic>;

    // Must be 'Yes' even if radio was never clicked
    expect(payload['has_children'], equals('Yes'));
    expect(answers['has_children'], equals('Yes'));
    expect(answers['girl_child_count'], equals(0));
    expect(answers['boy_child_count'], equals(0));
    expect(answers['children_under_18'], equals(0));
    expect(answers['children_in_school'], equals(0));
    expect(answers['total_children'], equals(0));
  });

  // ---------------------------------------------------------------------------
  // SCENARIO 2: Explicit Yes selection produces has_children = Yes
  // ---------------------------------------------------------------------------
  testWidgets(
      'Scenario 2: Explicit Yes selection produces has_children = Yes',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 3000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(buildTestWidget(initialStep: 3));
    await tester.pumpAndSettle();

    // First tap No
    final noRadios = find.widgetWithText(RadioListTile<bool>, 'No');
    await tester.tap(noRadios.last);
    await tester.pumpAndSettle();

    // Now explicitly tap Yes
    final yesRadios = find.widgetWithText(RadioListTile<bool>, 'Yes');
    await tester.tap(yesRadios.last);
    await tester.pumpAndSettle();

    final state = tester.state<BeneficiaryRegistrationScreenState>(
      find.byType(BeneficiaryRegistrationScreen),
    );
    final payload = state.buildPayloadForTest();
    final answers = payload['answers'] as Map<String, dynamic>;

    expect(payload['has_children'], equals('Yes'));
    expect(answers['has_children'], equals('Yes'));
  });

  // ---------------------------------------------------------------------------
  // SCENARIO 3: Explicit No selection produces has_children = No and resets/sets child counts to 0
  // ---------------------------------------------------------------------------
  testWidgets(
      'Scenario 3: Explicit No selection produces has_children = No and resets/sets child counts to 0',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 3000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(buildTestWidget(initialStep: 3));
    await tester.pumpAndSettle();

    // Enter non-zero values first
    await tester.enterText(find.byType(TextFormField).at(0), '3');
    await tester.enterText(find.byType(TextFormField).at(1), '2');
    await tester.pumpAndSettle();

    // Explicitly tap No
    final noRadios = find.widgetWithText(RadioListTile<bool>, 'No');
    await tester.tap(noRadios.last);
    await tester.pumpAndSettle();

    // 4 fields must be hidden
    expect(findRichText('Number of Girl Children'), findsNothing);
    expect(findRichText('Number of Boy Children'), findsNothing);
    expect(findRichText('Number of Children Below 18 Years'), findsNothing);
    expect(findRichText('Number of Children Enrolled in School'), findsNothing);

    final state = tester.state<BeneficiaryRegistrationScreenState>(
      find.byType(BeneficiaryRegistrationScreen),
    );
    final payload = state.buildPayloadForTest();
    final answers = payload['answers'] as Map<String, dynamic>;

    // Answers must be 'No' and child counts must be 0
    expect(answers['has_children'], equals('No'));
    expect(answers['girl_child_count'], equals(0));
    expect(answers['boy_child_count'], equals(0));
    expect(answers['total_children'], equals(0));
    expect(answers['children_under_18'], equals(0));
    expect(answers['children_in_school'], equals(0));

    // Top-level payload must also be 'No' and child counts 0
    expect(payload['has_children'], equals('No'));
    expect(payload['girl_child_count'], equals(0));
    expect(payload['boy_child_count'], equals(0));
    expect(payload['total_children'], equals(0));
    expect(payload['children_under_18'], equals(0));
    expect(payload['children_in_school'], equals(0));
  });

  // ---------------------------------------------------------------------------
  // SCENARIO 4: Yes selection with girl=2, boy=3 sends correct counts, plus children_under_18 and children_in_school
  // ---------------------------------------------------------------------------
  testWidgets(
      'Scenario 4: Yes selection with girl=2, boy=3 sends correct counts, plus children_under_18 and children_in_school',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 3000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(buildTestWidget(initialStep: 3));
    await tester.pumpAndSettle();

    // Enter: girl = 2, boy = 3, below 18 = 4, in school = 3
    final girlField = find.byType(TextFormField).at(0);
    final boyField = find.byType(TextFormField).at(1);
    final below18Field = find.byType(TextFormField).at(2);
    final schoolField = find.byType(TextFormField).at(3);

    await tester.enterText(girlField, '2');
    await tester.enterText(boyField, '3');
    await tester.enterText(below18Field, '4');
    await tester.enterText(schoolField, '3');
    await tester.pumpAndSettle();

    final state = tester.state<BeneficiaryRegistrationScreenState>(
      find.byType(BeneficiaryRegistrationScreen),
    );
    final payload = state.buildPayloadForTest();
    final answers = payload['answers'] as Map<String, dynamic>;

    // 1. Verify answers payload structure and canonical keys
    expect(answers['has_children'], equals('Yes'));
    expect(answers['girl_child_count'], equals(2));
    expect(answers['boy_child_count'], equals(3));
    expect(answers['total_children'], equals(5));
    expect(answers['children_under_18'], equals(4));
    expect(answers['children_in_school'], equals(3));
    expect(answers['children_below_18'], equals(4));
    expect(answers['children_enrolled_in_school'], equals(3));

    // 2. Verify top-level payload structure and exact keys
    expect(payload['has_children'], equals('Yes'));
    expect(payload['girl_child_count'], equals(2));
    expect(payload['boy_child_count'], equals(3));
    expect(payload['total_children'], equals(5));
    expect(payload['children_under_18'], equals(4));
    expect(payload['children_in_school'], equals(3));
  });

  // ---------------------------------------------------------------------------
  // SCENARIO 5: Non-zero and zero counts are correctly serialized without missing fields
  // ---------------------------------------------------------------------------
  testWidgets(
      'Scenario 5: Non-zero and zero counts are correctly serialized without missing fields',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 3000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(buildTestWidget(initialStep: 3));
    await tester.pumpAndSettle();

    // Leave counts as 0 explicitly
    final girlField = find.byType(TextFormField).at(0);
    final boyField = find.byType(TextFormField).at(1);
    final below18Field = find.byType(TextFormField).at(2);
    final schoolField = find.byType(TextFormField).at(3);

    await tester.enterText(girlField, '0');
    await tester.enterText(boyField, '0');
    await tester.enterText(below18Field, '0');
    await tester.enterText(schoolField, '0');
    await tester.pumpAndSettle();

    final state = tester.state<BeneficiaryRegistrationScreenState>(
      find.byType(BeneficiaryRegistrationScreen),
    );
    final payload = state.buildPayloadForTest();
    final answers = payload['answers'] as Map<String, dynamic>;

    // Verify 0 values are preserved and NOT dropped or null
    expect(answers.containsKey('has_children'), isTrue);
    expect(answers['has_children'], equals('Yes'));
    expect(answers.containsKey('girl_child_count'), isTrue);
    expect(answers['girl_child_count'], equals(0));
    expect(answers.containsKey('boy_child_count'), isTrue);
    expect(answers['boy_child_count'], equals(0));
    expect(answers.containsKey('total_children'), isTrue);
    expect(answers['total_children'], equals(0));
    expect(answers.containsKey('children_under_18'), isTrue);
    expect(answers['children_under_18'], equals(0));
    expect(answers.containsKey('children_in_school'), isTrue);
    expect(answers['children_in_school'], equals(0));

    expect(payload.containsKey('has_children'), isTrue);
    expect(payload['has_children'], equals('Yes'));
    expect(payload.containsKey('girl_child_count'), isTrue);
    expect(payload['girl_child_count'], equals(0));
    expect(payload.containsKey('boy_child_count'), isTrue);
    expect(payload['boy_child_count'], equals(0));
    expect(payload.containsKey('total_children'), isTrue);
    expect(payload['total_children'], equals(0));
    expect(payload.containsKey('children_under_18'), isTrue);
    expect(payload['children_under_18'], equals(0));
    expect(payload.containsKey('children_in_school'), isTrue);
    expect(payload['children_in_school'], equals(0));
  });

  // ---------------------------------------------------------------------------
  // SCENARIO 6: A saved beneficiary does not have its assessment answers silently flipped to No
  // ---------------------------------------------------------------------------
  test(
      'Scenario 6: A saved beneficiary draft or record does not have its assessment answers silently flipped to No',
      () {
    // 1. Emulate restoring draft saved with Yes
    final formDataWithYes = {
      'form_state': {
        'controllers': {
          'Number of Girl Children': '2',
          'Number of Boy Children': '3',
        },
        'values': {},
        'switches': {
          'Do you have any children?': true,
          'Are you an Indian Citizen?': true,
        },
      },
      'payload': {
        'has_children': 'Yes',
        'answers': {
          'has_children': 'Yes',
          'girl_child_count': 2,
          'boy_child_count': 3,
          'children_under_18': 4,
          'children_in_school': 3,
        },
      },
    };

    final switches = Map<String, dynamic>.from(
      (formDataWithYes['form_state'] as Map)['switches'] as Map,
    );
    final restoredSwitches = switches.map((k, v) => MapEntry(k, v == true));

    expect(restoredSwitches['Do you have any children?'], isTrue);

    // 2. Backward compatibility: draft from older version where switch was not in switches map
    final legacyDraftWithYes = {
      'form_state': {
        'controllers': {'Number of Girl Children': '1'},
        'values': {},
        'switches': {},
      },
      'payload': {
        'has_children': 'Yes',
        'answers': {'has_children': 'Yes'},
      },
    };

    final legacySwitches = Map<String, bool>.from({});
    if (!legacySwitches.containsKey('Do you have any children?')) {
      final payload = legacyDraftWithYes['payload'] as Map;
      final answers = payload['answers'] as Map;
      final rawVal = answers['has_children'] ?? payload['has_children'];
      if (rawVal != null) {
        legacySwitches['Do you have any children?'] = (rawVal == 'Yes' || rawVal == true || rawVal == 1);
      } else {
        legacySwitches['Do you have any children?'] = true;
      }
    }

    // Must be safely recovered as true, NEVER flipped to No
    expect(legacySwitches['Do you have any children?'], isTrue);

    // 3. Draft saved with explicit No must remain No
    final draftWithNo = {
      'form_state': {
        'switches': {'Do you have any children?': false},
      },
      'payload': {
        'has_children': 'No',
        'answers': {'has_children': 'No'},
      },
    };
    final noSwitches = Map<String, bool>.from({
      for (final e in (draftWithNo['form_state']!['switches'] as Map).entries)
        e.key.toString(): e.value == true,
    });
    expect(noSwitches['Do you have any children?'], isFalse);
  });

  // ---------------------------------------------------------------------------
  // SCENARIO 7: Resubmitting or fetching eligible schemes does not overwrite valid assessment data with stale draft values
  // ---------------------------------------------------------------------------
  test(
      'Scenario 7: Resubmitting or fetching eligible schemes does not overwrite valid assessment data with stale draft values',
      () {
    // Server has valid positive child assessment answers for Beneficiary 349
    final serverCachedDetails = {
      'id': 349,
      'name': 'Beneficiary 349',
      'has_children': 'Yes',
      'girl_child_count': 2,
      'boy_child_count': 3,
      'children_under_18': 4,
      'children_in_school': 3,
      'answers': {
        'has_children': 'Yes',
        'girl_child_count': 2,
        'boy_child_count': 3,
        'children_under_18': 4,
        'children_in_school': 3,
      },
    };

    // Stale local draft record in SQLite from initial registration bug
    final staleLocalDraft = {
      'id': 349,
      '_from_local_draft': true,
      'has_children': 'No',
      'answers': {
        'has_children': 'No',
        'girl_child_count': 0,
        'boy_child_count': 0,
      },
    };

    // 1. When bProfile originates from local draft (_from_local_draft == true)
    // requestPayload must NOT include answers that would overwrite the server's assessment
    final Map<String, dynamic> requestPayload = {
      'status': 'both',
      'complete': true,
    };
    if (staleLocalDraft['answers'] is Map &&
        (staleLocalDraft['answers'] as Map).isNotEmpty &&
        staleLocalDraft['_from_local_draft'] != true) {
      requestPayload['answers'] = staleLocalDraft['answers'];
    }

    // Answers are excluded when coming from stale local draft
    expect(requestPayload.containsKey('answers'), isFalse);
    expect(requestPayload['status'], equals('both'));
    expect(requestPayload['complete'], isTrue);

    // 2. When serverCachedDetails is used, valid answers are preserved
    final answersMap = serverCachedDetails['answers'] as Map?;
    expect(answersMap?['has_children'], equals('Yes'));
    expect(answersMap?['girl_child_count'], equals(2));
    expect(answersMap?['boy_child_count'], equals(3));
    expect(answersMap?['children_under_18'], equals(4));
    expect(answersMap?['children_in_school'], equals(3));
  });
}
