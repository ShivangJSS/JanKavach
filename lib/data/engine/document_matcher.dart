import '../models/eligible_scheme_model.dart';

/// Shared, backend-aligned document canonicalization, availability resolution,
/// and deduplication helper matching JanKavach PHP `EligibleSchemesService` and
/// `EligibilityEngine`.
///
/// Used across offline eligibility evaluation, model parsing, Eligible Schemes
/// cards, and Scheme Details screen so document counts and labels stay identical
/// everywhere.
class DocumentMatcher {
  DocumentMatcher._();

  static const Set<String> unknownSentinels = {
    'UNKNOWN',
    'NA',
    'N/A',
    'NULL',
    'NOT RECORDED',
    'NOT_RECORDED',
  };

  /// Maps canonical document_types.code -> beneficiary profile/assessment keys.
  static const Map<String, List<String>> documentAttributeMap = {
    'AADHAAR': ['doc_aadhaar', 'doc_aadhaar_card', 'has_aadhaar'],
    'BIRTH_CERT': ['doc_birth_certificate', 'doc_birth'],
    'PAN': ['doc_pan'],
    'VOTER_ID': ['doc_voter_id', 'doc_voter'],
    'CASTE_CERT': [
      'has_caste_certificate',
      'doc_caste',
      'doc_caste_certificate',
    ],
    'INCOME_CERT': [
      'has_income_certificate',
      'doc_income',
      'doc_income_certificate',
    ],
    'RATION_CARD': ['doc_ration_aay', 'doc_ration_phh', 'has_ration_card'],
    'DEATH_CERT': ['doc_death_certificate'],
    'BANK_DETAILS': [
      'has_bank_account',
      'bank_account_available',
      'doc_bank_details',
      'doc_bank_account_details',
      'bank_details_available',
      'bank_account_details_available',
      'doc_bank_passbook',
      'bank_passbook_available',
      'has_bank_passbook',
    ],
    'DISABILITY_CERT': [
      'has_disability_certificate',
      'doc_disability_card',
      'doc_disability_certificate',
    ],
    'UDID': ['doc_udid', 'has_disability_certificate', 'doc_disability_card'],
    'ESHRAM': ['has_eshram', 'doc_eshram'],
    'JOB_CARD': ['has_job_card', 'doc_job_card'],
    'ABHA': ['has_abha', 'doc_abha'],
    'RESIDENCE': ['doc_domicile_certificate', 'has_domicile_certificate', 'doc_domicile'],
    'ADDRESS_PROOF': ['doc_address_proof', 'address_proof'],
  };

  static const Map<String, String> codeAliases = {
    'AADHAAR_CARD': 'AADHAAR',
    'DOC_AADHAAR': 'AADHAAR',
    'ADHAAR': 'AADHAAR',
    'ADHAAR_CARD': 'AADHAAR',
    'BANK_ACCOUNT_DETAILS': 'BANK_DETAILS',
    'BANK_ACCOUNT_DETAIL': 'BANK_DETAILS',
    'BANK_ACCOUNT': 'BANK_DETAILS',
    'BANK_PASSBOOK': 'BANK_DETAILS',
    'BANK_PASS_BOOK': 'BANK_DETAILS',
    'DOC_BANK_DETAILS': 'BANK_DETAILS',
    'DOC_BANK_ACCOUNT_DETAILS': 'BANK_DETAILS',
    'DOC_BANK_PASSBOOK': 'BANK_DETAILS',
    'DOMICILE': 'RESIDENCE',
    'DOMICILE_CERT': 'RESIDENCE',
    'DOC_DOMICILE': 'RESIDENCE',
    'DOC_VOTER_ID': 'VOTER_ID',
    'DOC_INCOME': 'INCOME_CERT',
    'DOC_CASTE': 'CASTE_CERT',
    'DOC_PAN': 'PAN',
  };

