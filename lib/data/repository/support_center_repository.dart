import 'dart:io';

import 'package:dio/dio.dart';

import '../../core/config/app_config.dart';
import '../models/support_center_model.dart';
import '../services/api_service.dart';
import '../services/storage_service.dart';

class SupportCenterException implements Exception {
  final String message;
  final bool isAuthError;
  final bool isNetworkError;
  final int? statusCode;

  const SupportCenterException(
    this.message, {
    this.isAuthError = false,
    this.isNetworkError = false,
    this.statusCode,
  });

  @override
  String toString() => message;
}

class SupportCenterRepository {
  final Dio _dio;

  SupportCenterRepository({Dio? dio}) : _dio = dio ?? ApiService().dio;

  String resolveEndpointUrl() {
    final base = _dio.options.baseUrl.replaceAll(RegExp(r'/+$'), '');
    if (base.endsWith('/api/mobile/user')) {
      return '${base.substring(0, base.length - '/user'.length)}/support-center';
    }
    if (base.endsWith('/api/mobile')) {
      return '$base/support-center';
    }
    final configBase = AppConfig.baseUrl.replaceAll(RegExp(r'/+$'), '');
    return '$configBase/support-center';
  }

  Future<SupportCenterModel?> getCachedSupportCenter() {
    return StorageService.getCachedSupportCenter();
  }

  Future<SupportCenterModel> fetchSupportCenter() async {
    try {
      final response = await _dio.get(resolveEndpointUrl());
      final dynamic body = response.data;

      if (body is! Map) {
        throw const SupportCenterException(
          'Invalid support center response from server.',
        );
      }

      final map = Map<String, dynamic>.from(body);
      if (map['success'] == false) {
        final serverMsg = map['message']?.toString().trim();
        throw SupportCenterException(
          (serverMsg != null && serverMsg.isNotEmpty)
              ? serverMsg
              : 'Unable to fetch support center details.',
        );
      }

      final parsed = SupportCenterModel.fromJson(map);
      if (!parsed.hasAnyValidContact) {
        throw const SupportCenterException(
          'Support contact details received from server were empty or invalid.',
        );
      }

      await StorageService.saveCachedSupportCenter(parsed);
      return parsed;
    } on SupportCenterException {
      rethrow;
    } on DioException catch (e) {
      throw _mapDioException(e);
    } catch (_) {
      throw const SupportCenterException(
        'Unable to fetch latest support contact details.',
      );
    }
  }

  SupportCenterException _mapDioException(DioException e) {
    final status = e.response?.statusCode;
    final dynamic data = e.response?.data;
    String? serverMsg;
    if (data is Map && data['message'] != null) {
      final candidate = data['message'].toString().trim();
      if (candidate.isNotEmpty) {
        serverMsg = candidate;
      }
    }

    if (status == 401 || status == 403) {
      return SupportCenterException(
        serverMsg ?? 'Session expired or unauthorized. Please log in again.',
        isAuthError: true,
        statusCode: status,
      );
    }

    final isOfflineType = e.type == DioExceptionType.connectionError ||
        e.type == DioExceptionType.connectionTimeout ||
        e.type == DioExceptionType.receiveTimeout ||
        e.type == DioExceptionType.sendTimeout ||
        e.error is SocketException;

    if (isOfflineType) {
      return SupportCenterException(
        serverMsg ?? 'Unable to connect to server. Please check your internet connection.',
        isNetworkError: true,
        statusCode: status,
      );
    }

    return SupportCenterException(
      serverMsg ?? 'Unable to fetch latest support contact details.',
      statusCode: status,
    );
  }
}
