import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexorait_education_app/core/offline/offline_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, dynamic> pack() => {
      'meta': {'version': 'v1', 'students': 1},
      'students': {
        'SA10001': {
          'student': {'id': 7, 'custom_id': 'SA10001', 'initial_name': 'A. Silva', 'full_name': 'Amal Silva', 'grade': '10'},
          'classes': <dynamic>[],
        },
      },
      'aliases': <String, dynamic>{},
      'schedules': <dynamic>[],
      'attended': <String, dynamic>{},
      'register': {
        'grades': [
          {'id': 3, 'grade_name': '10'},
        ],
        'admissions': [
          {'id': 1, 'name': 'Admission', 'amount': 1000},
        ],
        'classes_by_grade': {
          '3': {
            'success': true,
            'data': [
              {
                'class_id': 5,
                'class_name': 'Maths 10',
                'grade_name': '10',
                'teacher_name': 'T. Perera',
                'category_fees': [
                  {'class_category_fee_id': 21, 'class_category_id': 1, 'category_name': 'Theory', 'fee': 2000, 'fee_options': <dynamic>[]},
                ],
              },
            ],
          },
        },
        'cards': ['MH0101', 'MH0102'],
      },
      'changes_since': 'v1',
    };

Map<String, dynamic> newStudent([String card = 'mh0101', int? admission = 1]) => {
      'card_qr_code': card,
      'quick_image_id': null,
      'initial_name': 'N. Perera',
      'guardian_mobile': '0712345678',
      'grade_id': 3,
      'gender': 'female',
      'admission_id': admission,
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  final service = OfflineService.instance;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    dir = await Directory.systemTemp.createTemp('offline-reg');
    await service.debugUse(dir: dir, pack: pack(), device: 'PH1');
  });

  tearDown(() async => dir.delete(recursive: true));

  test('the screens read grades, admissions, classes and cards from the copy', () {
    expect(service.gradesAnswer()!['data'], [
      {'id': 3, 'grade_name': '10'},
    ]);
    expect(service.admissionsAnswer()!['data'][0]['amount'], 1000);
    expect(service.classesOfGradeAnswer('3')!['data'][0]['class_name'], 'Maths 10');
    expect(service.cardAnswer('mh0101')['status'], true);
    expect(service.cardAnswer('SA10001')['message'], 'Card already assigned');
    expect(service.cardAnswer('XX9')['status'], false);
  });

  test('register, add a class and pay on the phone, all waiting in order', () async {
    final answer = await service.registerStudent(newStudent());
    expect(answer['student']['custom_id'], 'MH0101');
    expect(answer['admission_payment']['receipt_number'], 'PH1-000001');
    expect(answer['admission_payment']['amount'], '1000');
    expect(service.cardAnswer('MH0101')['status'], false); // given now
    expect(service.pending.value, 1);

    final studentId = answer['student']['id'] as int;
    expect(studentId < 0, isTrue);
    expect(service.studentClassesAnswer('MH0101')!['data'], isEmpty);

    final message = await service.enrollStudent({'student_id': studentId, 'student_class_id': 5, 'class_category_fee_id': 21, 'is_free_card': false});
    expect(message, contains('added on this phone'));
    expect(service.pending.value, 2);

    final classes = service.studentClassesAnswer('MH0101')!['data'] as List;
    expect(classes.single['class_name'], 'Maths 10');
    expect(classes.single['category_name'], 'Theory');

    // the payment screen finds the class (no enrollment id on the server yet)
    final cls = service.find('MH0101')!['classes'][0] as Map;
    expect(cls['final_fee'], 2000);
    expect((cls['enrollment_id'] as int) < 0, isTrue);

    final payment = {
      'code': 'MH0101', 'enrollment_id': cls['enrollment_id'], 'amount': 2000, 'payment_month': '2026-12-01',
      'payment_method': 'cash', 'mark_method': 'qr_mobile', 'local_uuid': OfflineService.uuid(),
    };
    final paid = await service.savePayments([payment]);
    expect(paid['receipt']['rows'][0]['receipt_number'], 'PH1-000002');
    expect(payment['student_class_id'], 5);
    expect(payment['class_category_fee_id'], 21);
    expect(service.pending.value, 3);
  });

  test('the same class twice and a card given are refused', () async {
    final answer = await service.registerStudent(newStudent('MH0102', null));
    final id = answer['student']['id'] as int;
    await service.enrollStudent({'student_id': id, 'student_class_id': 5, 'class_category_fee_id': 21});

    expect(
      () => service.enrollStudent({'student_id': id, 'student_class_id': 5, 'class_category_fee_id': 21}),
      throwsA(isA<OfflineException>().having((e) => e.message, 'message', 'Student is already enrolled in this class category.')),
    );
    expect(
      () => service.registerStudent(newStudent('MH0102', null)),
      throwsA(isA<OfflineException>().having((e) => e.message, 'message', contains('cannot be given'))),
    );
  });

  test('an existing student gets a class on the phone', () async {
    await service.enrollStudent({'student_id': 7, 'student_class_id': 5, 'class_category_fee_id': 21});
    expect((service.find('SA10001')!['classes'] as List).single['class_name'], 'Maths 10');
  });
}