  static const Map<String, String> nameToCanonCode = {
    'aadhaar': 'AADHAAR',
    'aadhaar card': 'AADHAAR',
    'adhaar card': 'AADHAAR',
    'voter id (epic)': 'VOTER_ID',
    'voter id': 'VOTER_ID',
    'voter id card': 'VOTER_ID',
    'pan card': 'PAN',
    'pan': 'PAN',
    'passport size photograph': 'PHOTO',
    'birth certificate': 'BIRTH_CERT',
    'age proof': 'AGE_PROOF',
    'death certificate': 'DEATH_CERT',
    'residence / domicile certificate': 'RESIDENCE',
    'domicile / residence certificate': 'RESIDENCE',
    'domicile certificate': 'RESIDENCE',
    'residence certificate': 'RESIDENCE',
    'address proof': 'ADDRESS_PROOF',
    'ration card': 'RATION_CARD',
    'antyodaya anna yojana (aay) ration card': 'RATION_CARD',
    'priority household (phh) ration card': 'RATION_CARD',
    'bpl certificate': 'BPL_CERT',
    'income certificate': 'INCOME_CERT',
    'caste certificate': 'CASTE_CERT',
    'minority community certificate': 'MINORITY_CERT',
    'ews certificate': 'EWS_CERT',
    'bank passbook': 'BANK_DETAILS',
    'bank pass book': 'BANK_DETAILS',
    'bank passbook details': 'BANK_DETAILS',
    'bank account': 'BANK_DETAILS',
    'bank details': 'BANK_DETAILS',
    'bank account details': 'BANK_DETAILS',
    'bank account detail': 'BANK_DETAILS',
    'disability certificate': 'DISABILITY_CERT',
    'disability certificate / udid': 'DISABILITY_CERT',
    'disability card': 'DISABILITY_CERT',
    'udid card': 'UDID',
    'medical records': 'MEDICAL_RECORD',
    'pregnancy proof / mcp card': 'PREGNANCY_PROOF',
    'abha (health id)': 'ABHA',
    'land records': 'LAND_RECORD',
    'kisan credit card': 'KISAN_CARD',
    'soil health card': 'SOIL_CARD',
    'school / college id card': 'SCHOOL_ID',
    'previous year marksheet': 'MARKSHEET',
    'bonafide student certificate': 'BONAFIDE',
    'fee receipt': 'FEE_RECEIPT',
    'marriage certificate': 'MARRIAGE_CERT',
    'widow certificate': 'WIDOW_CERT',
    'weaver id card': 'WEAVER_ID',
    'worker id / bocw registration card': 'WORKER_ID',
    'e-shram card': 'ESHRAM',
    'mgnrega job card': 'JOB_CARD',
    'electricity bill': 'ELECTRICITY',
    'pension payment order': 'PPO',
    'self declaration': 'SELF_DECL',
    'guardian consent': 'GUARDIAN_CONSENT',
    'fir / police report copy': 'FIR_COPY',
    'enterprise / udyam registration': 'ENTERPRISE_DOC',
    'other supporting document': 'OTHER',
  };

