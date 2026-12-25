part of 'offline_service.dart';

/// Registering a student with a card, adding classes, and the screens they
/// read (grades, admissions, classes of a grade, the card check), without
/// internet. Sent when the internet is back: students first, then their
/// classes, then payments (the server finds a class added offline by its
/// class and category).
extension OfflineRegister on OfflineService {
  Map<String, dynamic> get _register =>
      _pack?['register'] is Map ? Map<String, dynamic>.from(_pack!['register']) : <String, dynamic>{};

  /* ------------------------------------------------------------------ */
  /* what the screens read                                               */
  /* ------------------------------------------------------------------ */

  /// /grades
  Map<String, dynamic>? gradesAnswer() {
    final grades = _register['grades'];
    if (grades is! List) return null;
    return {'success': true, 'message': 'From the offline copy', 'data': grades};
  }

  /// /admission
  Map<String, dynamic>? admissionsAnswer() {
    final admissions = _register['admissions'];
    if (admissions is! List) return null;
    return {'success': true, 'data': admissions};
  }

  /// /student-classes/{gradeId}
  Map<String, dynamic>? classesOfGradeAnswer(String gradeId) {
    final all = _register['classes_by_grade'];
    final answer = all is Map ? all[gradeId] : null;
    return answer is Map ? Map<String, dynamic>.from(answer) : null;
  }

  /// /qr-code: is this card free to give?
  Map<String, dynamic> cardAnswer(String qrCode) {
    final qr = qrCode.trim().toUpperCase();
    final cards = (_register['cards'] as List? ?? const []).map((e) => e.toString().toUpperCase());
    if (cards.contains(qr)) {
      return {'status': true, 'message': 'Card is available'};
    }

    final student = find(qr)?['student'];
    if (student is Map) {
      return {
        'status': false,
        'message': 'Card already assigned',
        'student': {
          'id': student['id'],
          'initial_name': student['initial_name'],
          'img_url': student['image_url'],
          'grade': student['grade'] is Map ? student['grade']['grade_name'] : student['grade'],
          'guardian_mobile': '',
        },
        'current_card': null,
      };
    }

    return {'status': false, 'message': 'This card is not in this phone\'s offline copy (no internet).'};
  }

  void _useCard(String qr) {
    if (_pack == null) return;
    final register = _register;
    final cards = (register['cards'] as List? ?? const []).map((e) => e.toString().toUpperCase()).toList();
    cards.remove(qr.trim().toUpperCase());
    register['cards'] = cards;
    _pack!['register'] = register;
  }

  /* ------------------------------------------------------------------ */
  /* photo                                                              */
  /* ------------------------------------------------------------------ */

  /// A photo taken without internet: kept on the phone, sent with the
  /// student. The answer stands in for the quick photo id.
  Future<String> keepPhoto(File photo) async {
    final id = 'LOCAL-${OfflineService.uuid().substring(0, 8).toUpperCase()}';
    final folder = Directory('${_dir!.path}/photos');
    if (!await folder.exists()) await folder.create(recursive: true);
    await photo.copy('${folder.path}/$id.jpg');
    return id;
  }

  static bool isLocalPhoto(String? id) => id != null && id.startsWith('LOCAL-');

  /* ------------------------------------------------------------------ */
  /* register                                                           */
  /* ------------------------------------------------------------------ */

