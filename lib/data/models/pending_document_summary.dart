import '../engine/document_matcher.dart';
import 'eligible_scheme_model.dart';

/// Represents a single unique mandatory document pending across one or more matched schemes.
class PendingDocumentGroup {
  final String canonicalKey;
  final int? documentTypeId;
  final String code;
  final String documentName;
  final List<EligibleSchemeModel> schemes;

  const PendingDocumentGroup({
    required this.canonicalKey,
    this.documentTypeId,
    required this.code,
    required this.documentName,
    required this.schemes,
  });
}

/// Aggregates unique pending mandatory documents across matched schemes using
/// [DocumentMatcher] canonical identities.
class PendingDocumentsAggregator {
  PendingDocumentsAggregator._();

  static List<PendingDocumentGroup> aggregate({
    required List<EligibleSchemeModel> schemes,
    List<Map<String, dynamic>> uploadedDocuments = const [],
    Map<String, dynamic>? beneficiaryProfile,
  }) {
    final Set<String> availableCanonKeys = {};
    final Set<String> availableNormNames = {};

    void registerAvailable({
      int? documentTypeId,
      String code = '',
      String name = '',
    }) {
      final cleanName = DocumentMatcher.cleanWhitespace(name);
      final canonCode = DocumentMatcher.canonicalCode(code, cleanName);
      final canonKey = DocumentMatcher.canonicalDocumentKey(
        documentTypeId: documentTypeId,
        code: canonCode,
        name: cleanName,
      );
      availableCanonKeys.add(canonKey);
      if (cleanName.isNotEmpty) {
        availableNormNames.add(cleanName.toLowerCase());
      }
      if (canonCode == 'BANK_DETAILS') {
        availableCanonKeys.add('code:BANK_DETAILS');
        availableNormNames.add('bank account details');
      }
      if (canonCode == 'AADHAAR') {
        availableCanonKeys.add('code:AADHAAR');
        availableNormNames.add('aadhaar card');
      }
    }

    // 1. Collect all documents marked available in any matched scheme
    for (final scheme in schemes) {
      for (final avail in scheme.availableDocuments) {
        registerAvailable(
          documentTypeId: avail.documentTypeId,
          code: avail.code,
          name: avail.documentName,
        );
      }
    }

    // 2. Collect non-rejected uploaded physical documents (from SQLite cache / API)
    for (final doc in uploadedDocuments) {
      final status =
          (doc['verification_status'] ?? doc['status'] ?? 'Pending')
              .toString()
              .trim()
              .toLowerCase();
      if (status == 'rejected') continue;
      final docTypeId = (doc['document_type_id'] as num?)?.toInt();
      final code = (doc['document_code'] ?? doc['code'] ?? '').toString();
      final name = (doc['document_name'] ??
              doc['document_type'] ??
              doc['name'] ??
              '')
          .toString();
      if (docTypeId == null && code.trim().isEmpty && name.trim().isEmpty) {
        continue;
      }
      registerAvailable(
        documentTypeId: docTypeId,
        code: code,
        name: name,
      );
    }

    // 3. Collect profile-level verified/available flags if provided
    if (beneficiaryProfile != null && beneficiaryProfile.isNotEmpty) {
      final answers = beneficiaryProfile['answers'] is Map
          ? Map<String, dynamic>.from(beneficiaryProfile['answers'] as Map)
          : const <String, dynamic>{};

      dynamic readField(String key) =>
          beneficiaryProfile[key] ?? answers[key];

      if (DocumentMatcher.parseTriStateBool(readField('has_aadhaar')) == true ||
          DocumentMatcher.parseTriStateBool(readField('doc_aadhaar')) == true) {
        registerAvailable(code: 'AADHAAR', name: 'Aadhaar Card');
      }
      if (DocumentMatcher.parseTriStateBool(readField('has_bank_account')) ==
              true ||
          DocumentMatcher.parseTriStateBool(readField('doc_bank_passbook')) ==
              true) {
        registerAvailable(code: 'BANK_DETAILS', name: 'Bank Account Details');
      }
      if (DocumentMatcher.parseTriStateBool(
                  readField('has_income_certificate')) ==
              true ||
          DocumentMatcher.parseTriStateBool(readField('doc_income')) == true) {
        registerAvailable(code: 'INCOME_CERT', name: 'Income Certificate');
      }
      if (DocumentMatcher.parseTriStateBool(
                  readField('has_caste_certificate')) ==
              true ||
          DocumentMatcher.parseTriStateBool(readField('doc_caste')) == true) {
        registerAvailable(code: 'CASTE_CERT', name: 'Caste Certificate');
      }
      if (DocumentMatcher.parseTriStateBool(readField('has_ration_card')) ==
              true ||
          DocumentMatcher.parseTriStateBool(readField('doc_ration_aay')) ==
              true ||
          DocumentMatcher.parseTriStateBool(readField('doc_ration_phh')) ==
              true) {
        registerAvailable(code: 'RATION_CARD', name: 'Ration Card');
      }
      if (DocumentMatcher.parseTriStateBool(
                  readField('has_disability_certificate')) ==
              true ||
          DocumentMatcher.parseTriStateBool(readField('doc_disability_card')) ==
              true) {
        registerAvailable(
          code: 'DISABILITY_CERT',
          name: 'Disability Certificate / UDID',
        );
      }
      if (DocumentMatcher.parseTriStateBool(
                  readField('has_domicile_certificate')) ==
              true ||
          DocumentMatcher.parseTriStateBool(
                  readField('doc_domicile_certificate')) ==
              true) {
        registerAvailable(
          code: 'RESIDENCE',
          name: 'Domicile Certificate',
        );
      }
    }

    // 4. Aggregate unique mandatory missing documents across active schemes
    final Map<String, _PendingAccumulator> groupsByCanon = {};

    String schemeUniqueKey(EligibleSchemeModel s) {
      final sid = s.schemeId ?? 0;
      if (sid > 0) return 'id:$sid:${s.memberId}';
      return 'code:${s.schemeCode}:${s.schemeName}:${s.memberId}';
    }

    void addMissing({
      required EligibleSchemeModel scheme,
      required String canonKey,
      required int? documentTypeId,
      required String canonCode,
      required String displayName,
    }) {
      final acc = groupsByCanon.putIfAbsent(
        canonKey,
        () => _PendingAccumulator(
          canonicalKey: canonKey,
          documentTypeId: documentTypeId,
          code: canonCode,
          documentName: displayName,
        ),
      );
      if (acc.documentTypeId == null &&
          documentTypeId != null &&
          documentTypeId > 0) {
        acc.documentTypeId = documentTypeId;
      }
      if (acc.code.isEmpty && canonCode.isNotEmpty) {
        acc.code = canonCode;
      }
      final sKey = schemeUniqueKey(scheme);
      if (acc.seenSchemeKeys.add(sKey)) {
        acc.schemes.add(scheme);
      }
    }

    for (final scheme in schemes) {
      final Set<String> optionalCanonKeys = {};
      final Set<String> optionalNormNames = {};

      for (final item in scheme.missingDocumentItems) {
        final cleanName = DocumentMatcher.cleanWhitespace(item.documentName);
        if (cleanName.isEmpty) continue;
        final canonCode = DocumentMatcher.canonicalCode(item.code, cleanName);
        final canonKey = DocumentMatcher.canonicalDocumentKey(
          documentTypeId: item.documentTypeId,
          code: canonCode,
          name: cleanName,
        );
        if (!item.isMandatory) {
          optionalCanonKeys.add(canonKey);
          optionalNormNames.add(cleanName.toLowerCase());
          continue;
        }
        if (availableCanonKeys.contains(canonKey) ||
            availableNormNames.contains(cleanName.toLowerCase())) {
          continue;
        }
        final displayName =
            DocumentMatcher.displayNameForSchemeDoc(canonCode, cleanName);
        addMissing(
          scheme: scheme,
          canonKey: canonKey,
          documentTypeId: item.documentTypeId,
          canonCode: canonCode.isNotEmpty ? canonCode : item.code.trim().toUpperCase(),
          displayName: displayName,
        );
      }

      for (final rawName in scheme.missingDocuments) {
        final cleanName = DocumentMatcher.cleanWhitespace(rawName);
        if (cleanName.isEmpty) continue;
        final canonCode = DocumentMatcher.canonicalCode('', cleanName);
        final canonKey = DocumentMatcher.canonicalDocumentKey(
          code: canonCode,
          name: cleanName,
        );
        final normName = cleanName.toLowerCase();
        if (optionalCanonKeys.contains(canonKey) ||
            optionalNormNames.contains(normName)) {
          continue;
        }
        if (availableCanonKeys.contains(canonKey) ||
            availableNormNames.contains(normName)) {
          continue;
        }
        final displayName =
            DocumentMatcher.displayNameForSchemeDoc(canonCode, cleanName);
        addMissing(
          scheme: scheme,
          canonKey: canonKey,
          documentTypeId: null,
          canonCode: canonCode,
          displayName: displayName,
        );
      }
    }

    final result = groupsByCanon.values
        .map(
          (acc) => PendingDocumentGroup(
            canonicalKey: acc.canonicalKey,
            documentTypeId: acc.documentTypeId,
            code: acc.code,
            documentName: acc.documentName,
            schemes: List<EligibleSchemeModel>.unmodifiable(acc.schemes),
          ),
        )
        .toList();

    result.sort((a, b) {
      final countCmp = b.schemes.length.compareTo(a.schemes.length);
      if (countCmp != 0) return countCmp;
      return a.documentName.toLowerCase().compareTo(b.documentName.toLowerCase());
    });

    return result;
  }
}

class _PendingAccumulator {
  final String canonicalKey;
  int? documentTypeId;
  String code;
  final String documentName;
  final Set<String> seenSchemeKeys = {};
  final List<EligibleSchemeModel> schemes = [];

  _PendingAccumulator({
    required this.canonicalKey,
    this.documentTypeId,
    required this.code,
    required this.documentName,
  });
}