  /// Matches `EligibilityEngine.php::canonicalDocumentKey()` for attribute-level document rules.
  static const Map<String, String> attributeToCanonKey = {
    'has_aadhaar': 'AADHAAR',
    'doc_aadhaar': 'AADHAAR',
    'doc_aadhaar_card': 'AADHAAR',
    'doc_pan': 'PAN',
    'doc_voter_id': 'VOTER_ID',
    'doc_voter': 'VOTER_ID',
    'doc_birth_certificate': 'BIRTH_CERT',
    'doc_birth': 'BIRTH_CERT',
    'doc_death_certificate': 'DEATH_CERT',
    'doc_ration_aay': 'RATION_CARD',
    'doc_ration_phh': 'RATION_CARD',
    'has_ration_card': 'RATION_CARD',
    'doc_disability_card': 'DISABILITY_CERT',
    'has_disability_certificate': 'DISABILITY_CERT',
    'has_income_certificate': 'INCOME_CERT',
    'doc_income': 'INCOME_CERT',
    'has_caste_certificate': 'CASTE_CERT',
    'doc_caste': 'CASTE_CERT',
    'doc_bank_details': 'BANK_DETAILS',
    'doc_bank_account_details': 'BANK_DETAILS',
    'bank_account_available': 'BANK_DETAILS',
    'bank_details_available': 'BANK_DETAILS',
    'bank_account_details_available': 'BANK_DETAILS',
    'has_bank_account': 'BANK_DETAILS',
    'doc_bank_passbook': 'BANK_DETAILS',
    'bank_passbook_available': 'BANK_DETAILS',
    'has_bank_passbook': 'BANK_DETAILS',
    'bank_aadhaar_linked': 'ATTR_BANK_AADHAAR_LINKED',
    'phone_aadhaar_linked': 'ATTR_PHONE_AADHAAR_LINKED',
    'has_eshram': 'ESHRAM',
    'doc_eshram': 'ESHRAM',
    'has_job_card': 'JOB_CARD',
    'doc_job_card': 'JOB_CARD',
    'has_abha': 'ABHA',
    'doc_abha': 'ABHA',
    'doc_domicile_certificate': 'RESIDENCE',
    'has_domicile_certificate': 'RESIDENCE',
    'doc_domicile': 'RESIDENCE',
    'address_proof': 'ADDRESS_PROOF',
    'doc_address_proof': 'ADDRESS_PROOF',
    'address_verification_status': 'ADDRESS_VERIFICATION',
    'aadhaar_address_verification_status': 'AADHAAR_ADDRESS_VERIFICATION',
  };

  /// Matches `EligibilityEngine.php::cleanDocumentLabel()`.
  static const Map<String, String> knownAttributeLabels = {
    'has_aadhaar': 'Aadhaar Card',
    'doc_aadhaar': 'Aadhaar Card',
    'doc_aadhaar_card': 'Aadhaar Card',
    'doc_pan': 'PAN Card',
    'doc_voter_id': 'Voter ID (EPIC)',
    'doc_birth_certificate': 'Birth Certificate',
    'doc_death_certificate': 'Death Certificate',
    'doc_ration_aay': 'Ration Card',
    'doc_ration_phh': 'Ration Card',
    'has_ration_card': 'Ration Card',
    'doc_disability_card': 'Disability Certificate / UDID',
    'has_income_certificate': 'Income Certificate',
    'doc_income': 'Income Certificate',
    'has_caste_certificate': 'Caste Certificate',
    'doc_caste': 'Caste Certificate',
    'has_disability_certificate': 'Disability Certificate / UDID',
    'has_bank_account': 'Bank Account Details',
    'bank_account_available': 'Bank Account Details',
    'doc_bank_details': 'Bank Account Details',
    'doc_bank_account_details': 'Bank Account Details',
    'bank_details_available': 'Bank Account Details',
    'bank_account_details_available': 'Bank Account Details',
    'doc_bank_passbook': 'Bank Account Details',
    'bank_passbook_available': 'Bank Account Details',
    'has_bank_passbook': 'Bank Account Details',
    'bank_aadhaar_linked': 'Aadhaar-linked Bank Account',
    'phone_aadhaar_linked': 'Phone Linked to Aadhaar',
    'has_eshram': 'e-Shram Card',
    'has_job_card': 'MGNREGA Job Card',
    'has_abha': 'ABHA (Health ID)',
    'address_verification_status': 'Address Proof / Verification',
    'aadhaar_address_verification_status': 'Aadhaar Address Verification',
    'address_proof': 'Address Proof',
    'doc_domicile_certificate': 'Domicile Certificate',
    'has_domicile_certificate': 'Domicile Certificate',
    'doc_domicile': 'Domicile Certificate',
  };

