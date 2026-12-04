import 'package:flutter/material.dart';

import '../../core/localization/app_localizations.dart';
import '../../core/localization/localized_value_helper.dart';
import '../../data/models/ beneficiary_model.dart';
import '../../data/models/beneficiary_document_model.dart';
import '../../data/repository/beneficiary_repository.dart';
import '../../data/services/eligible_schemes_repository.dart';
import '../../data/services/geography_service.dart';
import '../eligible_schemes_screen/eligible_schemes_screen.dart';
import '../followup/beneficiary_followup_screen.dart';
import '../widgets/app_bottom_navigation_bar.dart';
import 'document_preview_screen.dart';

class _BeneficiaryAvailableDoc {
  final String documentName;
  final bool isAvailable;
  final BeneficiaryDocumentModel? uploadedDoc;

  const _BeneficiaryAvailableDoc({
    required this.documentName,
    this.isAvailable = true,
    this.uploadedDoc,
  });
}

class BeneficiaryDetailScreen extends StatefulWidget {
  final BeneficiaryModel beneficiary;
  final Future<Map<String, dynamic>> Function(int id)? detailsLoader;
  final Future<List<BeneficiaryDocumentModel>> Function(int id)?
  documentsLoader;
  final Future<List<String>> Function(int id)? availableDocsLoader;
  final GeographyService? geographyService;

  const BeneficiaryDetailScreen({
    super.key,
    required this.beneficiary,
    this.detailsLoader,
    this.documentsLoader,
    this.availableDocsLoader,
    this.geographyService,
  });

  @override
  State<BeneficiaryDetailScreen> createState() =>
      _BeneficiaryDetailScreenState();
}

class _BeneficiaryDetailScreenState extends State<BeneficiaryDetailScreen> {
  final BeneficiaryRepository _repository = BeneficiaryRepository();
  late final GeographyService _geographyService;

  Map<String, dynamic>? _details;
  ResolvedAddressGeography? _permanentGeo;
  ResolvedAddressGeography? _currentGeo;
  bool _isLoading = true;
  String? _error;

  // Documents state
  List<_BeneficiaryAvailableDoc> _availableDocuments = [];
  bool _loadingDocuments = true;
  String? _documentsError;

  static const Color _green = Color(0xFF21834A);

  @override
  void initState() {
    super.initState();
    _geographyService = widget.geographyService ?? GeographyService();
    _details = widget.beneficiary.toJson();
    _isLoading = false;
    _resolveAddressGeographies(_details);
    _loadAll();
  }

  Future<void> _loadAll() async {
    await _loadDetails();
    await _loadDocuments();
  }

  int? _parseGeoId(dynamic raw) {
    if (raw == null) return null;
    if (raw is int) return raw > 0 ? raw : null;
    if (raw is num) {
      final v = raw.toInt();
      return v > 0 ? v : null;
    }
    final parsed = int.tryParse(raw.toString().trim());
    return (parsed != null && parsed > 0) ? parsed : null;
  }

  bool _isExplicitSameAsPermanent(
    Map<String, dynamic>? details,
    Map<String, dynamic>? nestedCurrent,
  ) {
    final raw = details?['same_as_permanent_address'] ??
        nestedCurrent?['same_as_permanent_address'];
    if (raw is bool) return raw;
    if (raw is num) return raw != 0;
    final lower = raw?.toString().trim().toLowerCase() ?? '';
    return lower == 'true' || lower == '1' || lower == 'yes';
  }

  Map<String, dynamic> _nestedCurrentMap(Map<String, dynamic>? details) {
    final raw = details?['current_address_details'];
    if (raw is Map) {
      return Map<String, dynamic>.from(raw);
    }
    return const <String, dynamic>{};
  }

  Map<String, dynamic> _answersMap(Map<String, dynamic>? details) {
    final raw = details?['answers'];
    if (raw is Map) {
      return Map<String, dynamic>.from(raw);
    }
    return const <String, dynamic>{};
  }

  String? _cleanTextValue(dynamic raw) {
    if (raw == null) return null;
    final s = raw.toString().trim();
    if (s.isEmpty || s.toLowerCase() == 'null') return null;
    return s;
  }

