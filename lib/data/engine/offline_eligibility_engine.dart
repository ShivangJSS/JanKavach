import '../models/eligible_scheme_model.dart';
import 'document_matcher.dart';
import 'eligibility_attributes_data.dart';
import 'scheme_rules_data.dart';
import 'schemes_catalog_data.dart';

/// Dart implementation of the JanKavach Scheme Eligibility Engine
/// matching JanKavach\\Libraries\\EligibilityEngine with 1:1 precision.
class OfflineEligibilityEngine {
  static const String eligible = 'Eligible';
  static const String potential = 'Potentially Eligible';
  static const String verify = 'Needs Verification';
  static const String notEligible = 'Not Eligible';

  final int eligibleThreshold;
  final int potentialThreshold;

  final Map<String, EligibilityAttributeData> _attributes = {};
  final Map<int, List<SchemeRuleData>> _rulesByScheme = {};
  final List<Map<String, dynamic>> _schemesCatalog = [];
  final Map<String, Map<String, double>> _lookupOrdinals = {};
  final Map<String, Map<String, String>> _lookupLabels = {};

  OfflineEligibilityEngine({
    this.eligibleThreshold = 90,
    this.potentialThreshold = 60,
    List<SchemeRuleData>? customRules,
    List<EligibilityAttributeData>? customAttributes,
    List<Map<String, dynamic>>? customSchemes,
    Map<String, dynamic>? customLookups,
  }) {
    final attrs = customAttributes ?? kBundledAttributes;
    for (final a in attrs) {
      _attributes[a.attributeKey] = a;
    }

    final rules = customRules ?? kBundledSchemeRules;
    for (final r in rules) {
      if (r.isActive) {
        _rulesByScheme.putIfAbsent(r.schemeId, () => []).add(r);
      }
    }

    final rawCatalog = customSchemes ?? kBundledSchemes;
    _schemesCatalog.addAll(rawCatalog);

    if (customLookups != null) {
      customLookups.forEach((key, value) {
        if (value is List) {
          final Map<String, double> ordMap = {};
          final Map<String, String> labelMap = {};
          for (var i = 0; i < value.length; i++) {
            final item = value[i];
            if (item is Map) {
              final code = item['code']?.toString().trim().toLowerCase() ?? '';
              if (code.isNotEmpty) {
                final numVal = item['numeric_value'] is num
                    ? (item['numeric_value'] as num).toDouble()
                    : (double.tryParse(item['numeric_value']?.toString() ?? '') ??
                        i.toDouble());
                ordMap[code] = numVal;
                final lbl = item['label']?.toString().trim();
                if (lbl != null && lbl.isNotEmpty) {
                  labelMap[code] = lbl;
                }
              }
            }
          }
          if (ordMap.isNotEmpty) {
            _lookupOrdinals[key] = ordMap;
          }
          if (labelMap.isNotEmpty) {
            _lookupLabels[key] = labelMap;
          }
        }
      });
    }
  }

