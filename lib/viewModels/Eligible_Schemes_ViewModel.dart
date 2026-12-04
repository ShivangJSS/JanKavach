import 'dart:io';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../data/models/eligible_scheme_model.dart';
import '../data/services/eligible_schemes_repository.dart';

class EligibleSchemesViewModel extends ChangeNotifier {
  final EligibleSchemesRepository _repository;

  EligibleSchemesViewModel({EligibleSchemesRepository? repository})
      : _repository = repository ?? EligibleSchemesRepository();

  bool _isLoading = false;
  bool _isShowingCachedData = false;
  bool _isOfflineEvaluated = false;
  bool _isOutdatedFallback = false;
  String? _error;
  EligibleSchemesResponse? _result;

  Set<String> _syncedAppliedSchemeCodes = {};
  Set<String> _genuineCompletedSchemeCodes = {};
  bool _didSyncAppliedFromServer = false;
  bool _isSurveyCompletedFromServer = false;
  int _appliedSyncVersion = 0;
  String? _syncedBeneficiaryCode;

  bool get isLoading => _isLoading;
  bool get isShowingCachedData => _isShowingCachedData;
  bool get isOfflineEvaluated => _isOfflineEvaluated;
  bool get isOutdatedFallback => _isOutdatedFallback;
  String? get error => _error;
  EligibleSchemesResponse? get result => _result;

  Set<String> get syncedAppliedSchemeCodes => Set.unmodifiable(_syncedAppliedSchemeCodes);
  Set<String> get genuineCompletedSchemeCodes => Set.unmodifiable(_genuineCompletedSchemeCodes);
  bool get didSyncAppliedFromServer => _didSyncAppliedFromServer;
  bool get isSurveyCompletedFromServer => _isSurveyCompletedFromServer;
  int get appliedSyncVersion => _appliedSyncVersion;
  String? get syncedBeneficiaryCode => _syncedBeneficiaryCode;

  List<EligibleSchemeModel> get eligibleSchemes =>
      _result?.eligibleSchemes ?? [];

  List<EligibleSchemeModel> get potentiallyEligibleSchemes =>
      _result?.potentiallyEligibleSchemes ?? [];

  Map<String, dynamic> get summary =>
      _result?.summary ?? {};

  Future<void> checkEligibility(
    int beneficiaryId, {
    Map<String, dynamic>? beneficiaryProfile,
  }) async {
    await _fetch(
      beneficiaryId: beneficiaryId,
      request: () => _repository.checkEligibility(
        beneficiaryId: beneficiaryId,
        beneficiaryProfile: beneficiaryProfile,
      ),
    );
  }

  Future<void> loadStoredEligibility(
    int beneficiaryId, {
    Map<String, dynamic>? beneficiaryProfile,
  }) async {
    await _fetch(
      beneficiaryId: beneficiaryId,
      request: () => _repository.getStoredEligibility(
        beneficiaryId: beneficiaryId,
        beneficiaryProfile: beneficiaryProfile,
      ),
    );
  }

  Future<void> _fetch({
    required int beneficiaryId,
    required Future<EligibleSchemesResponse> Function() request,
  }) async {
    if (beneficiaryId == 0) {
      _error = 'Invalid beneficiary ID.';
      notifyListeners();
      return;
    }

    _isLoading = true;
    _error = null;
    notifyListeners();

    try {
      final response = await request();

      if (!response.success && response.eligibleSchemes.isEmpty && response.potentiallyEligibleSchemes.isEmpty) {
        _error = response.message.isNotEmpty
            ? response.message
            : 'Unable to fetch schemes.';
      } else {
        _result = response;
        _isShowingCachedData = _repository.lastResultFromCache;
        _isOfflineEvaluated = _repository.lastResultOfflineCalculated;
        _isOutdatedFallback = _repository.lastResultOutdatedFallback;

        final syncRes = _repository.lastAppliedSyncResult;
        if (syncRes != null) {
          _didSyncAppliedFromServer = syncRes.syncedFromServer;
          _syncedAppliedSchemeCodes = Set<String>.from(syncRes.appliedSchemeCodes);
          _genuineCompletedSchemeCodes = Set<String>.from(syncRes.genuineCompletedSchemeCodes);
          _isSurveyCompletedFromServer =
              syncRes.syncedFromServer && (syncRes.appliedSchemeCodes.isNotEmpty || syncRes.hasServerCleared);
          if (syncRes.beneficiaryCode != null && syncRes.beneficiaryCode!.isNotEmpty) {
            _syncedBeneficiaryCode = syncRes.beneficiaryCode;
          }
          _appliedSyncVersion++;
        }
      }
    } on DioException catch (e) {
      final responseData = e.response?.data;
      String? serverMessage;

      if (responseData is Map) {
        serverMessage = responseData['message']?.toString() ??
            responseData['detail']?.toString();
      }

      if (e.type == DioExceptionType.connectionError ||
          e.error is SocketException) {
        _error = 'Network error. Please check your internet connection.';
      } else {
        _error = serverMessage ??
            (e.response == null
                ? 'Network error. Please check your connection.'
                : 'Unable to fetch eligible schemes '
                '(HTTP ${e.response?.statusCode ?? 'error'}).');
      }
    } catch (e, stackTrace) {
      debugPrint('Eligibility request failed: $e');
      debugPrintStack(stackTrace: stackTrace);
      final rawMsg = e.toString().replaceFirst('Exception: ', '').trim();
      _error = rawMsg.isNotEmpty
          ? rawMsg
          : 'Something went wrong while fetching schemes.';
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<AppliedSchemesSyncResult> submitAppliedSchemes({
    required int beneficiaryId,
    required Set<String> selectedCodes,
    required Set<String> previousServerAppliedCodes,
    String? beneficiaryCode,
  }) async {
    final res = await _repository.submitAlreadyAppliedSelection(
      beneficiaryId: beneficiaryId,
      selectedCodes: selectedCodes,
      previousServerAppliedCodes: previousServerAppliedCodes,
      genuineCompletedCodes: _genuineCompletedSchemeCodes,
      eligibleSchemes: eligibleSchemes,
      beneficiaryCode: beneficiaryCode ?? _syncedBeneficiaryCode,
    );

    _syncedAppliedSchemeCodes = Set<String>.from(res.appliedSchemeCodes);
    if (res.syncedFromServer) {
      _didSyncAppliedFromServer = true;
      _isSurveyCompletedFromServer = true;
    }
    _appliedSyncVersion++;
    notifyListeners();
    return res;
  }

  void clear() {
    _result = null;
    _error = null;
    _isLoading = false;
    _isShowingCachedData = false;
    _isOfflineEvaluated = false;
    _isOutdatedFallback = false;
    _syncedAppliedSchemeCodes = {};
    _genuineCompletedSchemeCodes = {};
    _didSyncAppliedFromServer = false;
    _isSurveyCompletedFromServer = false;
    _appliedSyncVersion = 0;
    _syncedBeneficiaryCode = null;
    notifyListeners();
  }
}