  /// Register on this phone (the /student-new body). The card must be free
  /// in the copy. With an admission: its receipt gets this phone's number.
  /// Answers like the server (CreateStudentResponseModel).
  Future<Map<String, dynamic>> registerStudent(Map<String, dynamic> body) async {
    final qr = body['card_qr_code']?.toString().trim().toUpperCase() ?? '';
    if (cardAnswer(qr)['status'] != true) {
      throw OfflineException('Card $qr cannot be given: ${cardAnswer(qr)['message']}');
    }

    final admissionId = int.tryParse(body['admission_id']?.toString() ?? '');
    Map? admission;
    if (admissionId != null) {
      admission = (_register['admissions'] as List? ?? const [])
          .whereType<Map>()
          .where((a) => a['id'].toString() == '$admissionId')
          .firstOrNull;
      if (_device == null) {
        throw const OfflineException(
          'This phone has no name yet, so it cannot take the admission fee without internet. '
          'When the internet is back, open Menu > "Offline mode" and give it a name, for example PH1.',
        );
      }
    }

    final now = OfflineService.clock();
    final user = await SessionStorage.getUser();
    final gradeId = int.tryParse(body['grade_id'].toString()) ?? 0;
    final grade = (_register['grades'] as List? ?? const [])
        .whereType<Map>()
        .where((g) => g['id'].toString() == '$gradeId')
        .firstOrNull;
    final photo = body['quick_image_id']?.toString();

    String? receipt;
    if (admission != null) {
      _counter += 1;
      receipt = '${_device!['code']}-${_counter.toString().padLeft(6, '0')}';
      await _writeJson('counter.json', _counter);
    }

    // a stand-in id (below zero) until the server gives the real one
    final tempId = -(now.millisecondsSinceEpoch % 1000000000);

    _registrations.add({
      'local_uuid': OfflineService.uuid(),
      'card_qr_code': qr,
      'initial_name': body['initial_name'],
      'guardian_mobile': body['guardian_mobile'],
      'grade_id': gradeId,
      'gender': body['gender'],
      'admission_id': admissionId,
      'admission_receipt_no': receipt,
      'registered_at': now.toIso8601String(),
      'user_id': user?.id,
      'device': deviceCode,
      if (OfflineRegister.isLocalPhoto(photo)) 'photo': '${_dir!.path}/photos/$photo.jpg',
      // kept on the phone only
      '_temp_id': tempId,
      '_grade_name': grade?['grade_name'],
    });
    await _writeJson('register.json', _registrations);

    _addLocalStudent(_registrations.last);
    await _save();
    _publish();

    return {
      'success': true,
      'message': 'No internet: registered on this phone. It is sent when the internet is back.',
      'student': {
        'id': tempId,
        'custom_id': qr,
        'initial_name': body['initial_name'],
        'full_name': body['initial_name'],
        'guardian_mobile': body['guardian_mobile'],
        'grade_id': gradeId,
        'gender': body['gender'],
        'img_url': null,
      },
      'portal': null,
      'admission_payment': admission == null
          ? null
          : {
              'id': 0,
              'receipt_number': receipt,
              'amount': admission['amount'].toString(),
              'status': 'paid (offline)',
              'paid_at': now.toIso8601String().replaceFirst('T', ' ').substring(0, 19),
              'payment_method': 'cash',
              'admission_name': admission['name'],
            },
    };
  }

  /// The student in the copy (so the add-class and payment screens find it).
  void _addLocalStudent(Map<String, dynamic> reg) {
    if (_pack == null) return;
    final qr = reg['card_qr_code'].toString();
    final students = _pack!['students'] is Map ? Map<String, dynamic>.from(_pack!['students']) : <String, dynamic>{};
    students[qr] ??= {
      'student': {
        'id': reg['_temp_id'],
        'custom_id': qr,
        'initial_name': reg['initial_name'],
        'full_name': reg['initial_name'],
        'image_url': null,
        'grade': reg['_grade_name'],
        'grade_id': reg['grade_id'],
      },
      'classes': <dynamic>[],
    };
    _pack!['students'] = students;
    _useCard(qr);
  }

  /// After a new copy: what this phone added and did not send yet.
  void _reapplyLocalRegistrations() {
    for (final reg in _registrations) {
      _addLocalStudent(reg);
    }
    _index();
    for (final e in _enrollments) {
      _addLocalClass(e);
    }
  }

  /* ------------------------------------------------------------------ */
  /* classes                                                            */
  /* ------------------------------------------------------------------ */

  /// The student by its id (the real one, or the stand-in of a student
  /// registered on this phone).
  MapEntry<String, Map>? _studentById(int id) {
    final students = _pack?['students'];
    if (students is! Map) return null;
    for (final entry in students.entries) {
      final value = entry.value;
      if (value is Map && value['student'] is Map && value['student']['id'].toString() == '$id') {
        return MapEntry(entry.key.toString(), value);
      }
    }
    return null;
  }