  /// Builds and normalizes profile map from beneficiary fields.
  Map<String, dynamic> buildProfile(Map<String, dynamic> beneficiary) {
    final Map<String, dynamic> profile = {};

    // 1. Direct and aliased attributes
    for (final entry in _attributes.entries) {
      final key = entry.key;
      final attr = entry.value;

      dynamic val = beneficiary[key];
      if (val == null && attr.sourceColumn != null) {
        val = beneficiary[attr.sourceColumn];
      }

      // Check common aliases
      if (val == null) {
        if (key == 'gender') {
          val = beneficiary['gender'] ?? beneficiary['sex'];
        } else if (key == 'dob') {
          val = beneficiary['dob'] ?? beneficiary['date_of_birth'];
        } else if (key == 'age') {
          val = beneficiary['age'];
        } else if (key == 'state_id') {
          val = beneficiary['state_id'] ??
              (beneficiary['state'] is Map
                  ? beneficiary['state']['id']
                  : null);
        } else if (key == 'district_id') {
          val = beneficiary['district_id'] ??
              (beneficiary['district'] is Map
                  ? beneficiary['district']['id']
                  : null);
        } else if (key == 'current_state_id') {
          val = beneficiary['current_state_id'] ??
              (beneficiary['current_address_details'] is Map
                  ? beneficiary['current_address_details']['state_id']
                  : null);
        } else if (key == 'current_district_id') {
          val = beneficiary['current_district_id'] ??
              (beneficiary['current_address_details'] is Map
                  ? beneficiary['current_address_details']['district_id']
                  : null);
        } else if (key == 'aadhaar_address_state_id') {
          val = beneficiary['aadhaar_address_state_id'];
        } else if (key == 'address_verification_status') {
          val = beneficiary['address_verification_status'];
        } else if (key == 'aadhaar_address_verification_status') {
          val = beneficiary['aadhaar_address_verification_status'];
        } else if (key == 'area_type') {
          val = beneficiary['area_type'];
        } else if (key == 'marital_status') {
          val = beneficiary['marital_status'];
        } else if (key == 'social_category') {
          val = beneficiary['social_category'] ??
              beneficiary['category'] ??
              beneficiary['caste'];
        } else if (key == 'religion') {
          val = beneficiary['religion'];
        } else if (key == 'bpl_status') {
          val = beneficiary['bpl_status'];
        } else if (key == 'annual_income') {
          val = beneficiary['annual_income'] ?? beneficiary['income'];
        } else if (key == 'ration_card_type') {
          val = beneficiary['ration_card_type'];
        }
      }

      if (val != null && val.toString().trim().isNotEmpty) {
        profile[key] = val;
      }
    }

    // 2. Unpack questionnaire / assessment answers if present
    if (beneficiary['answers'] is Map) {
      final answers = beneficiary['answers'] as Map;
      answers.forEach((k, v) {
        if (v != null && v.toString().trim().isNotEmpty) {
          profile[k.toString()] = v;
        }
      });
    }

    // 2b. Direct child count and address properties from beneficiary payload
    const directKeys = [
      'has_children',
      'girl_child_count',
      'boy_child_count',
      'total_children',
      'children_under_18',
      'children_in_school',
      'current_state_id',
      'current_district_id',
      'aadhaar_address_state_id',
      'address_verification_status',
      'aadhaar_address_verification_status',
      'same_as_permanent_address',
      'aadhaar_last4',
      'aadhaar_hash',
      'aadhaar_number',
      'has_aadhaar',
      'has_bank_account',
      'vulnerability_group',
      'marital_status',
      'occupation',
      'widow_status',
    ];
    for (final dk in directKeys) {
      if (beneficiary.containsKey(dk) &&
          !profile.containsKey(dk) &&
          !DocumentMatcher.isUnknownSentinel(beneficiary[dk])) {
        profile[dk] = beneficiary[dk];
      }
    }

    // Preserve uploaded physical documents synced from beneficiary_documents
    final rawUploadedDocs =
        beneficiary['_uploaded_documents'] ?? beneficiary['uploaded_documents'];
    if (rawUploadedDocs is List) {
      profile['_uploaded_documents'] = rawUploadedDocs
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    }

    // 2c. Household Members and Child Roster
    final List<Map<String, dynamic>> children = [];
    final List<Map<String, dynamic>> memberRows = [];

    if (beneficiary['_children'] is List) {
      for (final item in beneficiary['_children'] as List) {
        if (item is Map) {
          children.add(Map<String, dynamic>.from(item));
        }
      }
    }

    if (beneficiary['members'] is List) {
      for (final item in beneficiary['members'] as List) {
        if (item is Map) {
          final m = Map<String, dynamic>.from(item);
          memberRows.add(m);

          final rel = (m['relation'] ?? '').toString().toLowerCase();
          final dobStr = m['dob']?.toString();
          final rawAge = m['age'] is num
              ? (m['age'] as num).toInt()
              : int.tryParse(m['age']?.toString() ?? '');
          int? calcAge;
          if (dobStr != null && dobStr.isNotEmpty) {
            try {
              final parsed = DateTime.parse(dobStr);
              final now = DateTime.now();
              calcAge = now.year - parsed.year;
              if (now.month < parsed.month ||
                  (now.month == parsed.month && now.day < parsed.day)) {
                calcAge--;
              }
            } catch (_) {}
          }
          calcAge ??= rawAge;
          m['age'] = calcAge;

          final isChild = ['son', 'daughter', 'child'].contains(rel) ||
              (calcAge != null && calcAge < 18);
          if (isChild && !children.any((c) => c['id'] == m['id'] && c['name'] == m['name'])) {
            children.add(m);
          }
        }
      }
    }

    profile['_children'] = children;
    if (memberRows.isNotEmpty) {
      profile['members'] = memberRows;
    }

    // 3. Normalize categories & statuses to backend standard lookup codes
    if (profile['social_category'] != null) {
      final sc = profile['social_category'].toString().trim().toUpperCase();
      if (sc == 'GENERAL' || sc == 'GEN') {
        profile['social_category'] = 'GEN';
      } else if (sc.contains('OBC') || sc.contains('OTHER BACKWARD')) {
        profile['social_category'] = 'OBC';
      } else if (sc.contains('SC') || sc.contains('SCHEDULED CASTE')) {
        profile['social_category'] = 'SC';
      } else if (sc.contains('ST') || sc.contains('SCHEDULED TRIBE')) {
        profile['social_category'] = 'ST';
      }
    }

    if (profile['marital_status'] != null) {
      final ms = profile['marital_status'].toString().trim().toUpperCase();
      if (ms == 'SINGLE' || ms == 'UNMARRIED') {
        profile['marital_status'] = 'UNMARRIED';
      } else if (ms == 'MARRIED') {
        profile['marital_status'] = 'MARRIED';
      } else if (ms == 'WIDOW' || ms == 'WIDOWED') {
        profile['marital_status'] = 'WIDOWED';
      } else if (ms == 'DIVORCED') {
        profile['marital_status'] = 'DIVORCED';
      } else if (ms == 'SEPARATED') {
        profile['marital_status'] = 'SEPARATED';
      }
    } else if (toBool(profile['widow_status']) || toBool(beneficiary['widow_status'])) {
      profile['marital_status'] = 'WIDOWED';
    }

    // 4. Ration card & BPL derivation
    final bool isAayRation = toBool(profile['doc_ration_aay']);
    final bool isPhhRation = toBool(profile['doc_ration_phh']);
    final String rationTypeTrim =
        (profile['ration_card_type'] ?? '').toString().trim();
    if (isAayRation ||
        isPhhRation ||
        (rationTypeTrim.isNotEmpty &&
            rationTypeTrim.toUpperCase() != 'NONE')) {
      profile['has_ration_card'] = 1;
      profile['bpl_status'] = 'Yes';
      if (rationTypeTrim.isEmpty) {
        profile['ration_card_type'] = isAayRation ? 'AAY' : 'PHH';
      }
    } else if (profile['has_ration_card'] != null) {
      profile['has_ration_card'] = toBool(profile['has_ration_card']) ? 1 : 0;
    } else if (rationTypeTrim.toUpperCase() == 'NONE') {
      profile['has_ration_card'] = 0;
    }

    // 4b. Aadhaar normalization & derivation (matching EligibilityEngine.php lines 243-257)
    final parsedHasAadhaar = DocumentMatcher.parseTriStateBool(profile['has_aadhaar']);
    if (profile['has_aadhaar'] == null ||
        DocumentMatcher.isUnknownSentinel(profile['has_aadhaar'])) {
      profile.remove('has_aadhaar');
      final rawNum = (beneficiary['aadhaar_number'] ??
              beneficiary['aadhaar_last4'] ??
              profile['aadhaar_number'] ??
              profile['aadhaar_last4'])
          ?.toString()
          .replaceAll(RegExp(r'\D'), '') ??
          '';
      final rawHash = (beneficiary['aadhaar_hash'] ?? profile['aadhaar_hash'])
              ?.toString()
              .trim() ??
          '';
      final docAadhaarVal = profile['doc_aadhaar'] ??
          profile['doc_aadhaar_card'] ??
          beneficiary['doc_aadhaar'];
      final docAadhaarBool = DocumentMatcher.parseTriStateBool(docAadhaarVal);
      final docAadhaarStr = docAadhaarVal?.toString().toLowerCase().trim();
      final docAadhaarCardBool = DocumentMatcher.parseTriStateBool(profile['doc_aadhaar_card']);
      final phoneLinkedBool = DocumentMatcher.parseTriStateBool(profile['phone_aadhaar_linked']);
      if (rawNum.length == 12 ||
          rawNum.length == 4 ||
          rawHash.isNotEmpty ||
          docAadhaarBool == true ||
          docAadhaarStr == 'available' ||
          docAadhaarCardBool == true ||
          phoneLinkedBool == true) {
        profile['has_aadhaar'] = 1;
      } else if (docAadhaarBool == false) {
        profile['has_aadhaar'] = 0;
      }
    } else if (parsedHasAadhaar != null) {
      profile['has_aadhaar'] = parsedHasAadhaar ? 1 : 0;
    } else {
      profile['has_aadhaar'] = toBool(profile['has_aadhaar']) ? 1 : 0;
    }

    // 4c. Bank account normalization:
    // NULL, empty, Unknown, NA, N/A must NEVER be treated as Yes or No (PHP lines 259-266).
    final rawBankCandidate = profile['has_bank_account'] ??
        beneficiary['has_bank'] ??
        beneficiary['has_bank_account'] ??
        (beneficiary['answers'] is Map
            ? beneficiary['answers']['has_bank_account']
            : null);
    if (DocumentMatcher.isUnknownSentinel(rawBankCandidate)) {
      profile.remove('has_bank_account');
    } else {
      final parsedBank = DocumentMatcher.parseTriStateBool(rawBankCandidate);
      if (parsedBank != null) {
        profile['has_bank_account'] = parsedBank ? 1 : 0;
      } else {
        profile.remove('has_bank_account');
      }
    }

    // 4d. Certificates normalization
    if (profile['has_income_certificate'] != null) {
      profile['has_income_certificate'] =
          toBool(profile['has_income_certificate']) ? 1 : 0;
    } else if (profile['doc_income'] == 'Yes' ||
        (beneficiary['answers'] is Map &&
            beneficiary['answers']['has_income_certificate'] != null)) {
      profile['has_income_certificate'] = toBool(profile['doc_income'] ??
          beneficiary['answers']['has_income_certificate']) ? 1 : 0;
    }

    if (profile['has_caste_certificate'] != null) {
      profile['has_caste_certificate'] =
          toBool(profile['has_caste_certificate']) ? 1 : 0;
    } else if (profile['doc_caste'] == 'Yes' ||
        (beneficiary['answers'] is Map &&
            beneficiary['answers']['has_caste_certificate'] != null)) {
      profile['has_caste_certificate'] = toBool(profile['doc_caste'] ??
          beneficiary['answers']['has_caste_certificate']) ? 1 : 0;
    }

    // 5. Vulnerability groups normalization
    if (profile['vulnerability_group'] != null) {
      final vg = profile['vulnerability_group'].toString().toUpperCase();
      if (vg.contains('ELDERLY')) profile['senior_citizen'] = 1;
      if (vg.contains('PWD_CHRONIC') || vg.contains('PWD')) profile['has_disability'] = 1;
      if (vg.contains('TRIBAL')) profile['social_category'] = 'ST';
      if (vg.contains('MINORITY')) profile['is_minority'] = 1;
      if (vg.contains('MIGRANT')) profile['is_migrant'] = 1;
    }

    // 6. Disability card
    if (toBool(profile['doc_disability_card'])) {
      profile['has_disability'] = 1;
    }

    // 7. Income & Earning
    if (profile['earning_status'] != null) {
      final es = profile['earning_status'].toString().trim().toUpperCase();
      if (es == 'NO' || es == 'UNEMPLOYED') {
        profile['annual_income'] ??= 0;
      }
    }

    // 8. Fallback age calculation from DOB if age is missing
    if ((profile['age'] == null || profile['age'] == 0 || profile['age'] == '') &&
        profile['dob'] != null) {
      final dobStr = profile['dob'].toString().trim();
      final parsed = DateTime.tryParse(dobStr);
      if (parsed != null) {
        final now = DateTime.now();
        int calcAge = now.year - parsed.year;
        if (now.month < parsed.month ||
            (now.month == parsed.month && now.day < parsed.day)) {
          calcAge--;
        }
        profile['age'] = calcAge;
      }
    }

    return applyDerived(profile);
  }

