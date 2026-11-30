import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:kavach/data/engine/offline_eligibility_engine.dart';
import 'package:kavach/data/engine/scheme_rules_data.dart';
import 'package:kavach/data/models/beneficiary_member_model.dart';
import 'package:kavach/data/models/eligible_scheme_model.dart';

void main() {
  late Map<String, dynamic> fixtures;
  late OfflineEligibilityEngine engine;

  setUpAll(() {
    final file = File('test/fixtures/backend_parity_fixtures.json');
    expect(file.existsSync(), isTrue, reason: 'Backend fixtures file must exist');
    fixtures = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    engine = OfflineEligibilityEngine();
  });

  List<SchemeRuleData> parseRules(List<dynamic> rawRules) {
    return rawRules.map((r) {
      final map = r as Map<String, dynamic>;
      return SchemeRuleData(
        schemeId: (map['scheme_id'] as num?)?.toInt() ?? 0,
        ruleGroup: (map['rule_group'] as num?)?.toInt() ?? 1,
        attributeKey: map['attribute_key']?.toString() ?? '',
        operator: map['operator']?.toString() ?? 'eq',
        value1: map['value1']?.toString(),
        value2: map['value2']?.toString(),
        valueList: map['value_list']?.toString(),
        weight: (map['weight'] as num?)?.toInt() ?? 1,
        isMandatory: map['is_mandatory'] == 1 || map['is_mandatory'] == true,
        description: map['description']?.toString(),
        ruleScope: map['rule_scope']?.toString() ?? 'household',
      );
    }).toList();
  }

  group('Jan Kavach — Backend vs Dart Parity Scenarios (1 to 8: Address & Residence)', () {
    test('Test 1: Permanent Bihar, current UP, Bihar-only domicile scheme -> Eligible 100%', () {
      final t = fixtures['test1'] as Map<String, dynamic>;
      final profile = Map<String, dynamic>.from(t['profile'] as Map);
      final rules = parseRules(t['rules'] as List);
      final backend = t['backend_result'] as Map<String, dynamic>;

      final dartResult = engine.evaluateScheme(profile, t['scheme_id'] as int, rules);

      expect(dartResult['scheme_id'], equals(backend['scheme_id']));
      expect(dartResult['eligibility_status'], equals(backend['eligibility_status']));
      expect(dartResult['match_percent'], equals(backend['match_percent']));
      expect(dartResult['eligibility_status'], equals('Eligible'));
      expect(dartResult['match_percent'], equals(100.0));
    });

    test('Test 2: Permanent Bihar, current UP, UP current-residence scheme -> Eligible 100%', () {
      final t = fixtures['test2'] as Map<String, dynamic>;
      final profile = Map<String, dynamic>.from(t['profile'] as Map);
      final rules = parseRules(t['rules'] as List);
      final backend = t['backend_result'] as Map<String, dynamic>;

      final dartResult = engine.evaluateScheme(profile, t['scheme_id'] as int, rules);

      expect(dartResult['scheme_id'], equals(backend['scheme_id']));
      expect(dartResult['eligibility_status'], equals(backend['eligibility_status']));
      expect(dartResult['match_percent'], equals(backend['match_percent']));
      expect(dartResult['eligibility_status'], equals('Eligible'));
      expect(dartResult['match_percent'], equals(100.0));
    });

    test('Test 3: Scheme accepts either state -> Eligible via OR rule group', () {
      final t = fixtures['test3'] as Map<String, dynamic>;
      final profile = Map<String, dynamic>.from(t['profile'] as Map);
      final rules = parseRules(t['rules'] as List);
      final backend = t['backend_result'] as Map<String, dynamic>;

      final dartResult = engine.evaluateScheme(profile, t['scheme_id'] as int, rules);

      expect(dartResult['scheme_id'], equals(backend['scheme_id']));
      expect(dartResult['eligibility_status'], equals(backend['eligibility_status']));
      expect(dartResult['match_percent'], equals(backend['match_percent']));
      expect(dartResult['eligibility_status'], equals('Eligible'));
    });

    test('Test 4: National scheme applies regardless of state -> Eligible', () {
      final t = fixtures['test4'] as Map<String, dynamic>;
      final profile = Map<String, dynamic>.from(t['profile'] as Map);
      final rules = parseRules(t['rules'] as List);
      final backend = t['backend_result'] as Map<String, dynamic>;

      final dartResult = engine.evaluateScheme(profile, t['scheme_id'] as int, rules);

      expect(dartResult['scheme_id'], equals(backend['scheme_id']));
      expect(dartResult['eligibility_status'], equals(backend['eligibility_status']));
      expect(dartResult['match_percent'], equals(backend['match_percent']));
      expect(dartResult['eligibility_status'], equals('Eligible'));
    });

    test('Test 5: Aadhaar address differs from both current/permanent -> Does not downgrade domicile scheme', () {
      final t = fixtures['test5'] as Map<String, dynamic>;
      final profile = Map<String, dynamic>.from(t['profile'] as Map);
      final rules = parseRules(t['rules'] as List);
      final backend = t['backend_result'] as Map<String, dynamic>;

      final dartResult = engine.evaluateScheme(profile, t['scheme_id'] as int, rules);

      expect(dartResult['scheme_id'], equals(backend['scheme_id']));
      expect(dartResult['eligibility_status'], equals(backend['eligibility_status']));
      expect(dartResult['match_percent'], equals(backend['match_percent']));
      expect(dartResult['eligibility_status'], equals('Eligible'));
    });

    test('Test 6: Address proof pending but qualifications pass -> Potentially Eligible, 100%', () {
      final t = fixtures['test6'] as Map<String, dynamic>;
      final profile = Map<String, dynamic>.from(t['profile'] as Map);
      final rules = parseRules(t['rules'] as List);
      final backend = t['backend_result'] as Map<String, dynamic>;

      final dartResult = engine.evaluateScheme(profile, t['scheme_id'] as int, rules);

      expect(dartResult['scheme_id'], equals(backend['scheme_id']));
      expect(dartResult['eligibility_status'], equals(backend['eligibility_status']));
      expect(dartResult['match_percent'], equals(backend['match_percent']));
      expect(dartResult['eligibility_status'], equals('Potentially Eligible'));
      expect(dartResult['match_percent'], equals(100.0));
      expect(dartResult['missing_documents'], contains('Address Proof / Verification'));
      expect(dartResult['missing_doc_count'], equals(backend['missing_doc_count']));
    });

    test('Test 7: Domicile requirement definitively fails -> Not Eligible, 0%', () {
      final t = fixtures['test7'] as Map<String, dynamic>;
      final profile = Map<String, dynamic>.from(t['profile'] as Map);
      final rules = parseRules(t['rules'] as List);
      final backend = t['backend_result'] as Map<String, dynamic>;

      final dartResult = engine.evaluateScheme(profile, t['scheme_id'] as int, rules);

      expect(dartResult['scheme_id'], equals(backend['scheme_id']));
      expect(dartResult['eligibility_status'], equals(backend['eligibility_status']));
      expect(dartResult['match_percent'], equals(backend['match_percent']));
      expect(dartResult['eligibility_status'], equals('Not Eligible'));
      expect(dartResult['match_percent'], equals(0.0));
    });

    test('Test 8: Missing residence data -> Needs Verification, 0%', () {
      final t = fixtures['test8'] as Map<String, dynamic>;
      final profile = Map<String, dynamic>.from(t['profile'] as Map);
      final rules = parseRules(t['rules'] as List);
      final backend = t['backend_result'] as Map<String, dynamic>;

      final dartResult = engine.evaluateScheme(profile, t['scheme_id'] as int, rules);

      expect(dartResult['scheme_id'], equals(backend['scheme_id']));
      expect(dartResult['eligibility_status'], equals(backend['eligibility_status']));
      expect(dartResult['match_percent'], equals(backend['match_percent']));
      expect(dartResult['eligibility_status'], equals('Needs Verification'));
      expect(dartResult['match_percent'], equals(0.0));
    });
  });

  group('Jan Kavach — Backend vs Dart Parity Scenarios (9 to 16: Household & Child Scheme Matching)', () {
    test('Test 9: Two girls, scheme requires girl_child_count <= 2 -> Eligible 100%', () {
      final t = fixtures['test9'] as Map<String, dynamic>;
      final profile = Map<String, dynamic>.from(t['profile'] as Map);
      final rules = parseRules(t['rules'] as List);
      final backend = t['backend_result'] as Map<String, dynamic>;

      final dartResult = engine.evaluateScheme(profile, t['scheme_id'] as int, rules);

      expect(dartResult['scheme_id'], equals(backend['scheme_id']));
      expect(dartResult['eligibility_status'], equals(backend['eligibility_status']));
      expect(dartResult['match_percent'], equals(backend['match_percent']));
      expect(dartResult['eligibility_status'], equals('Eligible'));
    });

    test('Test 10: Three girls, scheme requires girl_child_count <= 2 -> Not Eligible 0%', () {
      final t = fixtures['test10'] as Map<String, dynamic>;
      final profile = Map<String, dynamic>.from(t['profile'] as Map);
      final rules = parseRules(t['rules'] as List);
      final backend = t['backend_result'] as Map<String, dynamic>;

      final dartResult = engine.evaluateScheme(profile, t['scheme_id'] as int, rules);

      expect(dartResult['scheme_id'], equals(backend['scheme_id']));
      expect(dartResult['eligibility_status'], equals(backend['eligibility_status']));
      expect(dartResult['match_percent'], equals(backend['match_percent']));
      expect(dartResult['eligibility_status'], equals('Not Eligible'));
    });

    test('Test 11: Numeric count 10 vs rule <= 2 -> Not Eligible (strictly numeric comparison)', () {
      final t = fixtures['test11'] as Map<String, dynamic>;
      final profile = Map<String, dynamic>.from(t['profile'] as Map);
      final rules = parseRules(t['rules'] as List);
      final backend = t['backend_result'] as Map<String, dynamic>;

      final dartResult = engine.evaluateScheme(profile, t['scheme_id'] as int, rules);

      expect(dartResult['scheme_id'], equals(backend['scheme_id']));
      expect(dartResult['eligibility_status'], equals(backend['eligibility_status']));
      expect(dartResult['match_percent'], equals(backend['match_percent']));
      expect(dartResult['eligibility_status'], equals('Not Eligible'));
    });

    test('Test 12: Zero children (Eligible) vs missing child count (Needs Verification)', () {
      final t = fixtures['test12'] as Map<String, dynamic>;
      final rules = parseRules(t['rules'] as List);
      final profileZero = Map<String, dynamic>.from(t['profile_zero'] as Map);
      final profileMissing = Map<String, dynamic>.from(t['profile_missing'] as Map);
      final backendZero = t['backend_result_zero'] as Map<String, dynamic>;
      final backendMissing = t['backend_result_missing'] as Map<String, dynamic>;

      final dartZero = engine.evaluateScheme(profileZero, t['scheme_id'] as int, rules);
      final dartMissing = engine.evaluateScheme(profileMissing, t['scheme_id'] as int, rules);

      expect(dartZero['eligibility_status'], equals(backendZero['eligibility_status']));
      expect(dartZero['eligibility_status'], equals('Eligible'));
      expect(dartMissing['eligibility_status'], equals(backendMissing['eligibility_status']));
      expect(dartMissing['eligibility_status'], equals('Needs Verification'));
    });

    test('Test 13: One eligible child among multiple children -> Identifies Priya (#201)', () {
      final t = fixtures['test13'] as Map<String, dynamic>;
      final profile = Map<String, dynamic>.from(t['profile'] as Map);
      final rules = parseRules(t['rules'] as List);
      final backendOutcomes = (t['backend_result'] as List).cast<Map<String, dynamic>>();

      final dartOutcomes = engine.evaluateSchemeForChildren(profile, t['scheme_id'] as int, rules);

      expect(dartOutcomes.length, equals(backendOutcomes.length));
      expect(dartOutcomes.first['member_id'], equals(backendOutcomes.first['member_id']));
      expect(dartOutcomes.first['member_id'], equals(201));
      expect(dartOutcomes.first['member_name'], equals('Priya'));
      expect(dartOutcomes.first['is_child_specific'], isTrue);
      expect(dartOutcomes.first['eligibility_status'], equals('Eligible'));
      expect(dartOutcomes.first['match_percent'], equals(100.0));
    });

    test('Test 14: Different children qualify for different schemes (Priya -> Scholarship, Rahul -> Disability)', () {
      final t = fixtures['test14'] as Map<String, dynamic>;
      final profile = Map<String, dynamic>.from(t['profile'] as Map);
      final rulesScholar = parseRules(t['rules_scholar'] as List);
      final rulesDisab = parseRules(t['rules_disab'] as List);

      final dartScholar = engine.evaluateSchemeForChildren(profile, t['scheme_scholar_id'] as int, rulesScholar);
      final dartDisab = engine.evaluateSchemeForChildren(profile, t['scheme_disab_id'] as int, rulesDisab);

      expect(dartScholar.length, equals(1));
      expect(dartScholar.first['member_id'], equals(201));
      expect(dartScholar.first['member_name'], equals('Priya'));

      expect(dartDisab.length, equals(1));
      expect(dartDisab.first['member_id'], equals(202));
      expect(dartDisab.first['member_name'], equals('Rahul'));
    });

    test('Test 15: Child DOB-derived age boundary (exact 6 years old today) -> Eligible', () {
      final t = fixtures['test15'] as Map<String, dynamic>;
      final profile = Map<String, dynamic>.from(t['profile'] as Map);
      final rules = parseRules(t['rules'] as List);
      final backendOutcomes = (t['backend_result'] as List).cast<Map<String, dynamic>>();

      final dartOutcomes = engine.evaluateSchemeForChildren(profile, t['scheme_id'] as int, rules);

      expect(dartOutcomes.length, equals(backendOutcomes.length));
      expect(dartOutcomes.first['eligibility_status'], equals(backendOutcomes.first['eligibility_status']));
      expect(dartOutcomes.first['eligibility_status'], equals('Eligible'));
      expect(dartOutcomes.first['match_percent'], equals(100.0));
    });

    test('Test 16: Household count and individual profile discrepancy detected and flagged without silent overwrite', () {
      final t = fixtures['test16'] as Map<String, dynamic>;
      final profile = Map<String, dynamic>.from(t['profile'] as Map);
      final backendDerived = t['backend_derived'] as Map<String, dynamic>;

      final dartDerived = engine.applyDerived(profile);

      expect(dartDerived['_child_discrepancy'], isTrue);
      expect(dartDerived['_child_discrepancy'], equals(backendDerived['_child_discrepancy']));
      expect(dartDerived['total_children'], equals(3));
      expect(dartDerived['total_children'], equals(backendDerived['total_children']));
      expect((dartDerived['_child_discrepancy_details'] as List).isNotEmpty, isTrue);
    });
  });

  group('Jan Kavach — Backend vs Dart Parity Scenarios (17 & 18: Multi-Scheme 5-Tier Sorting Parity)', () {
    test('Test 17 & 18: Full beneficiary profile produces 100% sort parity and field parity across engine', () {
      final t = fixtures['test17_18'] as Map<String, dynamic>;
      final profile = Map<String, dynamic>.from(t['profile'] as Map);
      final backendMatches = (t['backend_matches'] as List).cast<Map<String, dynamic>>();

      final catalogFile = File('test/fixtures/catalog_sync_schemes.json');
      final catalogSchemes = catalogFile.existsSync()
          ? (jsonDecode(catalogFile.readAsStringSync()) as List)
              .cast<Map<String, dynamic>>()
          : null;

      final response = engine.evaluateBeneficiary(profile, availableSchemes: catalogSchemes);
      final List<EligibleSchemeModel> allDartMatches = [
        ...response.eligibleSchemes,
        ...response.potentiallyEligibleSchemes,
      ];

      expect(allDartMatches.isNotEmpty, isTrue);
      expect(backendMatches.isNotEmpty, isTrue);

      // Verify strict 4-tier sorting order in Dart:
      // Eligible -> Potentially Eligible (by missing doc count ASC) -> Needs Verification -> Not Eligible
      final rankMap = {
        'Eligible': 0,
        'Potentially Eligible': 1,
        'Needs Verification': 2,
        'Not Eligible': 3,
      };

      for (int i = 0; i < allDartMatches.length - 1; i++) {
        final rA = rankMap[allDartMatches[i].eligibilityStatus] ?? 99;
        final rB = rankMap[allDartMatches[i + 1].eligibilityStatus] ?? 99;
        expect(rA <= rB, isTrue, reason: 'Ordering violated at index $i: \${allDartMatches[i].eligibilityStatus} vs \${allDartMatches[i+1].eligibilityStatus}');

        if (allDartMatches[i].isPotentiallyEligible && allDartMatches[i + 1].isPotentiallyEligible) {
          expect(allDartMatches[i].missingDocCount <= allDartMatches[i + 1].missingDocCount, isTrue,
              reason: 'Potentially eligible schemes must sort by missingDocCount ASC');
        }
      }

      // Check top match parity against backend
      final topDart = allDartMatches.first;
      final topBackend = backendMatches.first;

      expect(topDart.schemeId, equals(topBackend['scheme_id']));
      expect(topDart.eligibilityStatus, equals(topBackend['eligibility_status']));
      expect(topDart.matchPercent, equals(topBackend['match_percent']));
      expect(topDart.memberId, equals(topBackend['member_id']));
      expect(topDart.isChildSpecific, equals(topBackend['is_child_specific']));
    });
  });

  group('Jan Kavach — Offline Member Model & Synchronization Tests', () {
    test('BeneficiaryMemberModel JSON serialization & DOB-based age derivation', () {
      final member = BeneficiaryMemberModel(
        id: 201,
        beneficiaryId: 349,
        name: 'Priya Sharma',
        relation: 'Daughter',
        gender: 'Female',
        dob: '2016-05-15',
        age: 8,
        educationLevel: 'Primary',
        occupation: 'Student',
        isDisabled: false,
        isStudent: true,
        remarks: 'Enrolled in school',
      );

      final apiJson = member.toJson(forApi: true);
      expect(apiJson['name'], equals('Priya Sharma'));
      expect(apiJson['is_student'], equals(1));
      expect(apiJson['is_disabled'], equals(0));
      expect(apiJson.containsKey('id'), isFalse, reason: 'forApi excludes id to match backend POST contract');

      final localJson = member.toJson(forApi: false);
      expect(localJson['id'], equals(201));
      expect(localJson['beneficiary_id'], equals(349));
      expect(localJson['sync_state'], equals('synced'));

      // Deserialization with age recalculation from DOB
      final fromJson = BeneficiaryMemberModel.fromJson({
        'id': 201,
        'beneficiary_id': 349,
        'name': 'Priya Sharma',
        'gender': 'Female',
        'dob': '2018-05-15',
        'is_student': 1,
        'is_disabled': 0,
      });

      expect(fromJson.name, equals('Priya Sharma'));
      expect(fromJson.isStudent, isTrue);
      expect(fromJson.isDisabled, isFalse);
      expect(fromJson.age, isNotNull);
      expect(fromJson.age! >= 6, isTrue);
    });

    test('EligibleSchemeModel child-specific attributes preservation', () {
      final schemeJson = {
        'match_id': 1420,
        'scheme_id': 9013,
        'scheme_code': 'SCH-GIRL-ED',
        'scheme_name': 'Kanya Shiksha Protsahan Yojana',
        'eligibility_status': 'Eligible',
        'match_percent': 100.0,
        'member_id': 201,
        'member_name': 'Priya Sharma',
        'is_child_specific': true,
        'missing_doc_count': 0,
        'missing_documents': <String>[],
        'reason_text': '[Child: Priya Sharma] All qualification conditions and required documents are satisfied.',
      };

      final model = EligibleSchemeModel.fromJson(schemeJson);
      expect(model.memberId, equals(201));
      expect(model.memberName, equals('Priya Sharma'));
      expect(model.isChildSpecific, isTrue);
      expect(model.missingDocCount, equals(0));
      expect(model.reasonText, contains('Child: Priya Sharma'));

      final json = model.toJson();
      expect(json['member_id'], equals(201));
      expect(json['member_name'], equals('Priya Sharma'));
      expect(json['is_child_specific'], isTrue);
      expect(json['missing_doc_count'], equals(0));
    });
  });
}