  Future<void> _resolveAddressGeographies(Map<String, dynamic>? details) async {
    if (details == null) return;
    final nested = _nestedCurrentMap(details);
    final sameAsPerm = _isExplicitSameAsPermanent(details, nested);

    final pStateId = _parseGeoId(details['state_id']);
    final pDistrictId = _parseGeoId(details['district_id']);
    final pBlockId = _parseGeoId(details['block_id']);
    final pGpId = _parseGeoId(details['gram_panchayat_id']);
    final pVillageId = _parseGeoId(details['village_id']);

    final cStateId =
        _parseGeoId(details['current_state_id'] ?? nested['state_id']) ??
            (sameAsPerm ? pStateId : null);
    final cDistrictId =
        _parseGeoId(details['current_district_id'] ?? nested['district_id']) ??
            (sameAsPerm ? pDistrictId : null);
    final cBlockId =
        _parseGeoId(details['current_block_id'] ?? nested['block_id']) ??
            (sameAsPerm ? pBlockId : null);
    final cGpId = _parseGeoId(
          details['current_gram_panchayat_id'] ?? nested['gram_panchayat_id'],
        ) ??
        (sameAsPerm ? pGpId : null);
    final cVillageId =
        _parseGeoId(details['current_village_id'] ?? nested['village_id']) ??
            (sameAsPerm ? pVillageId : null);

    try {
      final results = await Future.wait([
        _geographyService.resolveAddressGeography(
          stateId: pStateId,
          districtId: pDistrictId,
          blockId: pBlockId,
          gramPanchayatId: pGpId,
          villageId: pVillageId,
        ),
        _geographyService.resolveAddressGeography(
          stateId: cStateId,
          districtId: cDistrictId,
          blockId: cBlockId,
          gramPanchayatId: cGpId,
          villageId: cVillageId,
        ),
      ]);
      if (!mounted) return;
      setState(() {
        _permanentGeo = results[0];
        _currentGeo = results[1];
      });
    } catch (_) {}
  }

  Future<void> _loadDetails() async {
    try {
      final details =
          await (widget.detailsLoader?.call(widget.beneficiary.id) ??
              _repository.getBeneficiaryDetails(widget.beneficiary.id));

      if (!mounted) return;

      setState(() {
        _details = details;
        _isLoading = false;
        _error = null;
      });
      await _resolveAddressGeographies(details);
    } catch (e) {
      if (!mounted) return;

      setState(() {
        _isLoading = false;
        if (_details == null || _details!.isEmpty) {
          _error = e.toString();
        }
      });
      await _resolveAddressGeographies(_details);
    }
  }

  static List<String> _extractDocsFromProfile(Map<String, dynamic>? details) {
    if (details == null) return [];
    final List<String> list = [];
    final answers =
        details['answers'] is Map ? details['answers'] as Map : null;

    dynamic val(String k) => answers?[k] ?? details[k];

    // Aadhaar Card
    final hasAadhaar = val('has_aadhaar');
    final docAadhaar = val('doc_aadhaar');
    final aadhaarNo = details['aadhaar_number'] ?? details['aadhaar_last4'];
    if (hasAadhaar == 1 ||
        hasAadhaar == '1' ||
        hasAadhaar == true ||
        docAadhaar == 'Yes' ||
        (aadhaarNo != null && aadhaarNo.toString().trim().isNotEmpty)) {
      list.add('Aadhaar Card');
    }

    // Bank Account Details
    final hasBank = val('has_bank_account');
    if (hasBank == 1 || hasBank == '1' || hasBank == true) {
      list.add('Bank Account Details');
    }

    // PAN Card
    if (val('doc_pan') == 'Yes') list.add('PAN Card');

    // Voter ID Card
    if (val('doc_voter_id') == 'Yes' || val('doc_voter') == 'Yes') {
      list.add('Voter ID Card');
    }

    // Birth Certificate
    if (val('doc_birth_certificate') == 'Yes' || val('doc_birth') == 'Yes') {
      list.add('Birth Certificate');
    }

    // Income Certificate
    final hasIncome = val('has_income_certificate') ?? val('doc_income');
    if (hasIncome == 1 ||
        hasIncome == '1' ||
        hasIncome == true ||
        hasIncome == 'Yes') {
      list.add('Income Certificate');
    }

    // Caste Certificate
    final hasCaste = val('has_caste_certificate') ?? val('doc_caste');
    if (hasCaste == 1 ||
        hasCaste == '1' ||
        hasCaste == true ||
        hasCaste == 'Yes') {
      list.add('Caste Certificate');
    }

    // Ration cards
    if (val('doc_ration_aay') == 'Yes') {
      list.add('Antyodaya Anna Yojana (AAY) ration card');
    }
    if (val('doc_ration_phh') == 'Yes') {
      list.add('Priority Household (PHH) ration card');
    }

    // Disability Card
    final hasDisability = val('doc_disability_card') ?? val('has_disability');
    if (hasDisability == 'Yes' ||
        hasDisability == 1 ||
        hasDisability == '1' ||
        hasDisability == true) {
      list.add('Disability Card');
    }

    // Death Certificate
    if (val('doc_death_certificate') == 'Yes' || val('doc_death') == 'Yes') {
      list.add('Death Certificate of Husband/Father/Primary Earner of Family');
    }

    return list;
  }