  /// Returns `true` for affirmative values, `false` for explicit negative values,
  /// and `null` for unrecorded / `NULL` / `Unknown` / `NA` / `N/A`.
  static bool? parseTriStateBool(dynamic value) {
    if (value == null) return null;
    if (value is bool) return value;
    if (value is num) return value != 0;
    final trimmed = value.toString().trim();
    if (trimmed.isEmpty) return null;
    final upper = trimmed.toUpperCase();
    if (unknownSentinels.contains(upper)) return null;
    if (upper == 'YES' || upper == '1' || upper == 'TRUE' || upper == 'Y' || upper == 'ON') {
      return true;
    }
    if (upper == 'NO' || upper == '0' || upper == 'FALSE' || upper == 'N' || upper == 'OFF') {
      return false;
    }
    return null;
  }

  /// Returns `true` when [value] represents an unknown/unrecorded sentinel token.
  static bool isUnknownSentinel(dynamic value) {
    if (value == null) return true;
    final trimmed = value.toString().trim();
    if (trimmed.isEmpty) return true;
    return unknownSentinels.contains(trimmed.toUpperCase());
  }

  static String cleanWhitespace(String input) =>
      input.replaceAll(RegExp(r'\s+'), ' ').trim();

  static String canonicalAttributeKey(String attributeKey) {
    final lower = attributeKey.trim().toLowerCase();
    return attributeToCanonKey[lower] ?? 'ATTR_${lower.toUpperCase()}';
  }

  static String canonicalCode(String rawCode, String cleanName) {
    final code = rawCode.trim().replaceAll(RegExp(r'\s+'), '_').toUpperCase();
    if (code.isNotEmpty) {
      if (codeAliases.containsKey(code)) {
        return codeAliases[code]!;
      }
      return code;
    }
    final normName = cleanWhitespace(cleanName).toLowerCase();
    return nameToCanonCode[normName] ?? '';
  }

  static String canonicalDocumentKey({
    int? documentTypeId,
    String code = '',
    String name = '',
  }) {
    final cleanName = cleanWhitespace(name);
    final canonCode = canonicalCode(code, cleanName);
    if (canonCode.isNotEmpty) {
      return 'code:$canonCode';
    }
    final normName = cleanName.toLowerCase();
    if (normName.isNotEmpty) {
      return 'name:$normName';
    }
    return 'id:${documentTypeId ?? 0}';
  }

  static String displayNameForSchemeDoc(String canonCode, String cleanName) {
    if (canonCode == 'BANK_DETAILS') {
      return 'Bank Account Details';
    }
    return cleanName;
  }

  /// Evaluates whether a scheme document is available on [profile] / [uploadedDocs],
  /// matching PHP `EligibleSchemesService::isDocumentAvailable()`.
  static bool isSchemeDocumentAvailable({
    required int? documentTypeId,
    required String canonCode,
    required String canonKey,
    required Map<String, dynamic> profile,
    List<Map<String, dynamic>> uploadedDocs = const [],
  }) {
    // 1. Uploaded non-rejected physical documents from beneficiary_documents
    for (final doc in uploadedDocs) {
      final status = (doc['verification_status'] ?? doc['status'] ?? 'Pending')
          .toString()
          .trim()
          .toLowerCase();
      if (status == 'rejected') continue;

      final upTypeId = (doc['document_type_id'] as num?)?.toInt();
      if (documentTypeId != null &&
          documentTypeId > 0 &&
          upTypeId != null &&
          upTypeId == documentTypeId) {
        return true;
      }

      final upCode = (doc['document_code'] ?? doc['code'] ?? '').toString();
      final upName =
          (doc['document_name'] ?? doc['document_type'] ?? doc['name'] ?? '')
              .toString();
      final upCanonKey = canonicalDocumentKey(
        documentTypeId: upTypeId,
        code: upCode,
        name: upName,
      );
      if (upCanonKey == canonKey) {
        return true;
      }
    }

    // 2. Core Aadhaar presence on beneficiary row
    if (canonCode == 'AADHAAR') {
      final hasAadhaar = parseTriStateBool(profile['has_aadhaar']) == true;
      final aadhaarLast4 = (profile['aadhaar_last4'] ?? '').toString().trim();
      final aadhaarHash = (profile['aadhaar_hash'] ?? '').toString().trim();
      final aadhaarNum = (profile['aadhaar_number'] ?? '')
          .toString()
          .replaceAll(RegExp(r'\D'), '');
      if (hasAadhaar ||
          aadhaarLast4.isNotEmpty ||
          aadhaarHash.isNotEmpty ||
          aadhaarNum.length == 12) {
        return true;
      }
    }

    // 3. Explicit profile/assessment attributes via DOCUMENT_ATTRIBUTE_MAP
    final List<String> mappedKeys = List<String>.from(
      documentAttributeMap[canonCode] ?? const <String>[],
    );
    if (canonCode.isNotEmpty && !documentAttributeMap.containsKey(canonCode)) {
      final slug = canonCode.toLowerCase();
      mappedKeys.add('doc_$slug');
      mappedKeys.add('${slug}_available');
    }

    for (final rawKey in mappedKeys) {
      final key = rawKey.toLowerCase().trim();
      dynamic val = profile[key];
      if (val == null) {
        for (final entry in profile.entries) {
          if (entry.key.toLowerCase().trim() == key) {
            val = entry.value;
            break;
          }
        }
      }
      if (parseTriStateBool(val) == true) {
        return true;
      }
    }

    return false;
  }

