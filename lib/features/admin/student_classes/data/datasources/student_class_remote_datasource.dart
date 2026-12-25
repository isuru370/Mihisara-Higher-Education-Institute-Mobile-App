import 'dart:convert';

import 'package:flutter/widgets.dart';
import '../../../../../core/network/api_http.dart' as http;

import '../../../../../core/constants/api_constants.dart';
import '../../../../../core/offline/offline_service.dart';
import '../../../../../core/storage/session_storage.dart';
import '../models/deactivate_enrollment/deactivate_enrollment_request_model.dart';
import '../models/deactivate_enrollment/deactivate_enrollment_response_model.dart';
import '../models/get_class_with_grade_model/get_classes_by_grade_request_model.dart';
import '../models/get_class_with_grade_model/get_classes_by_grade_response_model.dart';
import '../models/store_student_class_enrollment/create_student_request_class_model.dart';
import '../models/store_student_class_enrollment/create_student_response_class_model.dart';
import '../models/student_class_enrollment_status_change_model/class_status_request_model.dart';
import '../models/student_class_enrollment_status_change_model/class_status_response_model.dart';

class StudentClassRemoteDatasource {
  Future<GetClassesByGradeResponseModel> getClassesByGrade({
    required GetClassesByGradeRequestModel request,
  }) async {
    final token = await SessionStorage.getToken();

    try {
      final url = '${ApiConstants.apiUrl}/student-classes/${request.gradeId}';

      final response = await OfflineService.instance.tryOnline(() => http.get(
        Uri.parse(url),
        headers: ApiConstants.headers(token: token),
      ));

      // no internet: from the offline copy
      if (response == null) {
        final offline = OfflineService.instance.classesOfGradeAnswer(request.gradeId.toString());
        if (offline == null) throw Exception('No internet, and the classes of this grade are not in this phone\'s offline copy.');
        return GetClassesByGradeResponseModel.fromJson(offline);
      }

      debugPrint('STATUS CODE: ${response.statusCode}');
      debugPrint('RESPONSE BODY: ${response.body}');

      if (response.statusCode == 200) {
        final decoded = jsonDecode(response.body);
        return GetClassesByGradeResponseModel.fromJson(
          decoded as Map<String, dynamic>,
        );
      } else {
        throw Exception(
          'Failed to fetch classes. Status: ${response.statusCode}, Body: ${response.body}',
        );
      }
    } catch (e, s) {
      debugPrint('GET CLASSES ERROR: $e');
      debugPrint('STACKTRACE: $s');
      rethrow;
    }
  }

  Future<CreateStudentClassResponseModel> createStudentClassEnrollment({
    required CreateStudentClassRequestModel request,
  }) async {
    final token = await SessionStorage.getToken();

    try {
      final url = '${ApiConstants.apiUrl}/student-class-enrollments';

      final body = request.toJson();
      // a student registered on this phone (no server id yet): on the phone
      final response = (int.tryParse(body['student_id'].toString()) ?? 0) <= 0
          ? null
          : await OfflineService.instance.tryOnline(() => http.post(
              Uri.parse(url),
              headers: ApiConstants.headers(token: token),
              body: jsonEncode(body),
            ));

      // no internet: added on this phone, sent later
      if (response == null) {
        try {
          return CreateStudentClassResponseModel(
            success: true,
            message: await OfflineService.instance.enrollStudent(body),
          );
        } on OfflineException catch (e) {
          throw Exception(e.message);
        }
      }

      debugPrint('STATUS CODE: ${response.statusCode}');
      debugPrint('RESPONSE BODY: ${response.body}');

      final decoded = jsonDecode(response.body);

      if (response.statusCode == 201 || response.statusCode == 200) {
        final body = decoded is Map<String, dynamic>
            ? decoded
            : <String, dynamic>{};

        // A 2xx answer means the enrollment was saved.
        return CreateStudentClassResponseModel(
          success: true,
          message: body['message']?.toString() ?? 'Student enrolled successfully.',
        );
      } else if (response.statusCode == 422) {
        final message = decoded['message']?.toString() ?? 'Validation failed';
        throw Exception(message);
      } else {
        throw Exception(
          decoded['message']?.toString() ??
              'Failed to create enrollment. Status: ${response.statusCode}',
        );
      }
    } catch (e, s) {
      debugPrint('CREATE ENROLLMENT ERROR: $e');
      debugPrint('STACKTRACE: $s');
      rethrow;
    }
  }

  Future<ClassStatusResponseModel> toggleClassStatus({
    required ClassStatusRequestModel request,
  }) async {
    final token = await SessionStorage.getToken();

    try {
      final url =
          '${ApiConstants.apiUrl}/student-class-enrollments/toggle-status/${request.studentEnrollmentId}';

      final response = await http.patch(
        Uri.parse(url),
        headers: ApiConstants.headers(token: token),
      );

      debugPrint('STATUS CODE: ${response.statusCode}');
      debugPrint('RESPONSE BODY: ${response.body}');

      final decoded = jsonDecode(response.body);

      if (response.statusCode == 200) {
        return ClassStatusResponseModel.fromJson(
          decoded as Map<String, dynamic>,
        );
      } else {
        throw Exception(
          decoded['message']?.toString() ??
              'Failed to change class status. Status: ${response.statusCode}',
        );
      }
    } catch (e, s) {
      debugPrint('TOGGLE CLASS STATUS ERROR: $e');
      debugPrint('STACKTRACE: $s');
      rethrow;
    }
  }

  Future<DeactivateEnrollmentResponseModel> deactivateEnrollment({
    required DeactivateEnrollmentRequestModel request,
  }) async {
    final token = await SessionStorage.getToken();

    try {
      final url =
          '${ApiConstants.apiUrl}/student-class-enrollments/${request.enrollmentId}/deactivate';

      final response = await http.patch(
        Uri.parse(url),
        headers: ApiConstants.headers(token: token),
      );

      debugPrint('STATUS CODE: ${response.statusCode}');
      debugPrint('RESPONSE BODY: ${response.body}');

      final decoded = jsonDecode(response.body);

      if (response.statusCode == 200) {
        return DeactivateEnrollmentResponseModel.fromJson(
          decoded as Map<String, dynamic>,
        );
      } else {
        throw Exception(
          decoded['message']?.toString() ??
              'Failed to deactivate enrollment. '
                  'Status: ${response.statusCode}',
        );
      }
    } catch (e, s) {
      debugPrint('DEACTIVATE ENROLLMENT ERROR: $e');
      debugPrint('STACKTRACE: $s');
      rethrow;
    }
  }
}