  Future<void> _loadDocuments() async {
    if (!_loadingDocuments || _documentsError != null) {
      setState(() {
        _loadingDocuments = true;
        _documentsError = null;
      });
    }

    try {
      final docs =
          await (widget.documentsLoader?.call(widget.beneficiary.id) ??
              (widget.detailsLoader != null
                  ? Future<List<BeneficiaryDocumentModel>>.value(const [])
                  : _repository.getBeneficiaryDocuments(
                      widget.beneficiary.id,
                    )));

      final Set<String> availableNames = {};

      if (widget.availableDocsLoader != null) {
        final customDocs =
            await widget.availableDocsLoader!(widget.beneficiary.id);
        availableNames.addAll(customDocs);
      } else if (widget.detailsLoader == null) {
        // Fetch available documents from eligibility check / cache (same source as Scheme Details)
        try {
          final eligibility =
              await EligibleSchemesRepository().getStoredEligibility(
            beneficiaryId: widget.beneficiary.id,
            beneficiaryProfile: _details,
          );
          for (final s in [
            ...eligibility.eligibleSchemes,
            ...eligibility.potentiallyEligibleSchemes,
          ]) {
            for (final d in s.availableDocuments) {
              if (d.documentName.trim().isNotEmpty) {
                availableNames.add(d.documentName.trim());
              }
            }
          }
        } catch (e) {
          debugPrint('Beneficiary eligibility documents check note: $e');
        }
      }

      // Also supplement from beneficiary registration attributes / profile
      final profileDocs = _extractDocsFromProfile(_details);
      availableNames.addAll(profileDocs);

      // Merge into available documents representation
      final Map<String, _BeneficiaryAvailableDoc> merged = {};
      for (final name in availableNames) {
        final key = name.trim().toLowerCase();
        BeneficiaryDocumentModel? matchingUpload;
        for (final uploaded in docs) {
          if (uploaded.documentName.trim().toLowerCase() == key) {
            matchingUpload = uploaded;
            break;
          }
        }
        merged[key] = _BeneficiaryAvailableDoc(
          documentName: name.trim(),
          isAvailable: true,
          uploadedDoc: matchingUpload,
        );
      }

      // Any uploaded document record not yet in map
      for (final uploaded in docs) {
        final key = uploaded.documentName.trim().toLowerCase();
        if (!merged.containsKey(key)) {
          merged[key] = _BeneficiaryAvailableDoc(
            documentName: uploaded.documentName.trim(),
            isAvailable: true,
            uploadedDoc: uploaded,
          );
        }
      }

      if (!mounted) return;

      setState(() {
        _availableDocuments = merged.values.toList();
        _loadingDocuments = false;
        _documentsError = null;
      });
    } catch (e) {
      if (!mounted) return;

      setState(() {
        _loadingDocuments = false;
        _documentsError = e.toString().replaceAll('Exception: ', '').trim();
      });
    }
  }

  String _value(String key, {String? fallback}) {
    final value = _details?[key];

    if (value == null || value.toString().trim().isEmpty) {
      return fallback ?? context.tr('registration.not_provided');
    }

    return value.toString();
  }

  String _translatedValue(String key, {String? fallback}) {
    final value = _details?[key];

    if (value == null || value.toString().trim().isEmpty) {
      return fallback ?? context.tr('registration.not_provided');
    }

    return LocalizedValueHelper.translateOption(context, value.toString());
  }

  String _formatDate(String key) {
    return LocalizedValueHelper.formatDate(context, _details?[key]);
  }