  /// Builds canonical, deduplicated, mutually exclusive Available / Missing document lists
  /// from `scheme['documents']`, matching PHP `EligibleSchemesService::fetchSchemeDocumentsMap()`.
  static ({
    List<SchemeDocumentItem> availableDocuments,
    List<SchemeDocumentItem> missingDocuments,
  }) buildSchemeDocuments({
    required Map<String, dynamic> scheme,
    required Map<String, dynamic> profile,
    List<Map<String, dynamic>> uploadedDocs = const [],
  }) {
    final rawDocs = scheme['documents'];
    if (rawDocs is! List || rawDocs.isEmpty) {
      return (
        availableDocuments: const <SchemeDocumentItem>[],
        missingDocuments: const <SchemeDocumentItem>[],
      );
    }

    final Map<String, _MergedDocEntry> requiredByCanon = {};

    for (final raw in rawDocs) {
      if (raw is! Map) continue;
      final doc = Map<String, dynamic>.from(raw);
      final int? docTypeId = (doc['document_type_id'] ?? doc['id']) is num
          ? ((doc['document_type_id'] ?? doc['id']) as num).toInt()
          : int.tryParse((doc['document_type_id'] ?? doc['id'])?.toString() ?? '');
      final String rawCode = (doc['code'] ?? '').toString();
      final String cleanName = cleanWhitespace(
        (doc['document_name'] ?? doc['name'] ?? doc['title'] ?? '').toString(),
      );
      if (cleanName.isEmpty && rawCode.trim().isEmpty) continue;

      final String canonCode = canonicalCode(rawCode, cleanName);
      final String canonKey = canonicalDocumentKey(
        documentTypeId: docTypeId,
        code: canonCode,
        name: cleanName,
      );
      final bool isMandatory =
          doc['is_mandatory'] == true || doc['is_mandatory'] == 1;
      final String displayCode = canonCode.isNotEmpty
          ? canonCode
          : rawCode.trim().toUpperCase();
      final String displayName = displayNameForSchemeDoc(canonCode, cleanName);
      final bool isPreferredBankRow =
          canonCode == 'BANK_DETAILS' && rawCode.trim().toUpperCase() == 'BANK_DETAILS';

      final bool isAvailable = isSchemeDocumentAvailable(
        documentTypeId: docTypeId,
        canonCode: canonCode,
        canonKey: canonKey,
        profile: profile,
        uploadedDocs: uploadedDocs,
      );

      final existing = requiredByCanon[canonKey];
      if (existing != null) {
        existing.isMandatory = existing.isMandatory || isMandatory;
        existing.isAvailable = existing.isAvailable || isAvailable;
        if (isPreferredBankRow) {
          existing.documentTypeId = docTypeId;
          existing.code = 'BANK_DETAILS';
          existing.documentName = 'Bank Account Details';
        }
        continue;
      }

      requiredByCanon[canonKey] = _MergedDocEntry(
        documentTypeId: docTypeId,
        code: displayCode,
        documentName: displayName,
        isMandatory: isMandatory,
        isAvailable: isAvailable,
      );
    }

    final orderedEntries = <_MergedDocEntry>[
      ...requiredByCanon.values.where((e) => e.isMandatory),
      ...requiredByCanon.values.where((e) => !e.isMandatory),
    ];

    final List<SchemeDocumentItem> availableList = [];
    final List<SchemeDocumentItem> missingList = [];

    for (final entry in orderedEntries) {
      final item = SchemeDocumentItem(
        documentTypeId: entry.documentTypeId,
        code: entry.code,
        documentName: entry.documentName,
        isMandatory: entry.isMandatory,
        isAvailable: entry.isAvailable,
      );
      if (entry.isAvailable) {
        availableList.add(item);
      } else {
        missingList.add(item);
      }
    }

    return (
      availableDocuments: availableList,
      missingDocuments: missingList,
    );
  }

