import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import '../../../../../core/network/api_http.dart' as http;

import '../../../../../core/constants/api_constants.dart';
import '../../../../../core/offline/offline_service.dart';
import '../../../../../core/storage/session_storage.dart';
import '../model/scan_attendance_new/scan_attendance_request_model.dart';
import '../model/scan_attendance_new/scan_attendance_response_model.dart';
import 'scan_attendance_exception.dart';

class ScanAttendanceRemoteDatasource {
  /// Mark on the server, or without internet on this phone (from the
  /// offline copy: today's classes; sent when the internet is back).
  Future<ScanAttendanceResponseModel> readAttendance({
    required ScanAttendanceRequestModel requestModel,
  }) async {
    final offline = OfflineService.instance;

    // known offline: on this phone at once (no waiting for the network)
    if (offline.isOffline) {
      return _markOnPhone(requestModel);
    }

    final token = await SessionStorage.getToken();

    final http.Response response;

    try {
      response = await http
          .post(
            Uri.parse('${ApiConstants.apiUrl}/new-attendance/scan'),
            headers: ApiConstants.headers(token: token),
            body: jsonEncode(requestModel.toJson()),
          )
          .timeout(const Duration(seconds: 6));
      offline.setOnline(true);
    } on TimeoutException {
      offline.setOnline(false);
      return _markOnPhone(requestModel);
    } on http.ClientException {
      offline.setOnline(false);
      return _markOnPhone(requestModel);
    }

    if (response.statusCode == 401) {
      throw ScanAttendanceException(
        'You are logged out. Log in again, then scan the card again.',
        statusCode: response.statusCode,
      );
    }

    debugPrint('ATTENDANCE STATUS: ${response.statusCode}');

    debugPrint('ATTENDANCE BODY: ${response.body}');

    dynamic decodedBody;

    try {
      decodedBody = jsonDecode(response.body);
    } catch (e) {
      throw ScanAttendanceException(
        'Invalid response received from attendance server.',
        statusCode: response.statusCode,
      );
    }

    if (response.statusCode == 200 || response.statusCode == 201) {
      return ScanAttendanceResponseModel.fromJson(
        decodedBody as Map<String, dynamic>,
      );
    }

    final message = decodedBody is Map<String, dynamic>
        ? decodedBody['message']?.toString()
        : null;

    if (message == null || message.isEmpty) {
      throw ScanAttendanceException(
        response.statusCode == 404
            ? 'The attendance service was not found on the server. '
                'Update the server, then try again.'
            : 'Failed to mark attendance (server error '
                '${response.statusCode}).',
        statusCode: response.statusCode,
      );
    }

    throw ScanAttendanceException(
      message,
      statusCode: response.statusCode,
    );
  }

  Future<ScanAttendanceResponseModel> _markOnPhone(ScanAttendanceRequestModel request) async {
    try {
      final json = await OfflineService.instance.markAttendance(
        code: request.code,
        markMethod: request.markMethod,
        classScheduleId: request.classScheduleId,
      );
      return ScanAttendanceResponseModel.fromJson(json);
    } on OfflineException catch (e) {
      throw ScanAttendanceException(e.message);
    }
  }
}