  /// Derives synthetic attributes (senior_citizen, has_disability, is_farmer, total_children, etc.)
  Map<String, dynamic> applyDerived(Map<String, dynamic> raw) {
    final p = Map<String, dynamic>.from(raw);

    // Senior citizen
    if (p['age'] != null && p['age'] != '') {
      final a = (p['age'] as num?)?.toInt() ?? int.tryParse(p['age'].toString()) ?? 0;
      if (a >= 60) {
        p['senior_citizen'] = 1;
      } else {
        p['senior_citizen'] ??= 0;
      }
    }

    // Disability
    if (p['disability_status'] != null) {
      final s = p['disability_status'].toString().trim().toUpperCase();
      p['has_disability'] = (s.isNotEmpty && s != 'NONE') ? 1 : 0;
    } else if (p['disability_percent'] != null) {
      final dp = double.tryParse(p['disability_percent'].toString()) ?? 0.0;
      p['has_disability'] = (dp >= 40.0) ? 1 : 0;
    }

    // Farmer
    final farmerCat = (p['farmer_category'] ?? '').toString().trim().toUpperCase();
    final occupation = (p['occupation'] ?? '').toString().trim().toUpperCase();
    if (farmerCat.isNotEmpty || occupation.isNotEmpty) {
      final isFarmer = (farmerCat.isNotEmpty && farmerCat != 'NOT_FARMER') ||
          (occupation == 'CULTIVATOR' || occupation == 'AGRI_LABOUR');
      p['is_farmer'] = isFarmer ? 1 : 0;
    }

    // Minority
    final category = (p['social_category'] ?? '').toString().trim().toUpperCase();
    final religion = (p['religion'] ?? '').toString().trim().toUpperCase();
    if (category.isNotEmpty || religion.isNotEmpty) {
      p['is_minority'] = (category == 'MIN' ||
              const [
                'MUSLIM',
                'CHRISTIAN',
                'SIKH',
                'BUDDHIST',
                'JAIN',
                'PARSI'
              ].contains(religion))
          ? 1
          : (p['is_minority'] ?? 0);
    }

    // Ration card
    if (p['ration_card_type'] != null) {
      final card = p['ration_card_type'].toString().trim().toUpperCase();
      p['has_ration_card'] = (card.isNotEmpty && card != 'NONE') ? 1 : 0;
    } else if (p['has_ration_card'] != null) {
      p['has_ration_card'] = toBool(p['has_ration_card']) ? 1 : 0;
    }

    // Aadhaar
    if (p['has_aadhaar'] != null && !DocumentMatcher.isUnknownSentinel(p['has_aadhaar'])) {
      p['has_aadhaar'] = toBool(p['has_aadhaar']) ? 1 : 0;
    } else {
      p.remove('has_aadhaar');
      final aNum = (p['aadhaar_number'] ?? p['aadhaar_last4'])
          ?.toString()
          .replaceAll(RegExp(r'\D'), '') ??
          '';
      final aHash = (p['aadhaar_hash'] ?? '').toString().trim();
      if (aNum.length == 12 || aNum.length == 4 || aHash.isNotEmpty) {
        p['has_aadhaar'] = 1;
      }
    }

    // Bank Account: unset Unknown / NA / N/A / NULL matching PHP EligibilityEngine::applyDerived
    if (p['has_bank_account'] != null) {
      if (DocumentMatcher.isUnknownSentinel(p['has_bank_account'])) {
        p.remove('has_bank_account');
      } else {
        final parsedBank = DocumentMatcher.parseTriStateBool(p['has_bank_account']);
        if (parsedBank != null) {
          p['has_bank_account'] = parsedBank ? 1 : 0;
        } else {
          p.remove('has_bank_account');
        }
      }
    }

    // Retired questionnaire answer derivations (matching PHP Beneficiary::deriveRetiredAnswers)
    final msRaw = p['marital_status']?.toString().trim().toUpperCase() ?? '';
    if (msRaw.isNotEmpty && !p.containsKey('widow_status')) {
      p['widow_status'] = (msRaw == 'WIDOWED' || msRaw == 'WIDOW') ? 1 : 0;
    }

    final vgRaw = p['vulnerability_group']?.toString().trim() ?? '';
    if (vgRaw.isNotEmpty) {
      final groups = vgRaw
          .split(',')
          .map((e) => e.trim().toUpperCase())
          .where((e) => e.isNotEmpty)
          .toSet();
      p['is_orphan'] ??= groups.contains('ORPHAN') ? 1 : 0;
      p['violence_survivor'] ??= groups.contains('VIOLENCE') ? 1 : 0;
    }

    final occRaw = p['occupation']?.toString().trim().toUpperCase() ?? '';
    if (occRaw.isNotEmpty) {
      if (occRaw == 'GOVT_JOB') {
        p['govt_employee'] ??= 1;
      }
      p['is_student'] ??= occRaw == 'STUDENT' ? 1 : 0;
      const workerMap = <String, String>{
        'AGRI_LABOUR': 'AGRI',
        'CONSTRUCTION': 'BOCW',
        'DOMESTIC': 'DOMESTIC',
        'STREET_VENDOR': 'VENDOR',
        'ARTISAN': 'WEAVER',
        'WEAVER': 'WEAVER',
        'DAILY_WAGE': 'INFORMAL',
        'UNORGANISED': 'INFORMAL',
        'FISHERMAN': 'INFORMAL',
        'SELF_EMPLOYED': 'SELF_EMP',
        'SMALL_BUSINESS': 'SELF_EMP',
        'TRADER': 'SELF_EMP',
      };
      final mappedWorker = workerMap[occRaw];
      if (mappedWorker != null) {
        p['worker_category'] ??= mappedWorker;
      }
      if (occRaw == 'WEAVER') {
        p['handloom_weaver'] ??= 1;
      }
    }

    // Transgender
    if (p['gender'] != null) {
      final g = p['gender'].toString().trim().toLowerCase();
      p['is_transgender'] = (g == 'other') ? 1 : 0;
    }

    // Permanent / Current domicile alignment matching EligibilityEngine.php
    final st1 = p['state_id'] is num
        ? (p['state_id'] as num).toInt()
        : int.tryParse(p['state_id']?.toString() ?? '');
    final d1 = p['district_id'] is num
        ? (p['district_id'] as num).toInt()
        : int.tryParse(p['district_id']?.toString() ?? '');
    if (st1 != null) p['permanent_state_id'] ??= st1;
    if (d1 != null) p['permanent_district_id'] ??= d1;

    if (toBool(p['same_as_permanent_address'])) {
      if (st1 != null) p['current_state_id'] = st1;
      if (d1 != null) p['current_district_id'] = d1;
    }

    // Residence state list (both states supported for either_state and both_states)
    if (!p.containsKey('residence_state_id')) {
      final resStates = <int>[];
      final st1 = p['state_id'] is num ? (p['state_id'] as num).toInt() : int.tryParse(p['state_id']?.toString() ?? '');
      final st2 = p['current_state_id'] is num ? (p['current_state_id'] as num).toInt() : int.tryParse(p['current_state_id']?.toString() ?? '');
      if (st1 != null) resStates.add(st1);
      if (st2 != null && !resStates.contains(st2)) resStates.add(st2);
      p['residence_state_id'] = resStates;
    }

    // Total children derivation:
    // Derive total_children from girl_child_count + boy_child_count only when both source counts are known,
    // unless a verified total is explicitly supplied. Do not overwrite an explicitly recorded count.
    if (p['total_children'] != null && p['total_children'] != '') {
      p['total_children'] = (p['total_children'] is num)
          ? (p['total_children'] as num).toInt()
          : int.tryParse(p['total_children'].toString());
    } else if (p.containsKey('girl_child_count') && p['girl_child_count'] != null && p['girl_child_count'] != '' &&
               p.containsKey('boy_child_count') && p['boy_child_count'] != null && p['boy_child_count'] != '') {
      final g = (p['girl_child_count'] is num) ? (p['girl_child_count'] as num).toInt() : (int.tryParse(p['girl_child_count'].toString()) ?? 0);
      final b = (p['boy_child_count'] is num) ? (p['boy_child_count'] as num).toInt() : (int.tryParse(p['boy_child_count'].toString()) ?? 0);
      p['total_children'] = g + b;
    }

    // Cast child counts numerically when present
    if (p['girl_child_count'] != null && p['girl_child_count'] != '') {
      p['girl_child_count'] = (p['girl_child_count'] is num) ? (p['girl_child_count'] as num).toInt() : int.tryParse(p['girl_child_count'].toString());
    }
    if (p['boy_child_count'] != null && p['boy_child_count'] != '') {
      p['boy_child_count'] = (p['boy_child_count'] is num) ? (p['boy_child_count'] as num).toInt() : int.tryParse(p['boy_child_count'].toString());
    }

    // Check discrepancy between household counts and individual child roster
    final hasGirlCount  = p.containsKey('girl_child_count') && p['girl_child_count'] != null;
    final hasBoyCount   = p.containsKey('boy_child_count') && p['boy_child_count'] != null;
    final hasTotalCount = p.containsKey('total_children') && p['total_children'] != null;
    final childList     = (p['_children'] as List? ?? []).cast<Map<String, dynamic>>();

    if (hasTotalCount || hasGirlCount || hasBoyCount) {
      final rosterTotal = childList.length;
      final rosterGirls = childList.where((c) => (c['gender'] ?? '').toString().toLowerCase() == 'female').length;
      final rosterBoys  = childList.where((c) => (c['gender'] ?? '').toString().toLowerCase() == 'male').length;
      bool discrepancy = false;
      final List<String> details = [];

      if (hasTotalCount && (p['total_children'] as int) != rosterTotal) {
        discrepancy = true;
        details.add('Recorded total children (${p['total_children']}) differs from roster profiles ($rosterTotal)');
      }
      if (hasGirlCount && (p['girl_child_count'] as int) != rosterGirls) {
        discrepancy = true;
        details.add('Recorded girl children (${p['girl_child_count']}) differs from roster girls ($rosterGirls)');
      }
      if (hasBoyCount && (p['boy_child_count'] as int) != rosterBoys) {
        discrepancy = true;
        details.add('Recorded boy children (${p['boy_child_count']}) differs from roster boys ($rosterBoys)');
      }

      p['_child_discrepancy'] = discrepancy;
      p['_child_discrepancy_details'] = details;
    }

    return p;
  }

  /// Check if an attribute is scoped to an individual child/member.
  bool isChildAttribute(String key) {
    final lower = key.trim().toLowerCase();
    return lower.startsWith('child_') ||
        const [
          'child_gender',
          'child_age',
          'child_is_student',
          'child_education_level',
          'child_is_disabled'
        ].contains(lower);
  }