  /// Keeps top-level `missing_documents` aligned with `documents`:
  /// any document present in `available_documents` never appears in `missing_documents`,
  /// and remaining missing names are deduplicated by canonical identity.
  static List<String> reconcileTopMissingDocuments({
    required List<String> ruleMissingNames,
    required List<SchemeDocumentItem> availableDocuments,
    required List<SchemeDocumentItem> missingDocumentItems,
    List<String> ruleAvailableNames = const [],
  }) {
    final Set<String> availableCanonKeys = {};
    final Set<String> availableNormNames = {};

    for (final avail in availableDocuments) {
      final availName = cleanWhitespace(avail.documentName);
      final canonKey = canonicalDocumentKey(
        documentTypeId: avail.documentTypeId,
        code: avail.code,
        name: availName,
      );
      availableCanonKeys.add(canonKey);
      if (availName.isNotEmpty) {
        availableNormNames.add(availName.toLowerCase());
      }
    }
    for (final rawAvail in ruleAvailableNames) {
      final availName = cleanWhitespace(rawAvail);
      if (availName.isEmpty) continue;
      final canonKey = canonicalDocumentKey(name: availName);
      availableCanonKeys.add(canonKey);
      availableNormNames.add(availName.toLowerCase());
    }

    final Map<String, String> resultByCanon = {};
    final Set<String> seenNormNames = {};

    for (final miss in missingDocumentItems) {
      final name = cleanWhitespace(miss.documentName);
      if (name.isEmpty) continue;
      final normName = name.toLowerCase();
      final canonKey = canonicalDocumentKey(
        documentTypeId: miss.documentTypeId,
        code: miss.code,
        name: name,
      );
      if (availableCanonKeys.contains(canonKey) ||
          availableNormNames.contains(normName)) {
        continue;
      }
      if (!resultByCanon.containsKey(canonKey) &&
          !seenNormNames.contains(normName)) {
        resultByCanon[canonKey] =
            canonKey == 'code:BANK_DETAILS' ? 'Bank Account Details' : name;
        seenNormNames.add(normName);
        if (canonKey == 'code:BANK_DETAILS') {
          seenNormNames.add('bank account details');
        }
      }
    }

    for (final rawName in ruleMissingNames) {
      final name = cleanWhitespace(rawName);
      if (name.isEmpty) continue;
      final normName = name.toLowerCase();
      final canonKey = canonicalDocumentKey(name: name);
      if (availableCanonKeys.contains(canonKey) ||
          availableNormNames.contains(normName)) {
        continue;
      }
      if (!resultByCanon.containsKey(canonKey) &&
          !seenNormNames.contains(normName)) {
        resultByCanon[canonKey] =
            canonKey == 'code:BANK_DETAILS' ? 'Bank Account Details' : name;
        seenNormNames.add(normName);
        if (canonKey == 'code:BANK_DETAILS') {
          seenNormNames.add('bank account details');
        }
      }
    }

    return resultByCanon.values.toList();
  }

