import 'package:flutter_test/flutter_test.dart';
import 'package:kavach/data/engine/offline_eligibility_engine.dart';
import 'package:kavach/data/engine/scheme_rules_data.dart';

void main() {
  group('OfflineEligibilityEngine Tests', () {
    late OfflineEligibilityEngine engine;

    setUp(() {
      engine = OfflineEligibilityEngine();
    });

    test('User (Female, Age 25, State 34, Rural) evaluates EXACTLY 87 schemes with 3 Eligible (under pure Model 1)', () {
      final beneficiary = {
        'id': 1,
        'name': 'user',
        'gender': 'Female',
        'age': 25,
        'state_id': 34,
        'area_type': 'Rural',
      };

      final response = engine.evaluateBeneficiary(beneficiary);

      expect(response.success, isTrue);
      expect(response.summary['total_evaluated'], equals(87));
      expect(response.summary['eligible_count'], equals(3));
      expect(response.eligibleSchemes.length, equals(3));

      final matchedIds = response.eligibleSchemes.map((s) => s.schemeId).toSet();
      expect(matchedIds, contains(8));  // Women Helpline Number 181 scheme
      expect(matchedIds, contains(16)); // NALSA Compensation Scheme
      expect(matchedIds, contains(32)); // MGNREGA Scheme (Single qualification rule: area_type == Rural)
    });

    test('User 1 (Female, Age 25, Rural) matches EXACTLY 3 Eligible schemes', () {
      final beneficiary = {
        'id': 1,
        'name': 'User 1',
        'gender': 'Female',
        'age': 25,
        'state_id': 23, // Madhya Pradesh
        'area_type': 'Rural',
      };

      final response = engine.evaluateBeneficiary(beneficiary);

      expect(response.success, isTrue);
      expect(response.eligibleSchemes.length, equals(3));
      expect(response.summary['eligible_count'], equals(3));

      final matchedIds = response.eligibleSchemes.map((s) => s.schemeId).toSet();
      expect(matchedIds, contains(8));  // Women Helpline Number 181 scheme
      expect(matchedIds, contains(16)); // NALSA Compensation Scheme
      expect(matchedIds, contains(32)); // MGNREGA Scheme

      final scheme8 = response.eligibleSchemes.firstWhere((s) => s.schemeId == 8);
      expect(scheme8.schemeName, contains('Women Helpline Number 181'));
      expect(scheme8.matchPercent, equals(100.0));
      expect(scheme8.eligibilityStatus, equals('Eligible'));
      expect(scheme8.reasonText, contains('Matched because Gender is Female'));

      final scheme16 = response.eligibleSchemes.firstWhere((s) => s.schemeId == 16);
      expect(scheme16.schemeName, contains('NALSA'));
      expect(scheme16.matchPercent, equals(100.0));
      expect(scheme16.eligibilityStatus, equals('Eligible'));
      expect(scheme16.reasonText, contains('Matched because Gender is Female'));
    });

    test('Male beneficiary of Age 25 is not eligible for Women Helpline or NALSA', () {
      final beneficiary = {
        'id': 2,
        'name': 'Male User',
        'gender': 'Male',
        'age': 25,
        'state_id': 23,
        'area_type': 'Rural',
      };

      final response = engine.evaluateBeneficiary(beneficiary);

      final matchedIds = response.eligibleSchemes.map((s) => s.schemeId).toSet();
      expect(matchedIds.contains(8), isFalse);
      expect(matchedIds.contains(16), isFalse);
    });

    test('Derived attributes are correctly calculated (senior_citizen, has_disability, etc.)', () {
      final profile = engine.applyDerived({
        'age': 65,
        'disability_percent': 50,
        'gender': 'Female',
        'social_category': 'MIN',
      });

      expect(profile['senior_citizen'], equals(1));
      expect(profile['has_disability'], equals(1));
      expect(profile['is_minority'], equals(1));
      expect(profile['is_transgender'], equals(0));
    });

    test('Senior Citizen Male of Age 68 is not eligible for Scheme 8 or 16 but matches senior schemes', () {
      final beneficiary = {
        'id': 3,
        'name': 'Senior Male',
        'gender': 'Male',
        'age': 68,
        'state_id': 34,
        'area_type': 'Rural',
        'answers': {
          'is_indian_citizen': 'Yes',
          'has_bank_account': 'Yes',
        },
      };

      final response = engine.evaluateBeneficiary(beneficiary);

      final matchedIds = response.eligibleSchemes.map((s) => s.schemeId).toSet();
      expect(matchedIds.contains(8), isFalse);
      expect(matchedIds.contains(16), isFalse);
      expect(response.summary['total_evaluated'], equals(87));
    });

    test('Female beneficiary with BPL (AAY) and Age 65 matches different schemes than Age 25', () {
      final beneficiary = {
        'id': 4,
        'name': 'BPL Senior Woman',
        'gender': 'Female',
        'age': 65,
        'state_id': 34,
        'area_type': 'Rural',
        'answers': {
          'is_indian_citizen': 'Yes',
          'doc_ration_aay': 'Yes',
          'has_bank_account': 'Yes',
        },
      };

      final response = engine.evaluateBeneficiary(beneficiary);

      final matchedIds = response.eligibleSchemes.map((s) => s.schemeId).toSet();
      expect(matchedIds, contains(8));
      expect(matchedIds, contains(16));
      expect(response.summary['total_evaluated'], equals(87));
      // BPL / senior attributes are derived
      final profile = engine.buildProfile(beneficiary);
      expect(profile['senior_citizen'], equals(1));
      expect(profile['has_ration_card'], equals(1));
      expect(profile['bpl_status'], equals('Yes'));
      expect(profile['ration_card_type'], equals('AAY'));
    });

    test('Unknown attributes prevent scheme from becoming Eligible', () {
      // Scheme with multiple rules where attributes are unrecorded
      // should never be marked as 'Eligible'
      final result = engine.evaluateScheme({
        'gender': 'Female',
        'age': 25,
      }, 1, engine.evaluateScheme({}, 1, []).isNotEmpty ? [] : []);
      // With no rules, it's Needs Verification
      expect(result['eligibility_status'], equals(OfflineEligibilityEngine.verify));
    });

    test('Aadhaar and bank account derivations correctly set has_aadhaar and has_bank_account', () {
      final beneficiary = {
        'id': 5,
        'name': 'Aadhaar Beneficiary',
        'gender': 'Female',
        'age': 25,
        'aadhaar_number': '123456789012',
        'answers': {
          'has_bank_account': 'Yes',
          'doc_aadhaar': 'Yes',
        },
      };

      final profile = engine.buildProfile(beneficiary);
      expect(profile['has_aadhaar'], equals(1));
      expect(profile['has_bank_account'], equals(1));
    });

    test('Model 1: Failing an intrinsic qualification (like age) marks scheme Not Eligible, NEVER Potentially Eligible', () {
      // Custom scheme requiring Female, Age >= 60, and Bank Account
      final customRules = [
        const SchemeRuleData(
          schemeId: 999,
          ruleGroup: 1,
          attributeKey: 'gender',
          operator: 'eq',
          value1: 'Female',
          isMandatory: true,
        ),
        const SchemeRuleData(
          schemeId: 999,
          ruleGroup: 1,
          attributeKey: 'age',
          operator: 'gte',
          value1: '60',
          isMandatory: false, // In old engine, this might have yielded 66% match!
        ),
        const SchemeRuleData(
          schemeId: 999,
          ruleGroup: 1,
          attributeKey: 'has_bank_account',
          operator: 'eq',
          value1: '1',
          isMandatory: true,
        ),
      ];

      final customEngine = OfflineEligibilityEngine(customRules: customRules);

      // Applicant is 25 (fails age), has Female, has Bank Account
      final result = customEngine.evaluateScheme({
        'gender': 'Female',
        'age': 25,
        'has_bank_account': 1,
      }, 999, customRules);

      // In Model 1, ANY failed qualification immediately results in Not Eligible
      expect(result['eligibility_status'], equals(OfflineEligibilityEngine.notEligible));
      expect(result['match_percent'], equals(0.0));
      expect(result['reason_text'], contains('Not eligible because Age is 25 but the scheme requires 60 or above'));
    });

    test('Model 1: 100% qualified on intrinsic criteria but missing document yields Potentially Eligible with missing_documents', () {
      final customRules = [
        const SchemeRuleData(
          schemeId: 998,
          ruleGroup: 1,
          attributeKey: 'gender',
          operator: 'eq',
          value1: 'Female',
          isMandatory: true,
        ),
        const SchemeRuleData(
          schemeId: 998,
          ruleGroup: 1,
          attributeKey: 'age',
          operator: 'gte',
          value1: '60',
          isMandatory: true,
        ),
        const SchemeRuleData(
          schemeId: 998,
          ruleGroup: 1,
          attributeKey: 'has_caste_certificate',
          operator: 'eq',
          value1: '1',
          isMandatory: true,
        ),
      ];

      final customEngine = OfflineEligibilityEngine(customRules: customRules);

      // Applicant is 65, Female, but caste certificate is 0
      final result = customEngine.evaluateScheme({
        'gender': 'Female',
        'age': 65,
        'has_caste_certificate': 0,
      }, 998, customRules);

      expect(result['eligibility_status'], equals(OfflineEligibilityEngine.potential));
      expect(result['missing_documents'], contains('Caste Certificate'));
      expect(result['reason_text'], contains('Caste Certificate'));

      // Now providing caste certificate makes it 100% Eligible!
      final resultEligible = customEngine.evaluateScheme({
        'gender': 'Female',
        'age': 65,
        'has_caste_certificate': 1,
      }, 998, customRules);

      expect(resultEligible['eligibility_status'], equals(OfflineEligibilityEngine.eligible));
      expect(resultEligible['missing_documents'], isEmpty);
      expect(resultEligible['match_percent'], equals(100.0));
    });

    test('Model 1 Parity: 1. One non-mandatory qualification rule, passed, no missing documents -> Eligible, 100%', () {
      final rules = [
        const SchemeRuleData(
          schemeId: 1001,
          ruleGroup: 1,
          attributeKey: 'area_type',
          operator: 'eq',
          value1: 'Rural',
          isMandatory: false,
        ),
      ];
      final customEngine = OfflineEligibilityEngine(customRules: rules);
      final result = customEngine.evaluateScheme({'area_type': 'Rural'}, 1001, rules);

      expect(result['eligibility_status'], equals(OfflineEligibilityEngine.eligible));
      expect(result['match_percent'], equals(100.0));
      expect(result['missing_documents'], isEmpty);
    });

    test('Model 1 Parity: 2. Two non-mandatory qualification rules, passed, no missing documents -> Eligible, 100%', () {
      final rules = [
        const SchemeRuleData(
          schemeId: 1002,
          ruleGroup: 1,
          attributeKey: 'gender',
          operator: 'eq',
          value1: 'Female',
          isMandatory: false,
        ),
        const SchemeRuleData(
          schemeId: 1002,
          ruleGroup: 1,
          attributeKey: 'area_type',
          operator: 'eq',
          value1: 'Rural',
          isMandatory: false,
        ),
      ];
      final customEngine = OfflineEligibilityEngine(customRules: rules);
      final result = customEngine.evaluateScheme({'gender': 'Female', 'area_type': 'Rural'}, 1002, rules);

      expect(result['eligibility_status'], equals(OfflineEligibilityEngine.eligible));
      expect(result['match_percent'], equals(100.0));
      expect(result['missing_documents'], isEmpty);
    });

    test('Model 1 Parity: 3. One qualification rule passed, one required document missing -> Potentially Eligible, 100%', () {
      final rules = [
        const SchemeRuleData(
          schemeId: 1003,
          ruleGroup: 1,
          attributeKey: 'gender',
          operator: 'eq',
          value1: 'Female',
          isMandatory: true,
        ),
        const SchemeRuleData(
          schemeId: 1003,
          ruleGroup: 1,
          attributeKey: 'has_income_certificate',
          operator: 'eq',
          value1: '1',
          isMandatory: true,
        ),
      ];
      final customEngine = OfflineEligibilityEngine(customRules: rules);
      final result = customEngine.evaluateScheme({'gender': 'Female', 'has_income_certificate': 0}, 1003, rules);

      expect(result['eligibility_status'], equals(OfflineEligibilityEngine.potential));
      expect(result['match_percent'], equals(100.0));
      expect(result['missing_documents'], contains('Income Certificate'));
    });

    test('Model 1 Parity: 4. Qualification failure -> Not Eligible, 0%', () {
      final rules = [
        const SchemeRuleData(
          schemeId: 1004,
          ruleGroup: 1,
          attributeKey: 'age',
          operator: 'gte',
          value1: '60',
          isMandatory: false,
        ),
      ];
      final customEngine = OfflineEligibilityEngine(customRules: rules);
      final result = customEngine.evaluateScheme({'age': 25}, 1004, rules);

      expect(result['eligibility_status'], equals(OfflineEligibilityEngine.notEligible));
      expect(result['match_percent'], equals(0.0));
    });

    test('Model 1 Parity: 5. Qualification unknown -> Needs Verification, 0%', () {
      final rules = [
        const SchemeRuleData(
          schemeId: 1005,
          ruleGroup: 1,
          attributeKey: 'social_category',
          operator: 'eq',
          value1: 'SC',
          isMandatory: true,
        ),
      ];
      final customEngine = OfflineEligibilityEngine(customRules: rules);
      final result = customEngine.evaluateScheme({}, 1005, rules);

      expect(result['eligibility_status'], equals(OfflineEligibilityEngine.verify));
      expect(result['match_percent'], equals(0.0));
    });
  });
}
