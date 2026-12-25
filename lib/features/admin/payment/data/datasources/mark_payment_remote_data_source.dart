import 'dart:convert';

import '../../../../../core/network/api_http.dart' as http;

import '../../../../../core/constants/api_constants.dart';
import '../../../../../core/offline/offline_service.dart';
import '../../../../../core/storage/session_storage.dart';
import '../models/mark_payment_request_model.dart';
import '../models/mark_payment_response_model.dart';
import '../models/payment_history/payment_history_request_model.dart';
import '../models/payment_history/payment_history_response_model.dart';
import '../models/today_payments/today_payments_request_model.dart';
import '../models/today_payments/today_payments_response_model.dart';

class MarkPaymentRemoteDataSource {
  const MarkPaymentRemoteDataSource();

  /// Save the payments on the server, or without internet on this phone
  /// (OfflineService: a PH1-... receipt number, sent when the internet is
  /// back). Every payment carries a local_uuid: sent twice, saved once.
  Future<MarkPaymentResponseModel> markPayment({
    required MarkPaymentRequestModel requestModel,
  }) async {
    final offline = OfflineService.instance;
    final payments = requestModel.payments.map((p) {
      final row = p.toJson()..remove('paid_at');
      row['local_uuid'] = OfflineService.uuid();
      return row;
    }).toList();

    // a class added on this phone (no enrollment id on the server yet):
    // the payment stays on the phone too, and goes after the class
    final classAddedOffline = payments.any((p) => (int.tryParse(p['enrollment_id'].toString()) ?? 0) <= 0);

    try {
      if (offline.isOffline || classAddedOffline) {
        return MarkPaymentResponseModel.fromJson(await offline.savePayments(payments));
      }

      final token = await SessionStorage.getToken();

      final http.Response response;
      try {
        response = await http
            .post(
              Uri.parse('${ApiConstants.apiUrl}/new-payment/bulk-pay'),
              headers: ApiConstants.headers(token: token),
              body: jsonEncode({'payments': payments}),
            )
            .timeout(const Duration(seconds: 20));
        offline.setOnline(true);
      } catch (e) {
        if (!OfflineService.isNetworkError(e)) rethrow;
        // the internet went: saved on this phone, sent later
        offline.setOnline(false);
        return MarkPaymentResponseModel.fromJson(await offline.savePayments(payments));
      }

      if (response.statusCode == 401) {
        throw Exception('You are logged out: the payment was not saved. Log in again and take the payment.');
      }

      final dynamic decoded = jsonDecode(response.body);

      if (decoded is! Map<String, dynamic>) {
        throw Exception('Invalid server response');
      }

      final Map<String, dynamic> jsonBody = decoded;

      if (response.statusCode == 200 || response.statusCode == 201) {
        final dynamic data = jsonBody['data'];

        if (data is! Map<String, dynamic>) {
          throw Exception(
            jsonBody['message']?.toString() ??
                'Payment response data not found',
          );
        }

        final saved = data['payments'] is List ? data['payments'] as List : const [];
        await offline.markPaidOnline(
          payments,
          saved.map((p) => p is Map ? (p['receipt_number']?.toString() ?? '') : '').toList(),
        );

        return MarkPaymentResponseModel.fromJson(data);
      }

      final message =
          jsonBody['message']?.toString() ?? 'Failed to mark payment';

      throw Exception(message);
    } on FormatException {
      throw Exception('Invalid server response format');
    } on OfflineException catch (e) {
      throw Exception(e.message);
    } on http.ClientException catch (e) {
      throw Exception('Network error: ${e.message}');
    } catch (e) {
      throw Exception(e.toString().replaceFirst('Exception: ', ''));
    }
  }

  Future<TodayPaymentsResponseModel> getTodayPayments({
    required TodayPaymentsRequestModel requestModel,
  }) async {
    try {
      final token = await SessionStorage.getToken();

      final response = await http.post(
        Uri.parse('${ApiConstants.apiUrl}/payments/today'),
        headers: ApiConstants.headers(token: token),
        body: jsonEncode(requestModel.toJson()),
      );

      final Map<String, dynamic> jsonBody = jsonDecode(response.body);

      if (response.statusCode == 200 || response.statusCode == 201) {
        return TodayPaymentsResponseModel.fromJson(jsonBody);
      }

      final message =
          jsonBody['message']?.toString() ?? 'Failed to fetch payments';

      throw Exception(message);
    } on FormatException {
      throw Exception('Invalid server response format');
    } on http.ClientException catch (e) {
      throw Exception('Network error: ${e.message}');
    } catch (e) {
      throw Exception(e.toString());
    }
  }

  Future<PaymentHistoryResponseModel> getPaymentHistory({
    required PaymentHistoryRequestModel requestModel,
  }) async {
    try {
      final token = await SessionStorage.getToken();

      final uri = Uri.parse(
        '${ApiConstants.apiUrl}/payments/students/${requestModel.studentId}/enrollments/${requestModel.enrollmentId}',
      );

      final response = await http.get(
        uri,
        headers: ApiConstants.headers(token: token),
      );

      final Map<String, dynamic> jsonBody = jsonDecode(response.body);

      if (response.statusCode == 200 || response.statusCode == 201) {
        return PaymentHistoryResponseModel.fromJson(jsonBody);
      }

      final message =
          jsonBody['message']?.toString() ?? 'Failed to fetch payment history';

      throw Exception(message);
    } on FormatException {
      throw Exception('Invalid server response format');
    } on http.ClientException catch (e) {
      throw Exception('Network error: ${e.message}');
    } catch (e) {
      throw Exception(e.toString());
    }
  }
}