  /// Normalizes model-level document lists so UI screens and parsed models never
  /// show duplicates or the same document in both Available and Missing.
  static ({
    List<SchemeDocumentItem> availableDocuments,
    List<SchemeDocumentItem> missingDocumentItems,
    List<String> missingDocuments,
  }) normalizeModelDocuments({
    required List<SchemeDocumentItem> availableDocuments,
    required List<SchemeDocumentItem> missingDocumentItems,
    required List<String> missingDocuments,
  }) {
    final Map<String, SchemeDocumentItem> availByCanon = {};
    for (final item in availableDocuments) {
      final cleanName = cleanWhitespace(item.documentName);
      if (cleanName.isEmpty) continue;
      final canonCode = canonicalCode(item.code, cleanName);
      final canonKey = canonicalDocumentKey(
        documentTypeId: item.documentTypeId,
        code: canonCode,
        name: cleanName,
      );
      final displayName = displayNameForSchemeDoc(canonCode, cleanName);
      final normalized = SchemeDocumentItem(
        documentTypeId: item.documentTypeId,
        code: canonCode.isNotEmpty ? canonCode : item.code.trim().toUpperCase(),
        documentName: displayName,
        isMandatory: (availByCanon[canonKey]?.isMandatory ?? false) || item.isMandatory,
        isAvailable: true,
      );
      final existing = availByCanon[canonKey];
      if (existing == null || canonCode == 'BANK_DETAILS') {
        availByCanon[canonKey] = normalized;
      } else {
        availByCanon[canonKey] = SchemeDocumentItem(
          documentTypeId: existing.documentTypeId,
          code: existing.code,
          documentName: existing.documentName,
          isMandatory: existing.isMandatory || normalized.isMandatory,
          isAvailable: true,
        );
      }
    }

    final Map<String, SchemeDocumentItem> missingItemByCanon = {};
    for (final item in missingDocumentItems) {
      final cleanName = cleanWhitespace(item.documentName);
      if (cleanName.isEmpty) continue;
      final canonCode = canonicalCode(item.code, cleanName);
      final canonKey = canonicalDocumentKey(
        documentTypeId: item.documentTypeId,
        code: canonCode,
        name: cleanName,
      );
      if (availByCanon.containsKey(canonKey)) continue;
      final displayName = displayNameForSchemeDoc(canonCode, cleanName);
      final existing = missingItemByCanon[canonKey];
      missingItemByCanon[canonKey] = SchemeDocumentItem(
        documentTypeId: existing?.documentTypeId ?? item.documentTypeId,
        code: existing?.code.isNotEmpty == true
            ? existing!.code
            : (canonCode.isNotEmpty ? canonCode : item.code.trim().toUpperCase()),
        documentName: existing?.documentName ?? displayName,
        isMandatory: (existing?.isMandatory ?? false) || item.isMandatory,
        isAvailable: false,
      );
    }

    final availList = availByCanon.values.toList();
    final missItemList = missingItemByCanon.values.toList();
    final reconciledTopMissing = reconcileTopMissingDocuments(
      ruleMissingNames: missingDocuments,
      availableDocuments: availList,
      missingDocumentItems: const <SchemeDocumentItem>[],
    );

    return (
      availableDocuments: availList,
      missingDocumentItems: missItemList,
      missingDocuments: reconciledTopMissing,
    );
  }
}

class _MergedDocEntry {
  int? documentTypeId;
  String code;
  String documentName;
  bool isMandatory;
  bool isAvailable;

  _MergedDocEntry({
    required this.documentTypeId,
    required this.code,
    required this.documentName,
    required this.isMandatory,
    required this.isAvailable,
  });
}