  /// Check if a scheme contains rules that apply to individual children.
  bool isChildScopedScheme(List<dynamic> rules, [Map<String, dynamic>? scheme]) {
    if (scheme != null) {
      final scope = (scheme['evaluation_scope'] ?? '').toString().toLowerCase();
      if (scope == 'member' || scope == 'child') return true;
    }
    for (final r in rules) {
      final attr = r is SchemeRuleData
          ? r.attributeKey
          : (r is Map ? r['attribute_key']?.toString() ?? '' : '');
      if (isChildAttribute(attr)) return true;
      final scope = (r is SchemeRuleData
              ? r.ruleScope
              : (r is Map ? r['rule_scope']?.toString() : null))
          ?.toLowerCase();
      if (scope == 'member' || scope == 'child') return true;
    }
    return false;
  }

  /// Evaluate an individual-child-level scheme for all children in the household.
  /// Returns a list of child outcomes (one per qualifying child, or best outcome if none qualify).
  List<Map<String, dynamic>> evaluateSchemeForChildren(
    Map<String, dynamic> profile,
    int schemeId,
    List<SchemeRuleData> rules,
  ) {
    final List<Map<String, dynamic>> children =
        (profile['_children'] as List? ?? []).cast<Map<String, dynamic>>();

    if (children.isEmpty) {
      final hasChildren = profile['has_children'];
      final hasChildLower = hasChildren?.toString().trim().toLowerCase();
      final bool definitelyNoChildren = hasChildren == 0 || hasChildren == false || hasChildLower == 'no' || hasChildLower == '0' || hasChildLower == 'false';
      final status = definitelyNoChildren ? notEligible : verify;

      return [
        {
          'scheme_id': schemeId,
          'match_percent': 0.0,
          'eligibility_status': status,
          'member_id': 0,
          'member_name': null,
          'is_child_specific': true,
          'missing_documents': <String>[],
          'available_documents': <String>[],
          'missing_doc_count': 0,
          'passed': <Map<String, dynamic>>[],
          'failed': <Map<String, dynamic>>[],
          'unknown': <Map<String, dynamic>>[],
          'passed_reasons': <Map<String, dynamic>>[],
          'failed_reasons': <Map<String, dynamic>>[],
          'unknown_reasons': <Map<String, dynamic>>[],
          'rules_total': rules.length,
          'rules_passed': 0,
          'rules_failed': definitelyNoChildren ? rules.length : 0,
          'rules_unknown': definitelyNoChildren ? 0 : rules.length,
          'reason_text': definitelyNoChildren
              ? 'Not eligible because no children are recorded for this beneficiary.'
              : 'Child eligibility could not be verified because child records are not yet complete.',
        }
      ];
    }

    final List<Map<String, dynamic>> allOutcomes = [];
    final List<Map<String, dynamic>> qualifying = [];

    for (final child in children) {
      final childProfile = Map<String, dynamic>.from(profile);
      final int childId = (child['id'] as num?)?.toInt() ?? 0;
      final String childName = child['name']?.toString() ?? 'Child';

      // Resolve age from DOB or explicit age
      int? calcAge;
      final dobStr = child['dob']?.toString();
      if (dobStr != null && dobStr.isNotEmpty) {
        try {
          final parsed = DateTime.parse(dobStr);
          final now = DateTime.now();
          calcAge = now.year - parsed.year;
          if (now.month < parsed.month ||
              (now.month == parsed.month && now.day < parsed.day)) {
            calcAge--;
          }
        } catch (_) {}
      }
      calcAge ??= (child['age'] is num)
          ? (child['age'] as num).toInt()
          : int.tryParse(child['age']?.toString() ?? '');

      childProfile['child_id'] = childId;
      childProfile['child_name'] = childName;
      childProfile['child_gender'] = child['gender'];
      childProfile['child_age'] = calcAge;
      childProfile['child_is_student'] =
          (child['is_student'] == 1 || child['is_student'] == true) ? 1 : 0;
      childProfile['child_education_level'] = child['education_level'];
      childProfile['child_is_disabled'] =
          (child['is_disabled'] == 1 || child['is_disabled'] == true) ? 1 : 0;

      // In child context, general gender and age also map to child
      childProfile['gender'] = child['gender'];
      childProfile['age'] = calcAge;

      final outcome = evaluateSchemeSingle(childProfile, schemeId, rules);
      outcome['member_id'] = childId;
      outcome['member_name'] = childName;
      outcome['is_child_specific'] = true;

      if (outcome['reason_text'] != null && outcome['reason_text'].toString().isNotEmpty) {
        outcome['reason_text'] = '[Child: $childName] ${outcome['reason_text']}';
      }

      allOutcomes.add(outcome);
      if (outcome['eligibility_status'] == eligible ||
          outcome['eligibility_status'] == potential) {
        qualifying.add(outcome);
      }
    }

    if (qualifying.isNotEmpty) {
      return qualifying;
    }

    // If none qualified, return best outcome among all children
    Map<String, dynamic>? best;
    for (final cand in allOutcomes) {
      if (best == null || _isBetter(cand, best)) {
        best = cand;
      }
    }
    return [best ?? allOutcomes.first];
  }