  String _formatAge() {
    return LocalizedValueHelper.formatAge(
      context,
      _details?['age'],
      fallback: context.tr('registration.not_provided'),
    );
  }

  Widget _sectionTitle(String title, IconData icon) {
    return Padding(
      padding: const EdgeInsets.only(top: 22, bottom: 10),
      child: Row(
        children: [
          Icon(icon, color: _green, size: 21),
          const SizedBox(width: 9),
          Text(
            title,
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );
  }

  Widget _infoCard(List<MapEntry<String, String>> items) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.grey.shade200),
      ),
      child: Column(
        children: items.map((item) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 9),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  flex: 5,
                  child: Text(
                    item.key,
                    style: TextStyle(color: Colors.grey.shade600, fontSize: 13),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  flex: 6,
                  child: Text(
                    item.value,
                    textAlign: TextAlign.end,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _statusChip(String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 12,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  void _openDocumentPreview(BeneficiaryDocumentModel doc) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => DocumentPreviewScreen(
          document: doc,
          beneficiaryName: widget.beneficiary.name,
        ),
      ),
    );
  }

  Widget _buildDocumentIcon(BeneficiaryDocumentModel doc) {
    if (doc.isPdf) {
      return Container(
        width: 44,
        height: 44,
        decoration: BoxDecoration(
          color: const Color(0xFFFDE8E8),
          borderRadius: BorderRadius.circular(11),
        ),
        child: const Icon(
          Icons.picture_as_pdf_rounded,
          color: Color(0xFFD32F2F),
          size: 24,
        ),
      );
    }
    if (doc.isImage) {
      return Container(
        width: 44,
        height: 44,
        decoration: BoxDecoration(
          color: const Color(0xFFE8F1FC),
          borderRadius: BorderRadius.circular(11),
        ),
        child: const Icon(
          Icons.image_rounded,
          color: Color(0xFF1976D2),
          size: 24,
        ),
      );
    }
    return Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        color: const Color(0xFFE3F3E8),
        borderRadius: BorderRadius.circular(11),
      ),
      child: const Icon(
        Icons.insert_drive_file_rounded,
        color: _green,
        size: 24,
      ),
    );
  }