  /// /student-class-enrollments/read-student-class, from the copy.
  Map<String, dynamic>? studentClassesAnswer(String qrCode) {
    final data = find(qrCode);
    if (data == null) return null;
    final student = data['student'] as Map;

    return {
      'success': true,
      'message': 'From the offline copy',
      'student': {
        'id': student['id'],
        'custom_id': student['custom_id'],
        'initial_name': student['initial_name'],
        'img_url': student['image_url'],
        'grade_id': student['grade_id'],
        'grade_name': student['grade'] is Map ? student['grade']['grade_name'] : student['grade'],
        'temporary_qr_code': null,
      },
      'data': (data['classes'] as List? ?? const []).whereType<Map>().map((c) {
        final option = c['fee_option'];
        return {
          'enrollment_id': c['enrollment_id'],
          'class_id': c['student_class_id'] ?? 0,
          'class_name': c['class_name'],
          'grade_name': c['grade'],
          'teacher_name': c['teacher_initials'],
          'class_category_fee_id': c['fee_id'],
          'category_name': c['category_name'],
          'class_category_fee_option_id': option is Map ? option['id'] : null,
          'fee_option_label': option is Map ? option['label'] : null,
          'is_active': true,
          'is_free_card': c['is_free_card'] ?? false,
          'final_fee': c['final_fee'],
          'paid_amount': 0,
          'balance': c['balance'] ?? 0,
          'payment_status': c['payment_status'] ?? '',
          'registered_date': c['enrolled_at'],
        };
      }).toList(),
    };
  }

  /// Add a class on this phone (the /student-class-enrollments body).
  Future<String> enrollStudent(Map<String, dynamic> body) async {
    final studentId = int.tryParse(body['student_id'].toString()) ?? 0;
    final entry = _studentById(studentId);
    if (entry == null) {
      throw const OfflineException('No internet, and this student is not in this phone\'s offline copy.');
    }

    final classId = int.tryParse(body['student_class_id'].toString()) ?? 0;
    final feeId = int.tryParse(body['class_category_fee_id'].toString()) ?? 0;
    final already = (entry.value['classes'] as List? ?? const [])
        .whereType<Map>()
        .any((c) => c['fee_id'].toString() == '$feeId');
    if (already) {
      throw const OfflineException('Student is already enrolled in this class category.');
    }
    if (_findClass(classId, feeId) == null) {
      throw const OfflineException('This class is not in this phone\'s offline copy.');
    }

    final user = await SessionStorage.getUser();
    final item = {
      'local_uuid': OfflineService.uuid(),
      'code': entry.key,
      'student_class_id': classId,
      'class_category_fee_id': feeId,
      if (body['class_category_fee_option_id'] != null) 'class_category_fee_option_id': body['class_category_fee_option_id'],
      'is_free_card': body['is_free_card'] == true,
      'note': body['note'],
      'enrolled_at': OfflineService.clock().toIso8601String(),
      'user_id': user?.id,
      'device': deviceCode,
      // a stand-in enrollment id (below zero) for payments on this phone
      '_enrollment_id': -(_enrollments.length + 1 + (OfflineService.clock().millisecondsSinceEpoch % 100000) * 100),
    };
    _enrollments.add(item);
    await _writeJson('enroll.json', _enrollments);

    _addLocalClass(item);
    _index();
    await _save();
    _publish();

    return 'No internet: added on this phone. It is sent when the internet is back.';
  }

  /// The class and its category from the copy's classes of every grade.
  (Map cls, Map fee)? _findClass(int classId, int feeId) {
    final all = _register['classes_by_grade'];
    if (all is! Map) return null;
    for (final answer in all.values) {
      for (final cls in (answer is Map ? answer['data'] as List? ?? const [] : const [])) {
        if (cls is! Map || cls['class_id'].toString() != '$classId') continue;
        for (final fee in (cls['category_fees'] as List? ?? const [])) {
          if (fee is Map && fee['class_category_fee_id'].toString() == '$feeId') return (cls, fee);
        }
      }
    }
    return null;
  }