  /// Reconciles scheme-level `scheme_documents` (available & missing) with rule-level
  /// document requirements using canonical document identities, matching PHP
  /// `EligibleSchemesService::fetchSchemeDocumentsMap` + `reconcileTopMissingDocuments`.
  ///
  /// Preserves exact `eligibility_status` determined by `EligibilityEngine` rules.
  Map<String, dynamic> enrichWithSchemeDocuments(
    Map<String, dynamic> scheme,
    Map<String, dynamic> outcome, {
    Map<String, dynamic> profile = const {},
  }) {
    final uploadedDocs = (profile['_uploaded_documents'] as List? ?? [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();

    final ruleMissingNames = (outcome['missing_documents'] as List? ?? [])
        .map((e) => e.toString())
        .toList();
    final ruleAvailableNames = (outcome['available_documents'] as List? ?? [])
        .map((e) => e.toString())
        .toList();

    final docsResult = DocumentMatcher.buildSchemeDocuments(
      scheme: scheme,
      profile: profile,
      uploadedDocs: uploadedDocs,
    );

    final reconciledTopMissing = (scheme['documents'] is List && (scheme['documents'] as List).isNotEmpty)
        ? DocumentMatcher.reconcileTopMissingDocuments(
            ruleMissingNames: ruleMissingNames,
            availableDocuments: docsResult.availableDocuments,
            missingDocumentItems: docsResult.missingDocuments,
            ruleAvailableNames: ruleAvailableNames,
          )
        : DocumentMatcher.reconcileTopMissingDocuments(
            ruleMissingNames: ruleMissingNames,
            availableDocuments: const [],
            missingDocumentItems: const [],
            ruleAvailableNames: ruleAvailableNames,
          );

    outcome['scheme_documents'] = {
      'available_documents': docsResult.availableDocuments,
      'missing_documents': docsResult.missingDocuments,
    };
    outcome['rule_missing_doc_count'] = ruleMissingNames.length;
    outcome['missing_documents'] = reconciledTopMissing;
    outcome['missing_doc_count'] = reconciledTopMissing.length;

    return outcome;
  }

  EligibleSchemesResponse evaluateBeneficiary(
    Map<String, dynamic> beneficiaryRaw, {
    List<Map<String, dynamic>>? availableSchemes,
  }) {
    final profile = buildProfile(beneficiaryRaw);

    final int? stateId = profile['state_id'] != null
        ? ((profile['state_id'] as num?)?.toInt() ??
            int.tryParse(profile['state_id'].toString()))
        : null;
    final int? currentStateId = profile['current_state_id'] != null
        ? ((profile['current_state_id'] as num?)?.toInt() ??
            int.tryParse(profile['current_state_id'].toString()))
        : null;

    final catalog = availableSchemes ?? _schemesCatalog;
    final applicable = _filterApplicableSchemes(catalog, stateId, currentStateId);

    final allModels = evaluateAllOutcomes(
      beneficiaryRaw,
      availableSchemes: applicable,
      prebuiltProfile: profile,
    );

    final List<EligibleSchemeModel> eligibleList = [];
    final List<EligibleSchemeModel> potentialList = [];
    int verifyCount = 0;
    int notEligibleCount = 0;

    for (final model in allModels) {
      if (model.eligibilityStatus == eligible) {
        eligibleList.add(model);
      } else if (model.eligibilityStatus == potential) {
        potentialList.add(model);
      } else if (model.eligibilityStatus == verify) {
        verifyCount++;
      } else {
        notEligibleCount++;
      }
    }

    final int eligibleCount = eligibleList.length;
    final int potentialCount = potentialList.length;
    final int totalEvaluated =
        eligibleCount + potentialCount + verifyCount + notEligibleCount;

    final beneficiarySummary = {
      'id': beneficiaryRaw['id'] ?? beneficiaryRaw['server_id'] ?? 0,
      'name': beneficiaryRaw['name'] ?? beneficiaryRaw['full_name'] ?? 'Beneficiary',
      'gender': profile['gender']?.toString() ?? '',
      'dob': profile['dob']?.toString() ?? '',
      'age': profile['age'],
      'mobile': beneficiaryRaw['mobile']?.toString() ?? '',
      'state_id': stateId,
      'current_state_id': currentStateId,
      'state_name': beneficiaryRaw['state_name'] ??
          (beneficiaryRaw['state'] is Map
              ? beneficiaryRaw['state']['name']
              : null),
    };

    final summary = {
      'total_evaluated': totalEvaluated,
      'eligible_count': eligibleCount,
      'potential_count': potentialCount,
      'verify_count': verifyCount,
      'not_eligible_count': notEligibleCount,
    };

    return EligibleSchemesResponse(
      success: true,
      message: 'Eligibility evaluated successfully from beneficiary profile and scheme rules.',
      beneficiary: beneficiarySummary,
      summary: summary,
      eligibleSchemes: eligibleList,
      potentiallyEligibleSchemes: potentialList,
    );
  }

  /// Evaluates and returns ALL applicable scheme outcomes sorted deterministically
  /// across all four statuses (Eligible, Potentially Eligible, Needs Verification, Not Eligible).
  List<EligibleSchemeModel> evaluateAllOutcomes(
    Map<String, dynamic> beneficiaryRaw, {
    List<Map<String, dynamic>>? availableSchemes,
    Map<String, dynamic>? prebuiltProfile,
  }) {
    final profile = prebuiltProfile ?? buildProfile(beneficiaryRaw);

    final int? stateId = profile['state_id'] != null
        ? ((profile['state_id'] as num?)?.toInt() ??
            int.tryParse(profile['state_id'].toString()))
        : null;
    final int? currentStateId = profile['current_state_id'] != null
        ? ((profile['current_state_id'] as num?)?.toInt() ??
            int.tryParse(profile['current_state_id'].toString()))
        : null;

    final catalog = availableSchemes ?? _schemesCatalog;
    final applicable = _filterApplicableSchemes(catalog, stateId, currentStateId);

    final List<EligibleSchemeModel> allModels = [];
    for (final scheme in applicable) {
      final schemeId = (scheme['id'] as num?)?.toInt() ?? 0;
      final rules = _getRulesForScheme(scheme, schemeId);

      if (isChildScopedScheme(rules, scheme)) {
        final childOutcomes = evaluateSchemeForChildren(profile, schemeId, rules);
        for (var outcome in childOutcomes) {
          outcome = enrichWithSchemeDocuments(scheme, outcome, profile: profile);
          allModels.add(_formatSchemeMatch(scheme, outcome));
        }
      } else {
        var outcome = evaluateScheme(profile, schemeId, rules);
        outcome = enrichWithSchemeDocuments(scheme, outcome, profile: profile);
        allModels.add(_formatSchemeMatch(scheme, outcome));
      }
    }

    int statusRank(String s) {
      final lower = s.trim().toLowerCase();
      if (lower == 'eligible') return 0;
      if (lower.contains('potential')) return 1;
      if (lower.contains('verify') || lower.contains('needs')) return 2;
      return 3;
    }

    allModels.sort((a, b) {
      final cmp = statusRank(a.eligibilityStatus)
          .compareTo(statusRank(b.eligibilityStatus));
      if (cmp != 0) return cmp;

      if (a.isPotentiallyEligible && b.isPotentiallyEligible) {
        final docCmp = a.missingDocCount.compareTo(b.missingDocCount);
        if (docCmp != 0) return docCmp;
      }

      final aPriority =
          (a.priority['id'] as num?)?.toInt() ?? (a.priority['rank'] as num?)?.toInt();
      final bPriority =
          (b.priority['id'] as num?)?.toInt() ?? (b.priority['rank'] as num?)?.toInt();

      if (aPriority == null && bPriority != null) return 1;
      if (aPriority != null && bPriority == null) return -1;
      if (aPriority != null && bPriority != null && aPriority != bPriority) {
        return aPriority.compareTo(bPriority);
      }

      final schemeCmp = (a.schemeId ?? 0).compareTo(b.schemeId ?? 0);
      if (schemeCmp != 0) return schemeCmp;

      return a.memberId.compareTo(b.memberId);
    });

    return allModels;
  }

  /// Extracts rule list from a scheme object or from bundled rules
  List<SchemeRuleData> _getRulesForScheme(Map<String, dynamic> scheme, int schemeId) {
    if (scheme.containsKey('rules') && scheme['rules'] is List) {
      final rawRules = scheme['rules'] as List;
      final List<SchemeRuleData> list = [];
      for (final r in rawRules) {
        if (r is SchemeRuleData) {
          list.add(r);
        } else if (r is Map) {
          list.add(SchemeRuleData(
            schemeId: schemeId,
            ruleGroup: (r['rule_group'] as num?)?.toInt() ?? 1,
            attributeKey: r['attribute_key']?.toString() ?? '',
            operator: r['operator']?.toString() ?? 'eq',
            value1: r['value1']?.toString(),
            value2: r['value2']?.toString(),
            valueList: r['value_list']?.toString(),
            weight: (r['weight'] as num?)?.toInt() ?? 1,
            isMandatory: r['is_mandatory'] == true || r['is_mandatory'] == 1,
            description: r['description']?.toString(),
            isActive: true,
            ruleScope: r['rule_scope']?.toString() ?? 'household',
          ));
        }
      }
      return list;
    }
    return _rulesByScheme[schemeId] ?? [];
  }

  /// Filters active schemes applicable nationally or in the beneficiary's State(s).
  List<Map<String, dynamic>> _filterApplicableSchemes(
    List<Map<String, dynamic>> catalog,
    int? stateId, [
    int? currentStateId,
  ]) {
    final candidateStates = <int>[];
    if (stateId != null) candidateStates.add(stateId);
    if (currentStateId != null && !candidateStates.contains(currentStateId)) {
      candidateStates.add(currentStateId);
    }

    return catalog.where((s) {
      final status = (s['scheme_status'] ?? s['status'] ?? '').toString();
      if (status.toLowerCase() == 'discontinued') return false;

      final isActive = s['is_active'];
      if (isActive == false || isActive == 0 || isActive == '0') return false;

      final level = (s['scheme_level'] ?? s['level'] ?? 'National')
          .toString()
          .toLowerCase();

      if (level == 'national') return true;

      // If state data is completely unrecorded, keep state schemes so they evaluate to Needs Verification
      if (candidateStates.isEmpty) return true;

      final schemeStateId = (s['state_id'] as num?)?.toInt() ??
          (s['state'] is Map ? (s['state']['id'] as num?)?.toInt() : null);
      if (schemeStateId != null && candidateStates.contains(schemeStateId)) return true;

      if (s['applicable_states'] is List) {
        final states = s['applicable_states'] as List;
        for (final st in states) {
          final stId = st is Map ? (st['id'] as num?)?.toInt() : (st as num?)?.toInt();
          if (stId != null && candidateStates.contains(stId)) return true;
        }
      }

      return false;
    }).toList();
  }

  /// Evaluates one scheme against a beneficiary profile.
  Map<String, dynamic> evaluateScheme(
    Map<String, dynamic> profile,
    int schemeId,
    List<SchemeRuleData> rules,
  ) {
    if (rules.isEmpty) {
      return {
        'scheme_id': schemeId,
        'match_percent': 0.0,
        'eligibility_status': verify,
        'member_id': 0,
        'member_name': null,
        'is_child_specific': false,
        'rules_total': 0,
        'rules_passed': 0,
        'rules_failed': 0,
        'rules_unknown': 0,
        'passed_reasons': <Map<String, dynamic>>[],
        'failed_reasons': <Map<String, dynamic>>[],
        'unknown_reasons': <Map<String, dynamic>>[],
        'missing_documents': <String>[],
        'available_documents': <String>[],
        'missing_doc_count': 0,
        'reason_text':
            'No eligibility rules have been configured for this scheme yet, so eligibility must be confirmed manually.',
      };
    }

    if (isChildScopedScheme(rules)) {
      final childOutcomes = evaluateSchemeForChildren(profile, schemeId, rules);
      return childOutcomes.first;
    }

    final outcome = evaluateSchemeSingle(profile, schemeId, rules);
    outcome['member_id'] = 0;
    outcome['member_name'] = null;
    outcome['is_child_specific'] = false;
    return outcome;
  }

  /// Evaluates a scheme against a single profile (household or individual child).
  Map<String, dynamic> evaluateSchemeSingle(
    Map<String, dynamic> profile,
    int schemeId,
    List<SchemeRuleData> rules,
  ) {
    // Group rules by rule_group (ANDed within group; separate groups are ORed)
    final Map<int, List<SchemeRuleData>> groups = {};
    for (final r in rules) {
      groups.putIfAbsent(r.ruleGroup, () => []).add(r);
    }

    Map<String, dynamic>? best;
    for (final entry in groups.entries) {
      final outcome = evaluateGroup(profile, entry.value);
      outcome['rule_group'] = entry.key;

      if (best == null || _isBetter(outcome, best)) {
        best = outcome;
      }
    }

    final status = grade(best!);
    final percent = double.parse((best['percent'] as double).toStringAsFixed(2));
    final missingDocs = (best['missing_documents'] as List? ?? []).cast<String>();

    return {
      'scheme_id': schemeId,
      'match_percent': percent,
      'eligibility_status': status,
      'rules_total': (best['passed'] as List).length +
          (best['failed'] as List).length +
          (best['unknown'] as List).length,
      'rules_passed': (best['passed'] as List).length,
      'rules_failed': (best['failed'] as List).length,
      'rules_unknown': (best['unknown'] as List).length,
      'passed_reasons': best['passed'],
      'failed_reasons': best['failed'],
      'unknown_reasons': best['unknown'],
      'missing_documents': missingDocs,
      'available_documents': best['available_documents'] ?? <String>[],
      'missing_doc_count': missingDocs.length,
      'reason_text': explain(status, best),
    };
  }

  /// Determines whether an attribute is an actionable document/certificate requirement
  /// rather than a core intrinsic qualification criterion (like age, gender, caste, income).
  bool isDocumentAttribute(String key) {
    final lower = key.trim().toLowerCase();
    final attr = _attributes[key];
    if (attr != null && attr.groupLabel?.trim().toLowerCase() == 'documents') {
      return true;
    }
    return lower.startsWith('doc_') ||
        lower.startsWith('has_doc_') ||
        lower.contains('certificate') ||
        lower.contains('_cert') ||
        lower == 'has_aadhaar' ||
        lower == 'has_bank_account' ||
        lower == 'bank_aadhaar_linked' ||
        lower == 'phone_aadhaar_linked' ||
        lower == 'has_ration_card' ||
        lower == 'address_verification_status' ||
        lower == 'aadhaar_address_verification_status' ||
        lower == 'address_proof' ||
        lower == 'doc_domicile_certificate' ||
        lower == 'has_domicile_certificate';
  }

  /// Returns user-friendly name for a required document matching PHP `EligibilityEngine::cleanDocumentLabel`.
  String documentLabel(String key) {
    final lower = key.trim().toLowerCase();
    final known = DocumentMatcher.knownAttributeLabels[lower];
    if (known != null) return known;

    var label = attributeLabel(key).trim();
    if (label.startsWith('Holds ')) {
      label = label.substring(6);
    }
    if (label.endsWith(' Available')) {
      label = label.substring(0, label.length - 10);
    }
    return label.trim();
  }

  /// Evaluates the AND-ed rules of one group using Deterministic Two-Tier Matching
  /// and canonical document deduplication (Missing = Required - Available).
  Map<String, dynamic> evaluateGroup(
    Map<String, dynamic> profile,
    List<SchemeRuleData> rules,
  ) {
    final List<Map<String, dynamic>> passed = [];
    final List<Map<String, dynamic>> failed = [];
    final List<Map<String, dynamic>> unknown = [];
    final Map<String, String> missingByCanon = {};
    final Map<String, String> availableByCanon = {};

    bool qualificationFailed = false;
    bool qualificationUnknown = false;
    int qualificationCount = 0;
    int passedQualificationCount = 0;

    for (final rule in rules) {
      final key = rule.attributeKey;
      final value = profile[key];
      final label = attributeLabel(key);
      final expected = describeExpectation(rule);
      final isDoc = isDocumentAttribute(key);

      final isUnrecorded = (value == null || value.toString().trim().isEmpty);

      if (isDoc) {
        final docName = documentLabel(key);
        final canonKey = DocumentMatcher.canonicalAttributeKey(key);
        if (rule.operator != 'is_set' && rule.operator != 'not_set' && isUnrecorded) {
          if (docName.isNotEmpty) {
            missingByCanon.putIfAbsent(canonKey, () => docName);
          }
          unknown.add({
            'attribute': key,
            'label': label,
            'expected': expected,
            'message': '$label has not been recorded for this beneficiary',
            'rule': rule.description,
            'mandatory': rule.isMandatory,
            'is_document': true,
          });
        } else if (testRule(value, rule)) {
          if (docName.isNotEmpty) {
            availableByCanon.putIfAbsent(canonKey, () => docName);
          }
          passed.add({
            'attribute': key,
            'label': label,
            'actual': displayValue(key, value),
            'expected': expected,
            'message': '$label is ${displayValue(key, value)}',
            'rule': rule.description,
            'is_document': true,
          });
        } else {
          if (docName.isNotEmpty) {
            missingByCanon.putIfAbsent(canonKey, () => docName);
          }
          failed.add({
            'attribute': key,
            'label': label,
            'actual': displayValue(key, value),
            'expected': expected,
            'message': '$label is ${displayValue(key, value)}, but the scheme requires $expected',
            'rule': rule.description,
            'mandatory': rule.isMandatory,
            'is_document': true,
          });
        }
      } else {
        qualificationCount++;
        if (rule.operator != 'is_set' && rule.operator != 'not_set' && isUnrecorded) {
          qualificationUnknown = true;
          unknown.add({
            'attribute': key,
            'label': label,
            'expected': expected,
            'message': '$label has not been recorded for this beneficiary',
            'rule': rule.description,
            'is_document': false,
            'mandatory': rule.isMandatory,
          });
          continue;
        }

        if (testRule(value, rule)) {
          passedQualificationCount++;
          passed.add({
            'attribute': key,
            'label': label,
            'actual': displayValue(key, value),
            'expected': expected,
            'message': '$label is ${displayValue(key, value)}',
            'rule': rule.description,
            'is_document': false,
          });
        } else {
          qualificationFailed = true;
          failed.add({
            'attribute': key,
            'label': label,
            'actual': displayValue(key, value),
            'expected': expected,
            'message': '$label is ${displayValue(key, value)}, but the scheme requires $expected',
            'rule': rule.description,
            'is_document': false,
            'mandatory': rule.isMandatory,
          });
        }
      }
    }

    // Canonical deduplication: Missing = Required - Available; never appear in both.
    missingByCanon.removeWhere((canonKey, _) => availableByCanon.containsKey(canonKey));
    final uniqueMissing = missingByCanon.values.where((v) => v.isNotEmpty).toSet().toList();
    final uniqueAvailable = availableByCanon.values.where((v) => v.isNotEmpty).toSet().toList();

    // Deterministic Two-Tier Grading: Canonical Model 1
    String status;
    double percent;

    if (qualificationFailed) {
      status = notEligible;
      percent = 0.0;
    } else if (qualificationUnknown) {
      status = verify;
      percent = 0.0;
    } else if (uniqueMissing.isNotEmpty) {
      status = potential;
      percent = 100.0;
    } else {
      status = eligible;
      percent = 100.0;
    }

    return {
      'status': status,
      'eligibility_status': status,
      'percent': percent,
      'passed': passed,
      'failed': failed,
      'unknown': unknown,
      'missing_documents': uniqueMissing,
      'available_documents': uniqueAvailable,
      'qualification_failed': qualificationFailed,
      'qualification_unknown': qualificationUnknown,
      'qualification_count': qualificationCount,
      'passed_qualification_count': passedQualificationCount,
      'rule_count': rules.length,
      'missing_doc_count': uniqueMissing.length,
    };
  }

  /// Prefer a group with higher status, fewer missing docs (when Potentially Eligible),
  /// higher match percentage, or fewer unknowns (matches PHP `EligibilityEngine::isBetter`).
  bool _isBetter(Map<String, dynamic> candidate, Map<String, dynamic> current) {
    int statusRank(String s) {
      if (s == eligible) return 3;
      if (s == potential) return 2;
      if (s == verify) return 1;
      return 0;
    }

    final cRank = statusRank(candidate['eligibility_status'] ?? '');
    final currRank = statusRank(current['eligibility_status'] ?? '');

    if (cRank != currRank) {
      return cRank > currRank;
    }

    if (cRank == 2) {
      final cMissing = (candidate['missing_doc_count'] as int? ?? 0);
      final currMissing = (current['missing_doc_count'] as int? ?? 0);
      if (cMissing != currMissing) {
        return cMissing < currMissing;
      }
    }

    final cPct = (candidate['percent'] as num?)?.toDouble() ?? 0.0;
    final currPct = (current['percent'] as num?)?.toDouble() ?? 0.0;
    if ((cPct - currPct).abs() > 0.001) {
      return cPct > currPct;
    }

    final cUnknown = (candidate['unknown'] as List? ?? const []).length;
    final currUnknown = (current['unknown'] as List? ?? const []).length;
    if (cUnknown != currUnknown) {
      return cUnknown < currUnknown;
    }

    final cPassed = (candidate['passed_qualification_count'] as int? ?? 0);
    final currPassed = (current['passed_qualification_count'] as int? ?? 0);
    return cPassed > currPassed;
  }

  /// Status is directly determined by evaluateGroup in Model 1
  String grade(Map<String, dynamic> outcome) {
    return outcome['eligibility_status'] as String? ?? notEligible;
  }

  /// Evaluates an individual rule condition against a profile attribute value.
  bool testRule(dynamic value, SchemeRuleData rule) {
    final op = rule.operator;
    final attrKey = rule.attributeKey;
    final attr = _attributes[attrKey];
    final String type = attr?.dataType ??
        (attrKey == 'child_age'
            ? 'int'
            : (attrKey == 'child_is_student' || attrKey == 'child_is_disabled')
                ? 'bool'
                : 'string');

    final v1 = rule.value1;
    final v2 = rule.value2;
    final List<String> list = (rule.valueList ?? '')
        .split(',')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();

    if (op == 'is_set') return value != null && value.toString().trim().isNotEmpty;
    if (op == 'not_set') return value == null || value.toString().trim().isEmpty;

    // Special handling for residence_state_id (array of states)
    if (attrKey == 'residence_state_id' && value is List) {
      final stateList = value
          .map((x) => (x as num?)?.toInt() ?? int.tryParse(x.toString()))
          .whereType<int>()
          .toList();
      final targetInt = int.tryParse(v1 ?? '');
      final targetList = list.map((x) => int.tryParse(x)).whereType<int>().toList();

      switch (op) {
        case 'eq':
          return targetInt != null && stateList.contains(targetInt);
        case 'neq':
          return targetInt != null && !stateList.contains(targetInt);
        case 'any_of':
          return targetList.any((t) => stateList.contains(t));
        case 'not_in':
          return !targetList.any((t) => stateList.contains(t));
        default:
          return targetInt != null && stateList.contains(targetInt);
      }
    }

    // Strictly numeric comparison for integers, counts, ages, decimals.
    // Never coerce explicit bool/date/set/enum attributes (e.g. has_bank_account containing 'count').
    final bool hasKnownNonNumericType =
        (attr != null && type != 'int' && type != 'decimal') ||
            type == 'bool' ||
            type == 'date' ||
            type == 'set';
    final bool isNumeric = type == 'int' ||
        type == 'decimal' ||
        (!hasKnownNonNumericType &&
            (attrKey.endsWith('_count') ||
                attrKey == 'age' ||
                attrKey.endsWith('_age') ||
                attrKey == 'total_children' ||
                attrKey == 'annual_income' ||
                (double.tryParse(value.toString()) != null &&
                    v1 != null &&
                    double.tryParse(v1) != null)));

    if (isNumeric) {
      final double? actual = double.tryParse(value.toString());
      final double? target1 = v1 != null ? double.tryParse(v1) : null;
      final double? target2 = v2 != null ? double.tryParse(v2) : null;

      if (actual == null) return false;

      switch (op) {
        case 'eq':
          return target1 != null && (actual - target1).abs() < 0.00001;
        case 'neq':
          return target1 != null && (actual - target1).abs() >= 0.00001;
        case 'gt':
          return target1 != null && actual > target1;
        case 'gte':
          return target1 != null && actual >= target1;
        case 'lt':
          return target1 != null && actual < target1;
        case 'lte':
          return target1 != null && actual <= target1;
        case 'between':
          return target1 != null &&
              target2 != null &&
              actual >= target1 &&
              actual <= target2;
        case 'any_of':
          return list.any((item) {
            final parsed = double.tryParse(item);
            return parsed != null && (actual - parsed).abs() < 0.00001;
          });
        case 'not_in':
          return !list.any((item) {
            final parsed = double.tryParse(item);
            return parsed != null && (actual - parsed).abs() < 0.00001;
          });
        case 'contains':
          return value.toString().contains(v1 ?? '');
        default:
          return false;
      }
    }

    if (type == 'bool') {
      final bool actual = toBool(value);
      final bool want = toBool(v1);
      switch (op) {
        case 'eq':
          return actual == want;
        case 'neq':
          return actual != want;
        case 'any_of':
          return list.any((x) => toBool(x) == actual);
        case 'not_in':
          return !list.any((x) => toBool(x) == actual);
        default:
          return false;
      }
    }

    if (type == 'date') {
      final actual = DateTime.tryParse(value.toString());
      final target1 = v1 != null ? DateTime.tryParse(v1) : null;
      final target2 = v2 != null ? DateTime.tryParse(v2) : null;
      if (actual == null) return false;

      switch (op) {
        case 'eq':
          return target1 != null && actual.isAtSameMomentAs(target1);
        case 'neq':
          return target1 != null && !actual.isAtSameMomentAs(target1);
        case 'gt':
          return target1 != null && actual.isAfter(target1);
        case 'gte':
          return target1 != null &&
              (actual.isAfter(target1) || actual.isAtSameMomentAs(target1));
        case 'lt':
          return target1 != null && actual.isBefore(target1);
        case 'lte':
          return target1 != null &&
              (actual.isBefore(target1) || actual.isAtSameMomentAs(target1));
        case 'between':
          return target1 != null &&
              target2 != null &&
              (actual.isAfter(target1) || actual.isAtSameMomentAs(target1)) &&
              (actual.isBefore(target2) || actual.isAtSameMomentAs(target2));
        default:
          return false;
      }
    }

    if (type == 'set') {
      final members = value
          .toString()
          .toLowerCase()
          .split(',')
          .map((m) => m.trim())
          .where((m) => m.isNotEmpty)
          .toSet();
      final wanted = list.map((l) => l.toLowerCase()).toSet();
      final target = (v1 ?? '').toLowerCase();

      switch (op) {
        case 'eq':
        case 'contains':
          return members.contains(target);
        case 'neq':
          return !members.contains(target);
        case 'any_of':
          return members.intersection(wanted).isNotEmpty;
        case 'not_in':
          return members.intersection(wanted).isEmpty;
        default:
          return false;
      }
    }

    // String / Enum case-insensitive
    final actual = value.toString().trim().toLowerCase();
    final lower1 = (v1 ?? '').trim().toLowerCase();
    final lowerList = list.map((x) => x.trim().toLowerCase()).toList();

    switch (op) {
      case 'eq':
        return actual == lower1;
      case 'neq':
        return actual != lower1;
      case 'contains':
        return actual.contains(lower1);
      case 'starts_with':
        return actual.startsWith(lower1);
      case 'ends_with':
        return actual.endsWith(lower1);
      case 'any_of':
        return lowerList.contains(actual);
      case 'not_in':
        return !lowerList.contains(actual);
      case 'gt':
      case 'gte':
      case 'lt':
      case 'lte':
      case 'between':
        return _compareOrdinal(actual, rule, op);
      default:
        return false;
    }
  }

  bool _compareOrdinal(String actual, SchemeRuleData rule, String op) {
    final lookupKey = _attributes[rule.attributeKey]?.lookupKey;
    if (lookupKey == null || lookupKey.isEmpty) return false;
    final ordinals = _lookupOrdinals[lookupKey];
    if (ordinals == null) return false;
    final a = ordinals[actual];
    final b = ordinals[(rule.value1 ?? '').trim().toLowerCase()];
    if (a == null || b == null) return false;
    switch (op) {
      case 'gt': return a > b;
      case 'gte': return a >= b;
      case 'lt': return a < b;
      case 'lte': return a <= b;
      case 'between':
        final c = ordinals[(rule.value2 ?? '').trim().toLowerCase()];
        return c != null && a >= b && a <= c;
      default: return false;
    }
  }

  /// Converts values into boolean
  bool toBool(dynamic val) {
    if (val == null) return false;
    if (val is bool) return val;
    final s = val.toString().trim().toLowerCase();
    return s == '1' || s == 'true' || s == 'yes' || s == 'y' || s == 'on';
  }

  String attributeLabel(String key) {
    return _attributes[key]?.label ?? key.replaceAll('_', ' ');
  }

  String displayValue(String key, dynamic value) {
    if (value == null || value.toString().trim().isEmpty) return 'Not recorded';
    final attr = _attributes[key];
    if (attr != null && attr.dataType == 'bool') {
      return toBool(value) ? 'Yes' : 'No';
    }
    if (key == 'has_aadhaar' ||
        key == 'has_bank_account' ||
        key == 'has_ration_card' ||
        key.startsWith('has_') ||
        key.startsWith('doc_')) {
      return toBool(value) ? 'Yes' : 'No';
    }
    if (attr != null && attr.lookupKey != null && attr.lookupKey!.isNotEmpty) {
      final labels = _lookupLabels[attr.lookupKey!];
      final mapped = labels?[value.toString().trim().toLowerCase()];
      if (mapped != null && mapped.isNotEmpty) return mapped;
    }
    return value.toString();
  }

  String describeExpectation(SchemeRuleData rule) {
    final op = rule.operator;
    final key = rule.attributeKey;
    final v1 = rule.value1 ?? '';
    final v2 = rule.value2 ?? '';
    final list = (rule.valueList ?? '')
        .split(',')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();

    switch (op) {
      case 'eq':
        return displayValue(key, v1);
      case 'neq':
        return 'not ${displayValue(key, v1)}';
      case 'gt':
        return 'more than ${displayValue(key, v1)}';
      case 'gte':
        return '${displayValue(key, v1)} or above';
      case 'lt':
        return 'less than ${displayValue(key, v1)}';
      case 'lte':
        return '${displayValue(key, v1)} or below';
      case 'between':
        return '${displayValue(key, v1)} to ${displayValue(key, v2)}';
      case 'contains':
        return 'text containing "$v1"';
      case 'any_of':
        return 'one of ${list.map((x) => displayValue(key, x)).join(', ')}';
      case 'not_in':
        return 'none of ${list.map((x) => displayValue(key, x)).join(', ')}';
      case 'is_set':
        return 'to be recorded';
      case 'not_set':
        return 'to be blank';
      default:
        return v1;
    }
  }

  String explain(String status, Map<String, dynamic> outcome) {
    final passed = (outcome['passed'] as List? ?? [])
        .map((r) => '${r['label']} is ${r['actual']}')
        .toList();
    final failed = (outcome['failed'] as List? ?? [])
        .map((r) => '${r['label']} is ${r['actual']} (needs ${r['expected']})')
        .toList();
    final unknown = (outcome['unknown'] as List? ?? [])
        .map((r) => r['label'].toString())
        .toList();
    final missingDocs = (outcome['missing_documents'] as List? ?? []).cast<String>();

    final List<String> parts = [];
    if (status == notEligible) {
      final blockers = (outcome['failed'] as List? ?? [])
          .where((r) => r['is_document'] != true)
          .map((r) =>
              '${r['label']} is ${r['actual']} but the scheme requires ${r['expected']}')
          .take(3)
          .toList();
      if (blockers.isNotEmpty) {
        parts.add('Not eligible because ${blockers.join('; ')}.');
      } else if (failed.isNotEmpty) {
        parts.add('Not eligible because ${failed.take(3).join('; ')}.');
      } else {
        parts.add('Does not meet the qualification criteria for this scheme.');
      }
      if (passed.isNotEmpty) {
        parts.add('Other conditions met: ${passed.take(4).join(', ')}.');
      }
      return parts.join(' ');
    }

    if (status == potential) {
      if (missingDocs.isNotEmpty) {
        parts.add('Eligible by qualification criteria, but pending required document(s): ${missingDocs.join(', ')}.');
      } else {
        parts.add('Qualified on eligibility criteria, pending document verification.');
      }
      if (passed.isNotEmpty) {
        parts.add('Matched criteria: ${passed.take(5).join(', ')}.');
      }
      return parts.join(' ');
    }

    if (status == eligible) {
      if (passed.isNotEmpty) {
        parts.add('Matched because ${passed.take(5).join(', ')}.');
      } else {
        parts.add('100% Eligible: Meets all criteria for this scheme.');
      }
      return parts.join(' ');
    }

    if (unknown.isNotEmpty) {
      parts.add('Still to confirm: ${unknown.take(5).join(', ')}.');
    }
    if (parts.isEmpty) {
      parts.add(
          'Eligibility could not be determined from the information recorded so far.');
    }
    return parts.join(' ');
  }

  /// Formats evaluation result into standard EligibleSchemeModel
  EligibleSchemeModel _formatSchemeMatch(
    Map<String, dynamic> scheme,
    Map<String, dynamic> outcome,
  ) {
    final theme = scheme['theme'] is Map
        ? Map<String, dynamic>.from(scheme['theme'])
        : {
            'name': scheme['theme_name'],
            'color': scheme['theme_color'],
            'icon': scheme['theme_icon'],
          };

    final priority = scheme['priority'] is Map
        ? Map<String, dynamic>.from(scheme['priority'])
        : {
            'id': scheme['priority_id'],
            'name': scheme['priority_name'],
            'rank': scheme['priority_rank'],
          };

    final benefit = scheme['benefit'] is Map
        ? Map<String, dynamic>.from(scheme['benefit'])
        : {
            'type': scheme['benefit_type'],
            'description': scheme['benefit_description'],
            'amount': scheme['benefit_amount'],
            'amount_text': scheme['benefit_amount_text'],
            'mode': scheme['benefit_mode'],
            'frequency': scheme['benefit_frequency'],
          };

    final appUrl = scheme['application_url'] ?? scheme['portal_url'];
    final application = scheme['application'] is Map
        ? Map<String, dynamic>.from(scheme['application'])
        : {
            'mode': scheme['application_mode'],
            'process': scheme['application_process'],
            'portal_url': appUrl,
            'application_url': appUrl,
            'source_url': scheme['source_url'],
            'source_website': scheme['source_website'],
            'helpline_number': scheme['helpline_number'],
          };
    if (appUrl != null) {
      application['application_url'] ??= appUrl;
      application['portal_url'] ??= appUrl;
    }

    final passedReasons = (outcome['passed_reasons'] as List? ?? [])
        .map((r) => r is Map ? (r['message'] ?? r.toString()) : r.toString())
        .toList();

    final failedReasons = (outcome['failed_reasons'] as List? ?? [])
        .map((r) => r is Map ? (r['message'] ?? r.toString()) : r.toString())
        .toList();

    final unknownReasons = (outcome['unknown_reasons'] as List? ?? [])
        .map((r) => r is Map ? (r['message'] ?? r.toString()) : r.toString())
        .toList();

    final List<String> missingDocs = (outcome['missing_documents'] as List? ?? [])
        .map((e) => e.toString())
        .toList();

    final schemeDocsMap = outcome['scheme_documents'] is Map
        ? outcome['scheme_documents'] as Map
        : null;

    final List<SchemeDocumentItem> rawAvailableItems =
        schemeDocsMap != null && schemeDocsMap['available_documents'] is List
            ? List<SchemeDocumentItem>.from(
                schemeDocsMap['available_documents'] as List,
              )
            : (outcome['available_documents'] as List? ?? [])
                .map((e) {
                  final name = e.toString();
                  final code = DocumentMatcher.canonicalCode('', name);
                  return SchemeDocumentItem(
                    code: code,
                    documentName: DocumentMatcher.displayNameForSchemeDoc(code, name),
                    isMandatory: true,
                    isAvailable: true,
                  );
                })
                .toList();

    final List<SchemeDocumentItem> rawMissingItems =
        schemeDocsMap != null && schemeDocsMap['missing_documents'] is List
            ? List<SchemeDocumentItem>.from(
                schemeDocsMap['missing_documents'] as List,
              )
            : missingDocs.map((docName) {
                final code = DocumentMatcher.canonicalCode('', docName);
                return SchemeDocumentItem(
                  code: code,
                  documentName: DocumentMatcher.displayNameForSchemeDoc(code, docName),
                  isMandatory: true,
                  isAvailable: false,
                );
              }).toList();

    final normDocs = DocumentMatcher.normalizeModelDocuments(
      availableDocuments: rawAvailableItems,
      missingDocumentItems: rawMissingItems,
      missingDocuments: missingDocs,
    );
    final List<SchemeDocumentItem> availableDocItems = normDocs.availableDocuments;
    final List<SchemeDocumentItem> missingDocItems = normDocs.missingDocumentItems;

    final int memberId = (outcome['member_id'] as num?)?.toInt() ?? 0;
    final String? memberName = outcome['member_name']?.toString();
    final bool isChildSpecific = outcome['is_child_specific'] == true || memberId > 0;
    final List<String> reconciledMissing = normDocs.missingDocuments;
    final int missingDocCount = reconciledMissing.length;

    return EligibleSchemeModel(
      matchId: null,
      schemeId: (scheme['id'] as num?)?.toInt() ?? 0,
      schemeCode: scheme['scheme_code']?.toString() ??
          scheme['code']?.toString() ??
          '',
      schemeName: scheme['name']?.toString() ??
          scheme['scheme_name']?.toString() ??
          'Unnamed scheme',
      shortName: scheme['short_name']?.toString(),
      description: scheme['description']?.toString() ??
          scheme['benefit_description']?.toString(),
      schemeLevel: scheme['scheme_level']?.toString() ??
          scheme['level']?.toString() ??
          'National',
      schemeStatus: scheme['scheme_status']?.toString() ??
          scheme['status']?.toString() ??
          'Active',
      eligibilityStatus: outcome['eligibility_status'] as String,
      matchPercent: outcome['match_percent'] as double,
      reasonText: outcome['reason_text'] as String?,
      theme: theme,
      priority: priority,
      rules: {
        'total': outcome['rules_total'],
        'passed': outcome['rules_passed'],
        'failed': outcome['rules_failed'],
        'unknown': outcome['rules_unknown'],
      },
      passedReasons: passedReasons,
      failedReasons: failedReasons,
      unknownReasons: unknownReasons,
      missingDocuments: reconciledMissing,
      missingDocumentItems: missingDocItems,
      availableDocuments: availableDocItems,
      benefit: benefit,
      application: application,
      sourceUrl: scheme['source_url']?.toString(),
      sourceWebsite: scheme['source_website']?.toString(),
      matchedAt: DateTime.now().toIso8601String(),
      memberId: memberId,
      memberName: memberName,
      isChildSpecific: isChildSpecific,
      missingDocCount: missingDocCount,
    );
  }
}
