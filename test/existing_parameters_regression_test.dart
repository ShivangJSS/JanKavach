import 'package:flutter_test/flutter_test.dart';
import 'package:kavach/data/engine/offline_eligibility_engine.dart';
import 'package:kavach/data/engine/scheme_rules_data.dart';

void main() {
  group('Jan Kavach — Existing Eligibility Parameters Regression Tests', () {
    late OfflineEligibilityEngine engine;

    setUp(() {
      engine = OfflineEligibilityEngine();
    });

    test('1. Age qualification regression: applicant age >= 60 qualifies, age < 60 fails', () {
      final rules = [
        const SchemeRuleData(
          schemeId: 101,
          ruleGroup: 1,
          attributeKey: 'age',
          operator: 'gte',
          value1: '60',
          isMandatory: true,
          description: 'Age 60 or above',
        ),
      ];

      final senior = engine.evaluateScheme({'age': 65}, 101, rules);
      expect(senior['eligibility_status'], equals(OfflineEligibilityEngine.eligible));
      expect(senior['match_percent'], equals(100.0));

      final youth = engine.evaluateScheme({'age': 25}, 101, rules);
      expect(youth['eligibility_status'], equals(OfflineEligibilityEngine.notEligible));
      expect(youth['match_percent'], equals(0.0));
      expect(youth['reason_text'], contains('Age is 25 but the scheme requires 60 or above'));
    });

    test('2. Income qualification regression: income <= 100000 qualifies, income > 100000 fails', () {
      final rules = [
        const SchemeRuleData(
          schemeId: 102,
          ruleGroup: 1,
          attributeKey: 'annual_income',
          operator: 'lte',
          value1: '100000',
          isMandatory: true,
          description: 'Annual income <= 1,00,000',
        ),
      ];

      final lowIncome = engine.evaluateScheme({'annual_income': '75000'}, 102, rules);
      expect(lowIncome['eligibility_status'], equals(OfflineEligibilityEngine.eligible));
      expect(lowIncome['match_percent'], equals(100.0));

      final highIncome = engine.evaluateScheme({'annual_income': '150000'}, 102, rules);
      expect(highIncome['eligibility_status'], equals(OfflineEligibilityEngine.notEligible));
      expect(highIncome['match_percent'], equals(0.0));
    });

    test('3. Gender qualification regression: Female qualifies for Women scheme, Male is Not Eligible', () {
      final rules = [
        const SchemeRuleData(
          schemeId: 103,
          ruleGroup: 1,
          attributeKey: 'gender',
          operator: 'eq',
          value1: 'Female',
          isMandatory: true,
          description: 'Female only',
        ),
      ];

      final woman = engine.evaluateScheme({'gender': 'Female'}, 103, rules);
      expect(woman['eligibility_status'], equals(OfflineEligibilityEngine.eligible));

      final man = engine.evaluateScheme({'gender': 'Male'}, 103, rules);
      expect(man['eligibility_status'], equals(OfflineEligibilityEngine.notEligible));
    });

    test('4. Permanent state and district qualification regression', () {
      final rules = [
        const SchemeRuleData(
          schemeId: 104,
          ruleGroup: 1,
          attributeKey: 'state_id',
          operator: 'eq',
          value1: '10',
          isMandatory: true,
          description: 'Permanent state Bihar',
        ),
        const SchemeRuleData(
          schemeId: 104,
          ruleGroup: 1,
          attributeKey: 'district_id',
          operator: 'eq',
          value1: '201',
          isMandatory: true,
          description: 'District 201',
        ),
      ];

      final match = engine.evaluateScheme({'state_id': 10, 'district_id': 201}, 104, rules);
      expect(match['eligibility_status'], equals(OfflineEligibilityEngine.eligible));

      final mismatchState = engine.evaluateScheme({'state_id': 23, 'district_id': 201}, 104, rules);
      expect(mismatchState['eligibility_status'], equals(OfflineEligibilityEngine.notEligible));

      final mismatchDistrict = engine.evaluateScheme({'state_id': 10, 'district_id': 999}, 104, rules);
      expect(mismatchDistrict['eligibility_status'], equals(OfflineEligibilityEngine.notEligible));
    });

    test('5. Social category / Caste qualification regression: SC/ST any_of rule', () {
      final rules = [
        const SchemeRuleData(
          schemeId: 105,
          ruleGroup: 1,
          attributeKey: 'social_category',
          operator: 'any_of',
          valueList: 'SC, ST',
          isMandatory: true,
          description: 'SC or ST category',
        ),
      ];

      final sc = engine.evaluateScheme({'social_category': 'SC'}, 105, rules);
      expect(sc['eligibility_status'], equals(OfflineEligibilityEngine.eligible));

      final st = engine.evaluateScheme({'social_category': 'ST'}, 105, rules);
      expect(st['eligibility_status'], equals(OfflineEligibilityEngine.eligible));

      final gen = engine.evaluateScheme({'social_category': 'GEN'}, 105, rules);
      expect(gen['eligibility_status'], equals(OfflineEligibilityEngine.notEligible));
    });

    test('6. Marital status qualification regression: Widow scheme', () {
      final rules = [
        const SchemeRuleData(
          schemeId: 106,
          ruleGroup: 1,
          attributeKey: 'marital_status',
          operator: 'eq',
          value1: 'WIDOWED',
          isMandatory: true,
          description: 'Widowed status',
        ),
      ];

      final widow = engine.evaluateScheme({'marital_status': 'WIDOWED'}, 106, rules);
      expect(widow['eligibility_status'], equals(OfflineEligibilityEngine.eligible));

      // Also derived from widow_status: 1
      final profile = engine.buildProfile({'widow_status': 1});
      expect(profile['marital_status'], equals('WIDOWED'));

      final married = engine.evaluateScheme({'marital_status': 'MARRIED'}, 106, rules);
      expect(married['eligibility_status'], equals(OfflineEligibilityEngine.notEligible));
    });

    test('7. Occupation and employment qualification regression: Daily wage / Casual worker', () {
      final rules = [
        const SchemeRuleData(
          schemeId: 107,
          ruleGroup: 1,
          attributeKey: 'employment_type',
          operator: 'eq',
          value1: 'CASUAL',
          isMandatory: true,
          description: 'Casual worker',
        ),
      ];

      final casual = engine.evaluateScheme({'employment_type': 'CASUAL'}, 107, rules);
      expect(casual['eligibility_status'], equals(OfflineEligibilityEngine.eligible));

      final salaried = engine.evaluateScheme({'employment_type': 'REGULAR_SALARIED'}, 107, rules);
      expect(salaried['eligibility_status'], equals(OfflineEligibilityEngine.notEligible));
    });

    test('8. Household girl_child_count, boy_child_count, and total_children regression', () {
      final rules = [
        const SchemeRuleData(
          schemeId: 108,
          ruleGroup: 1,
          attributeKey: 'girl_child_count',
          operator: 'gte',
          value1: '1',
          isMandatory: true,
          description: 'At least 1 girl child',
        ),
        const SchemeRuleData(
          schemeId: 108,
          ruleGroup: 1,
          attributeKey: 'total_children',
          operator: 'lte',
          value1: '2',
          isMandatory: true,
          description: 'Maximum 2 children in household',
        ),
      ];

      // 1 girl, 1 boy -> total 2 -> qualifies
      final p1 = engine.evaluateScheme({
        'girl_child_count': 1,
        'boy_child_count': 1,
        'total_children': 2,
      }, 108, rules);
      expect(p1['eligibility_status'], equals(OfflineEligibilityEngine.eligible));

      // 3 girls -> total 3 -> fails total_children rule
      final p2 = engine.evaluateScheme({
        'girl_child_count': 3,
        'boy_child_count': 0,
        'total_children': 3,
      }, 108, rules);
      expect(p2['eligibility_status'], equals(OfflineEligibilityEngine.notEligible));

      // 0 girls -> fails girl_child_count rule
      final p3 = engine.evaluateScheme({
        'girl_child_count': 0,
        'boy_child_count': 1,
        'total_children': 1,
      }, 108, rules);
      expect(p3['eligibility_status'], equals(OfflineEligibilityEngine.notEligible));
    });

    test('9. children_under_18 and children_in_school regression', () {
      final rules = [
        const SchemeRuleData(
          schemeId: 109,
          ruleGroup: 1,
          attributeKey: 'children_under_18',
          operator: 'gte',
          value1: '1',
          isMandatory: true,
          description: 'Children under 18 >= 1',
        ),
        const SchemeRuleData(
          schemeId: 109,
          ruleGroup: 1,
          attributeKey: 'children_in_school',
          operator: 'gte',
          value1: '1',
          isMandatory: true,
          description: 'Children in school >= 1',
        ),
      ];

      final schoolChild = engine.evaluateScheme({
        'children_under_18': 2,
        'children_in_school': 2,
      }, 109, rules);
      expect(schoolChild['eligibility_status'], equals(OfflineEligibilityEngine.eligible));

      final noSchool = engine.evaluateScheme({
        'children_under_18': 2,
        'children_in_school': 0,
      }, 109, rules);
      expect(noSchool['eligibility_status'], equals(OfflineEligibilityEngine.notEligible));
    });

    test('10. Document requirements & Tier 2 gating regression: missing document gives Potentially Eligible (100%)', () {
      final rules = [
        const SchemeRuleData(
          schemeId: 110,
          ruleGroup: 1,
          attributeKey: 'gender',
          operator: 'eq',
          value1: 'Female',
          isMandatory: true,
          description: 'Female',
        ),
        const SchemeRuleData(
          schemeId: 110,
          ruleGroup: 1,
          attributeKey: 'has_income_certificate',
          operator: 'eq',
          value1: '1',
          isMandatory: true,
          description: 'Income Certificate required',
        ),
      ];

      // Female, but income certificate is 0 -> 100% qualified intrinsic, missing document -> Potentially Eligible
      final pendingDoc = engine.evaluateScheme({
        'gender': 'Female',
        'has_income_certificate': 0,
      }, 110, rules);
      expect(pendingDoc['eligibility_status'], equals(OfflineEligibilityEngine.potential));
      expect(pendingDoc['match_percent'], equals(100.0));
      expect(pendingDoc['missing_documents'], contains('Income Certificate'));

      // Female, income certificate provided -> 100% Eligible
      final withDoc = engine.evaluateScheme({
        'gender': 'Female',
        'has_income_certificate': 1,
      }, 110, rules);
      expect(withDoc['eligibility_status'], equals(OfflineEligibilityEngine.eligible));
      expect(withDoc['match_percent'], equals(100.0));
      expect(withDoc['missing_documents'], isEmpty);
    });

    test('11. Additive Evaluation: Combination of existing rules (age, gender, income, caste) PLUS new address rules', () {
      final combinedRules = [
        // Existing parameters
        const SchemeRuleData(
          schemeId: 201,
          ruleGroup: 1,
          attributeKey: 'age',
          operator: 'gte',
          value1: '18',
          isMandatory: true,
          description: 'Adult 18+',
        ),
        const SchemeRuleData(
          schemeId: 201,
          ruleGroup: 1,
          attributeKey: 'gender',
          operator: 'eq',
          value1: 'Female',
          isMandatory: true,
          description: 'Female applicant',
        ),
        const SchemeRuleData(
          schemeId: 201,
          ruleGroup: 1,
          attributeKey: 'annual_income',
          operator: 'lte',
          value1: '150000',
          isMandatory: true,
          description: 'Low income <= 150000',
        ),
        const SchemeRuleData(
          schemeId: 201,
          ruleGroup: 1,
          attributeKey: 'social_category',
          operator: 'any_of',
          valueList: 'SC, ST, OBC',
          isMandatory: true,
          description: 'Reserved category',
        ),
        // Newly added address / residence parameters
        const SchemeRuleData(
          schemeId: 201,
          ruleGroup: 1,
          attributeKey: 'state_id',
          operator: 'eq',
          value1: '10',
          isMandatory: true,
          description: 'Bihar permanent domicile',
        ),
        const SchemeRuleData(
          schemeId: 201,
          ruleGroup: 1,
          attributeKey: 'current_state_id',
          operator: 'eq',
          value1: '34',
          isMandatory: true,
          description: 'Currently residing in UP',
        ),
      ];

      // Meets ALL existing parameters AND all new address parameters
      final allMet = engine.evaluateScheme({
        'age': 28,
        'gender': 'Female',
        'annual_income': '90000',
        'social_category': 'OBC',
        'state_id': 10,
        'current_state_id': 34,
      }, 201, combinedRules);
      expect(allMet['eligibility_status'], equals(OfflineEligibilityEngine.eligible));
      expect(allMet['match_percent'], equals(100.0));

      // Fails existing parameter (income too high), even if address matches
      final failsIncome = engine.evaluateScheme({
        'age': 28,
        'gender': 'Female',
        'annual_income': '200000',
        'social_category': 'OBC',
        'state_id': 10,
        'current_state_id': 34,
      }, 201, combinedRules);
      expect(failsIncome['eligibility_status'], equals(OfflineEligibilityEngine.notEligible));

      // Fails new address parameter (current state is Delhi 7 instead of 34), even if all existing pass
      final failsAddress = engine.evaluateScheme({
        'age': 28,
        'gender': 'Female',
        'annual_income': '90000',
        'social_category': 'OBC',
        'state_id': 10,
        'current_state_id': 7,
      }, 201, combinedRules);
      expect(failsAddress['eligibility_status'], equals(OfflineEligibilityEngine.notEligible));
    });
  });
}