  void _addLocalClass(Map<String, dynamic> e) {
    final students = _pack?['students'];
    final student = students is Map ? students[e['code']] : null;
    if (student is! Map) return;
    final found = _findClass(int.tryParse(e['student_class_id'].toString()) ?? 0, int.tryParse(e['class_category_fee_id'].toString()) ?? 0);
    if (found == null) return;
    final (cls, fee) = found;

    final classes = student['classes'] is List ? List<dynamic>.from(student['classes']) : <dynamic>[];
    if (classes.whereType<Map>().any((c) => c['fee_id'].toString() == e['class_category_fee_id'].toString())) return;

    Map? option;
    for (final o in (fee['fee_options'] as List? ?? const [])) {
      if (o is Map && o['id'].toString() == e['class_category_fee_option_id']?.toString()) option = o;
    }
    final amount = e['is_free_card'] == true ? 0 : (option?['fee'] ?? fee['fee'] ?? 0);

    classes.add({
      'enrollment_id': e['_enrollment_id'],
      'student_class_id': cls['class_id'],
      'fee_id': fee['class_category_fee_id'],
      'class_name': cls['class_name'],
      'grade': cls['grade_name'],
      'teacher_initials': cls['teacher_name'],
      'category_name': fee['category_name'],
      'category_id': fee['class_category_id'],
      'class_fee': amount,
      'total_fee': amount,
      'final_fee': amount,
      'fee_option': option,
      'is_free_card': e['is_free_card'] == true,
      'payment_status': 'pending',
      'paid_months': <String>[],
      'paid_receipts': <String, dynamic>{},
      'last_payment': null,
      'enrolled_at': e['enrolled_at'].toString().substring(0, 10),
    });
    student['classes'] = classes;
  }

  /* ------------------------------------------------------------------ */
  /* sending                                                            */
  /* ------------------------------------------------------------------ */

  /// Students registered offline, one by one (with the photo).
  Future<void> syncRegistrations() async {
    if (_registrations.isEmpty) return;
    final token = await SessionStorage.getToken();

    for (final reg in List<Map<String, dynamic>>.from(_registrations)) {
      final request = http.MultipartRequest('POST', Uri.parse('${ApiConstants.apiUrl}/offline/register'))
        ..headers.addAll({'Accept': 'application/json', if (token != null) 'Authorization': 'Bearer $token'});

      reg.forEach((key, value) {
        if (key.startsWith('_') || key == 'photo' || value == null) return;
        request.fields[key] = value.toString();
      });
      final photo = reg['photo']?.toString();
      if (photo != null && await File(photo).exists()) {
        request.files.add(await http.MultipartFile.fromPath('photo', photo));
      }

      final response = await http.Response.fromStream(await request.send().timeout(const Duration(seconds: 60)));
      setOnline(true);
      if (response.statusCode != 200) {
        debugPrint('Offline register sync: ${response.statusCode} ${response.body}');
        return; // in order: the rest waits
      }

      final result = (jsonDecode(response.body) as Map<String, dynamic>)['result'];
      if (result is Map && result['status'] == 'retry') return;

      _registrations.remove(reg);
      await _writeJson('register.json', _registrations);
      if (photo != null) {
        final file = File(photo);
        if (await file.exists()) await file.delete();
      }
    }
    _publish();
  }

  /// Classes added offline (after their students).
  Future<void> syncEnrollments() async {
    if (_enrollments.isEmpty || _registrations.isNotEmpty) return;

    final items = _enrollments.map((e) => Map<String, dynamic>.from(e)..removeWhere((k, v) => k.startsWith('_') || v == null)).toList();
    final response = await _post('/offline/enroll', {'items': items}, timeout: const Duration(seconds: 30));
    if (response.statusCode != 200) {
      debugPrint('Offline enroll sync: ${response.statusCode} ${response.body}');
      return;
    }
    final results = (jsonDecode(response.body) as Map<String, dynamic>)['results'];
    if (results is! Map) return;

    _enrollments.removeWhere((e) {
      final res = results[e['local_uuid']];
      return res is Map && res['status'] != 'retry';
    });
    await _writeJson('enroll.json', _enrollments);
    _publish();
  }
}
