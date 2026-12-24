import 'dart:convert';

import 'package:flutter/material.dart';
import '../../../../../core/network/api_http.dart' as http;

import '../../../../../core/constants/api_constants.dart';
import '../../../../../core/offline/offline_service.dart';
import '../../../../../core/storage/session_storage.dart';
import '../model/scan_payment_new/scan_payment_request_model.dart';
import '../model/scan_payment_new/scan_payment_response_model.dart';

class ScanPaymentRemoteDatasource {
  /// The student from the server, or without internet from this phone's
  /// offline copy (OfflineService).
  Future<ScanPaymentResponseModel> readPayment({
    required ScanPaymentRequestModel requestModel,
  }) async {
    final offline = OfflineService.instance;

    // known offline: the copy at once (no waiting for the network)
    if (offline.isOffline) {
      return _fromCopy(requestModel.code);
    }

    final token = await SessionStorage.getToken();

    final http.Response response;
    try {
      response = await http
          .post(
            Uri.parse('${ApiConstants.apiUrl}/new-payment/read'),
            headers: ApiConstants.headers(token: token),
            body: jsonEncode(
              requestModel.toJson(),
            ),
          )
          .timeout(const Duration(seconds: 6));
      offline.setOnline(true);
    } catch (e) {
      if (!OfflineService.isNetworkError(e)) rethrow;
      offline.setOnline(false);
      return _fromCopy(requestModel.code);
    }

    if (response.statusCode == 401) {
      throw Exception('You are logged out. Log in again, then scan the student again.');
    }

    debugPrint(
      'PAYMENT SCAN STATUS: ${response.statusCode}',
    );

    debugPrint(
      'PAYMENT SCAN BODY: ${response.body}',
    );

    dynamic decodedBody;

    try {
      decodedBody = jsonDecode(response.body);
    } catch (e) {
      throw Exception(
        'Invalid response received from payment server.',
      );
    }

    if (response.statusCode == 200 ||
        response.statusCode == 201) {
      if (decodedBody is! Map<String, dynamic>) {
        throw Exception(
          'Invalid payment response format.',
        );
      }

      /*
      |--------------------------------------------------------------------------
      | API Response
      |--------------------------------------------------------------------------
      |
      | {
      |   "status": "success",
      |   "message": "...",
      |   "data": {
      |      "student": {},
      |      "classes": []
      |   }
      | }
      |
      */

      final data = decodedBody['data'];

      if (data is! Map<String, dynamic>) {
        throw Exception(
          'Payment data not found in server response.',
        );
      }

      return ScanPaymentResponseModel.fromJson(
        data,
      );
    }

    final message =
        decodedBody is Map<String, dynamic>
            ? decodedBody['message']?.toString()
            : null;

    throw Exception(
      message ?? 'Failed to scan payment.',
    );
  }

  ScanPaymentResponseModel _fromCopy(String code) {
    final data = OfflineService.instance.find(code);
    if (data == null) {
      throw Exception(
        'No internet, and student ${code.trim()} is not in this phone\'s offline copy. '
        'Check the ID, or take this payment when the internet is back.',
      );
    }
    return ScanPaymentResponseModel.fromJson(data);
  }
}