  Widget _buildDocumentsSection() {
    if (_loadingDocuments && _availableDocuments.isEmpty) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 16),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Colors.grey.shade200),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2.2, color: _green),
            ),
            const SizedBox(width: 12),
            Text(
              context.tr('beneficiary_detail.loading_documents'),
              style: const TextStyle(
                fontSize: 13,
                color: Color(0xFF556059),
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      );
    }

    if (_documentsError != null && _availableDocuments.isEmpty) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Colors.red.shade100),
        ),
        child: Column(
          children: [
            Icon(
              Icons.error_outline_rounded,
              color: Colors.red.shade400,
              size: 28,
            ),
            const SizedBox(height: 8),
            Text(
              _documentsError!,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: Colors.grey.shade700),
            ),
            const SizedBox(height: 8),
            TextButton.icon(
              onPressed: _loadDocuments,
              icon: const Icon(Icons.refresh, size: 16, color: _green),
              label: Text(
                context.tr('beneficiary_detail.try_again'),
                style: const TextStyle(
                  color: _green,
                  fontWeight: FontWeight.w700,
                  fontSize: 13,
                ),
              ),
            ),
          ],
        ),
      );
    }

    if (_availableDocuments.isEmpty) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 16),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Colors.grey.shade200),
        ),
        child: Column(
          children: [
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: const Color(0xFFE3F3E8),
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Icon(
                Icons.folder_open_outlined,
                color: _green,
                size: 26,
              ),
            ),
            const SizedBox(height: 12),
            Text(
              context.tr('beneficiary_detail.no_documents'),
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: Color(0xFF16231C),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              context.tr('beneficiary_detail.no_documents_msg'),
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12, color: Colors.grey.shade500),
            ),
          ],
        ),
      );
    }

    return Column(
      children: _availableDocuments.map((item) {
        final doc = item.uploadedDoc;
        final translatedTitle = LocalizedValueHelper.translateDocumentName(
          context,
          item.documentName,
        );

        return Container(
          margin: const EdgeInsets.only(bottom: 10),
          padding: const EdgeInsets.all(13),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: const Color(0xFFDCEAE1)),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              doc != null
                  ? _buildDocumentIcon(doc)
                  : Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: const Color(0xFFE5F5EA),
                        borderRadius: BorderRadius.circular(11),
                      ),
                      child: const Icon(
                        Icons.check_circle_outline,
                        color: _green,
                        size: 24,
                      ),
                    ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            translatedTitle,
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                              color: Color(0xFF16231C),
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 6),
                        doc != null
                            ? _statusChip(
                                LocalizedValueHelper.translateStatus(
                                  context,
                                  doc.verificationStatus,
                                ),
                                doc.statusColor,
                              )
                            : Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFE3F3E8),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  context
                                      .tr('beneficiary_detail.doc_available'),
                                  style: const TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w700,
                                    color: _green,
                                  ),
                                ),
                              ),
                      ],
                    ),
                    if (doc?.documentNumber != null &&
                        doc!.documentNumber!.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        context.tr(
                          'beneficiary_detail.doc_number',
                          args: {'number': doc.documentNumber!},
                        ),
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: Colors.grey.shade700,
                        ),
                      ),
                    ],
                    if (doc != null) ...[
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 6,
                        runSpacing: 2,
                        children: [
                          Text(
                            doc.fileFormatLabel,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: doc.isPdf
                                  ? const Color(0xFFD32F2F)
                                  : (doc.isImage
                                        ? const Color(0xFF1976D2)
                                        : _green),
                            ),
                          ),
                          if (doc.fileSize != null && doc.fileSize!.isNotEmpty)
                            Text(
                              '• ${doc.fileSize!}',
                              style: TextStyle(
                                fontSize: 11,
                                color: Colors.grey.shade500,
                              ),
                            ),
                          if (doc.formattedUploadDate != null)
                            Text(
                              '• ${doc.formattedUploadDate!}',
                              style: TextStyle(
                                fontSize: 11,
                                color: Colors.grey.shade500,
                              ),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              if (doc != null) ...[
                const SizedBox(width: 8),
                IconButton(
                  tooltip: context.tr('beneficiary_detail.view_document'),
                  icon: const Icon(
                    Icons.visibility_outlined,
                    color: _green,
                    size: 22,
                  ),
                  onPressed: () => _openDocumentPreview(doc),
                ),
              ],
            ],
          ),
        );
      }).toList(),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF5F8F5),
      appBar: AppBar(
        title: Text(context.tr('beneficiary_detail.title')),
        backgroundColor: _green,
        foregroundColor: Colors.white,
        actions: [
          IconButton(
            onPressed: (_isLoading || _loadingDocuments) ? null : _loadAll,
            icon: const Icon(Icons.refresh),
            tooltip: context.tr('beneficiary_detail.refresh'),
          ),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator(color: _green))
          : _error != null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.error_outline,
                      size: 48,
                      color: Colors.red,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      context.tr('beneficiary_detail.load_error'),
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(_error!, textAlign: TextAlign.center),
                    const SizedBox(height: 16),
                    ElevatedButton.icon(
                      onPressed: _loadAll,
                      icon: const Icon(Icons.refresh),
                      label: Text(context.tr('beneficiary_detail.try_again')),
                    ),
                  ],
                ),
              ),
            )
          : _buildDetails(),
      bottomNavigationBar: const AppBottomNavigationBar(currentIndex: 1),
    );
  }

  String _resolveGeoLabel({
    required ResolvedAddressGeography? resolved,
    required int? id,
    required String? resolvedName,
    required String? rawName,
    bool allowManualNameWhenNoId = false,
  }) {
    final notProvided = context.tr('registration.not_provided');
    if (id == null) {
      if (allowManualNameWhenNoId && GeographyService.isValidDisplayName(rawName)) {
        return rawName!.trim();
      }
      return notProvided;
    }

    if (resolvedName != null && GeographyService.isValidDisplayName(resolvedName)) {
      return resolvedName.trim();
    }

    // When local master data is synced and ID / FK did not match, never guess or fall back to raw IDs.
    if (resolved?.hasLocalMasterData == true) {
      return notProvided;
    }

    if (GeographyService.isValidDisplayName(rawName)) {
      return rawName!.trim();
    }
    return notProvided;
  }

  List<MapEntry<String, String>> _buildPermanentAddressItems() {
    final details = _details;
    final notProvided = context.tr('registration.not_provided');
    final areaRaw = _cleanTextValue(details?['area_type']);

    return [
      MapEntry(
        context.tr('registration.state'),
        _resolveGeoLabel(
          resolved: _permanentGeo,
          id: _parseGeoId(details?['state_id']),
          resolvedName: _permanentGeo?.stateName,
          rawName: _cleanTextValue(details?['state_name']),
        ),
      ),
      MapEntry(
        context.tr('registration.district'),
        _resolveGeoLabel(
          resolved: _permanentGeo,
          id: _parseGeoId(details?['district_id']),
          resolvedName: _permanentGeo?.districtName,
          rawName: _cleanTextValue(details?['district_name']),
        ),
      ),
      MapEntry(
        context.tr('registration.block'),
        _resolveGeoLabel(
          resolved: _permanentGeo,
          id: _parseGeoId(details?['block_id']),
          resolvedName: _permanentGeo?.blockName,
          rawName: _cleanTextValue(details?['block_name']),
        ),
      ),
      MapEntry(
        context.tr('registration.gram_panchayat'),
        _resolveGeoLabel(
          resolved: _permanentGeo,
          id: _parseGeoId(details?['gram_panchayat_id']),
          resolvedName: _permanentGeo?.gramPanchayatName,
          rawName: _cleanTextValue(details?['gram_panchayat_name']),
        ),
      ),
      MapEntry(
        context.tr('registration.village'),
        _resolveGeoLabel(
          resolved: _permanentGeo,
          id: _parseGeoId(details?['village_id']),
          resolvedName: _permanentGeo?.villageName,
          rawName: _cleanTextValue(details?['village_name']),
          allowManualNameWhenNoId: true,
        ),
      ),
      MapEntry(
        context.tr('registration.post_office'),
        _cleanTextValue(details?['post_office']) ?? notProvided,
      ),
      MapEntry(
        context.tr('registration.address_line'),
        _cleanTextValue(details?['address_line']) ?? notProvided,
      ),
      MapEntry(
        context.tr('registration.pincode'),
        _cleanTextValue(details?['pincode']) ?? notProvided,
      ),
      MapEntry(
        context.tr('registration.area_type'),
        areaRaw != null
            ? LocalizedValueHelper.translateOption(context, areaRaw)
            : notProvided,
      ),
    ];
  }

  List<MapEntry<String, String>> _buildCurrentAddressItems() {
    final details = _details;
    final nested = _nestedCurrentMap(details);
    final answers = _answersMap(details);
    final sameAsPerm = _isExplicitSameAsPermanent(details, nested);
    final notProvided = context.tr('registration.not_provided');

    final cStateId =
        _parseGeoId(details?['current_state_id'] ?? nested['state_id']) ??
            (sameAsPerm ? _parseGeoId(details?['state_id']) : null);
    final cDistrictId =
        _parseGeoId(details?['current_district_id'] ?? nested['district_id']) ??
            (sameAsPerm ? _parseGeoId(details?['district_id']) : null);
    final cBlockId =
        _parseGeoId(details?['current_block_id'] ?? nested['block_id']) ??
            (sameAsPerm ? _parseGeoId(details?['block_id']) : null);
    final cGpId = _parseGeoId(
          details?['current_gram_panchayat_id'] ?? nested['gram_panchayat_id'],
        ) ??
        (sameAsPerm ? _parseGeoId(details?['gram_panchayat_id']) : null);
    final cVillageId =
        _parseGeoId(details?['current_village_id'] ?? nested['village_id']) ??
            (sameAsPerm ? _parseGeoId(details?['village_id']) : null);

    final cStateName =
        _cleanTextValue(details?['current_state_name'] ?? nested['state_name']) ??
            (sameAsPerm ? _cleanTextValue(details?['state_name']) : null);
    final cDistrictName = _cleanTextValue(
          details?['current_district_name'] ?? nested['district_name'],
        ) ??
        (sameAsPerm ? _cleanTextValue(details?['district_name']) : null);
    final cBlockName =
        _cleanTextValue(details?['current_block_name'] ?? nested['block_name']) ??
            (sameAsPerm ? _cleanTextValue(details?['block_name']) : null);
    final cGpName = _cleanTextValue(
          details?['current_gram_panchayat_name'] ?? nested['gram_panchayat_name'],
        ) ??
        (sameAsPerm ? _cleanTextValue(details?['gram_panchayat_name']) : null);
    final cVillageName = _cleanTextValue(
          details?['current_village_name'] ??
              nested['village_name'] ??
              answers['current_village'],
        ) ??
        (sameAsPerm ? _cleanTextValue(details?['village_name']) : null);

    final cPostOffice = _cleanTextValue(
          details?['current_post_office'] ?? nested['post_office'],
        ) ??
        (sameAsPerm ? _cleanTextValue(details?['post_office']) : null);
    final cAddressLine = _cleanTextValue(
          details?['current_address_line'] ??
              nested['address_line'] ??
              answers['current_address_line'],
        ) ??
        (sameAsPerm ? _cleanTextValue(details?['address_line']) : null);
    final cPincode = _cleanTextValue(
          details?['current_pincode'] ??
              nested['pincode'] ??
              answers['current_pincode'],
        ) ??
        (sameAsPerm ? _cleanTextValue(details?['pincode']) : null);
    final cAreaRaw = _cleanTextValue(
          details?['current_area_type'] ??
              nested['area_type'] ??
              answers['current_area_type'],
        ) ??
        (sameAsPerm ? _cleanTextValue(details?['area_type']) : null);

    return [
      MapEntry(
        context.tr('registration.state'),
        _resolveGeoLabel(
          resolved: _currentGeo,
          id: cStateId,
          resolvedName: _currentGeo?.stateName,
          rawName: cStateName,
        ),
      ),
      MapEntry(
        context.tr('registration.district'),
        _resolveGeoLabel(
          resolved: _currentGeo,
          id: cDistrictId,
          resolvedName: _currentGeo?.districtName,
          rawName: cDistrictName,
        ),
      ),
      MapEntry(
        context.tr('registration.block'),
        _resolveGeoLabel(
          resolved: _currentGeo,
          id: cBlockId,
          resolvedName: _currentGeo?.blockName,
          rawName: cBlockName,
        ),
      ),
      MapEntry(
        context.tr('registration.gram_panchayat'),
        _resolveGeoLabel(
          resolved: _currentGeo,
          id: cGpId,
          resolvedName: _currentGeo?.gramPanchayatName,
          rawName: cGpName,
        ),
      ),
      MapEntry(
        context.tr('registration.village'),
        _resolveGeoLabel(
          resolved: _currentGeo,
          id: cVillageId,
          resolvedName: _currentGeo?.villageName,
          rawName: cVillageName,
          allowManualNameWhenNoId: true,
        ),
      ),
      MapEntry(
        context.tr('registration.post_office'),
        cPostOffice ?? notProvided,
      ),
      MapEntry(
        context.tr('registration.address_line'),
        cAddressLine ?? notProvided,
      ),
      MapEntry(
        context.tr('registration.pincode'),
        cPincode ?? notProvided,
      ),
      MapEntry(
        context.tr('registration.area_type'),
        cAreaRaw != null
            ? LocalizedValueHelper.translateOption(context, cAreaRaw)
            : notProvided,
      ),
    ];
  }

  Widget _buildDetails() {
    final recordStatus = _details?['record_status']?.toString();
    final assessmentStatus = _details?['assessment_status']?.toString();

    return RefreshIndicator(
      onRefresh: _loadAll,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Container(
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: Colors.grey.shade200),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    CircleAvatar(
                      radius: 28,
                      backgroundColor: const Color(0xFFE3F3E8),
                      child: const Icon(Icons.person, color: _green, size: 30),
                    ),
                    const SizedBox(width: 13),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _value('name'),
                            style: const TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 5),
                          Text(
                            _value('beneficiary_code'),
                            style: TextStyle(
                              color: Colors.grey.shade600,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    _statusChip(
                      LocalizedValueHelper.translateStatus(
                        context,
                        recordStatus,
                      ),
                      _green,
                    ),
                    _statusChip(
                      LocalizedValueHelper.translateStatus(
                        context,
                        assessmentStatus,
                      ),
                      Colors.orange.shade800,
                    ),
                  ],
                ),
              ],
            ),
          ),

          _sectionTitle(
            context.tr('beneficiary_detail.section_personal'),
            Icons.person_outline,
          ),
          _infoCard([
            MapEntry(
              context.tr('registration.gender'),
              LocalizedValueHelper.translateGender(
                context,
                _details?['gender'],
              ),
            ),
            MapEntry(context.tr('registration.dob'), _formatDate('dob')),
            MapEntry(context.tr('registration.age'), _formatAge()),
            MapEntry(
              context.tr('registration.registration_date'),
              _formatDate('registration_date'),
            ),
          ]),

          _sectionTitle(
            context.tr('beneficiary_detail.section_family'),
            Icons.family_restroom,
          ),
          _infoCard([
            MapEntry(
              context.tr('registration.relation_type'),
              _translatedValue('relation_type'),
            ),
            MapEntry(
              context.tr('registration.relation_name'),
              _value('relation_name'),
            ),
            MapEntry(
              context.tr('registration.father_name'),
              _value('father_name'),
            ),
            MapEntry(
              context.tr('registration.mother_name'),
              _value('mother_name'),
            ),
            MapEntry(
              context.tr('registration.spouse_name'),
              _value('spouse_name'),
            ),
          ]),

          _sectionTitle(
            context.tr('beneficiary_detail.section_contact'),
            Icons.call_outlined,
          ),
          _infoCard([
            MapEntry(
              context.tr('registration.mobile_number'),
              _value('mobile'),
            ),
            MapEntry(
              context.tr('registration.alt_mobile'),
              _value('alt_mobile'),
            ),
            MapEntry(
              context.tr('beneficiary_detail.aadhaar_available'),
              LocalizedValueHelper.formatBool(
                context,
                _details?['has_aadhaar'],
              ),
            ),
            MapEntry(
              context.tr('beneficiary_detail.aadhaar_last4'),
              _value('aadhaar_last4'),
            ),
          ]),

          _sectionTitle(
            context.tr('beneficiary_detail.permanent_address'),
            Icons.location_on_outlined,
          ),
          _infoCard(_buildPermanentAddressItems()),

          _sectionTitle(
            context.tr('beneficiary_detail.current_address'),
            Icons.home_work_outlined,
          ),
          _infoCard(_buildCurrentAddressItems()),

          _sectionTitle(
            context.tr('beneficiary_detail.section_consent'),
            Icons.verified_user_outlined,
          ),
          _infoCard([
            MapEntry(
              context.tr('beneficiary_detail.consent_given'),
              LocalizedValueHelper.formatBool(
                context,
                _details?['consent_given'],
              ),
            ),
            MapEntry(
              context.tr('beneficiary_detail.privacy_accepted'),
              LocalizedValueHelper.formatBool(
                context,
                _details?['privacy_consent'],
              ),
            ),
            MapEntry(
              context.tr('beneficiary_detail.consent_date'),
              _formatDate('consent_date'),
            ),
            MapEntry(
              context.tr('beneficiary_detail.remarks'),
              _value('remarks'),
            ),
            MapEntry(
              context.tr('beneficiary_detail.last_assessed'),
              _formatDate('last_assessed_at'),
            ),
            MapEntry(
              context.tr('beneficiary_detail.last_matched'),
              _formatDate('last_matched_at'),
            ),
          ]),

          // Available Documents Section
          _sectionTitle(
            context.tr('beneficiary_detail.section_documents'),
            Icons.folder_shared_outlined,
          ),
          _buildDocumentsSection(),

          const SizedBox(height: 24),

          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              onPressed: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => EligibleSchemesScreen(
                      beneficiaryId: widget.beneficiary.id,
                      beneficiaryName: widget.beneficiary.name,
                      beneficiary: widget.beneficiary,
                      beneficiaryDetails: _details,
                    ),
                  ),
                );
              },
              icon: const Icon(Icons.fact_check_outlined),
              label: Text(context.tr('dashboard.check_eligibility')),
              style: ElevatedButton.styleFrom(
                backgroundColor: _green,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 15),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
            ),
          ),

          const SizedBox(height: 12),

          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => BeneficiaryFollowupScreen(
                      beneficiaryId: widget.beneficiary.id,
                      beneficiaryName: widget.beneficiary.name,
                    ),
                  ),
                );
              },
              icon: const Icon(Icons.track_changes_outlined, color: _green),
              label: Text(
                context.tr('beneficiary_detail.track_followups'),
                style: const TextStyle(
                  color: _green,
                  fontWeight: FontWeight.bold,
                ),
              ),
              style: OutlinedButton.styleFrom(
                side: const BorderSide(color: _green, width: 1.5),
                padding: const EdgeInsets.symmetric(vertical: 15),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
            ),
          ),

          const SizedBox(height: 24),
        ],
      ),
    );
  }
}
