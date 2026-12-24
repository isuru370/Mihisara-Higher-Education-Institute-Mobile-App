import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexorait_education_app/core/offline/offline_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, dynamic> pack() => {
      'meta': {'version': 'v1', 'students': 1},
      'students': {
        'SA10001': {
          'student': {'id': 7, 'custom_id': 'SA10001', 'initial_name': 'A. Silva', 'full_name': 'Amal Silva'},
          'classes': [
            {
              'enrollment_id': 11,
              'class_name': 'Maths 10',
              'grade': '10',
              'teacher_initials': 'T',
              'category_name': 'Theory',
              'final_fee': 2000,
              'paid_months': ['2026-10'],
              'paid_receipts': {'2026-10': {'receipt': 'REC-000001', 'date': '2026-10-05'}},
              'last_payment': {'payment_month': '2026-10-01', 'receipt_number': 'REC-000001', 'amount': 2000},
            },
          ],
        },
      },
      'aliases': {'TMP-77': 'SA10001'},
      'changes_since': 'v1',
    };

Map<String, dynamic> payment(String month) => {
      'code': 'SA10001',
      'enrollment_id': 11,
      'amount': 2000,
      'payment_month': '$month-01',
      'payment_method': 'cash',
      'mark_method': 'qr_mobile',
      'local_uuid': OfflineService.uuid(),
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  final service = OfflineService.instance;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    dir = await Directory.systemTemp.createTemp('offline-test');
    await service.debugUse(dir: dir, pack: pack(), device: 'PH1');
  });

  tearDown(() async {
    await dir.delete(recursive: true);
  });

  test('finds a student in the copy by ID, any case, or by the temporary card', () {
    expect(service.find(' sa10001 ')?['student']['full_name'], 'Amal Silva');
    expect(service.find('tmp-77')?['student']['custom_id'], 'SA10001');
    expect(service.find('SA99999'), isNull);
  });

  test('a payment without internet gets PH1-000001, waits, and the month shows paid', () async {
    final answer = await service.savePayments([payment('2026-11')]);

    expect(answer['receipt']['rows'][0]['receipt_number'], 'PH1-000001');
    expect(answer['receipt']['rows'][0]['class_name'], 'Maths 10');
    expect(answer['receipt']['student']['custom_id'], 'SA10001');
    expect(service.pending.value, 1);

    final cls = service.find('SA10001')!['classes'][0] as Map;
    expect(cls['paid_months'], ['2026-10', '2026-11']);
    expect(cls['last_payment']['payment_month'], '2026-11-01');
    expect(cls['last_payment']['receipt_number'], 'PH1-000001');

    // the next one: the next number
    final next = await service.savePayments([payment('2026-12')]);
    expect(next['receipt']['rows'][0]['receipt_number'], 'PH1-000002');
    expect(service.pending.value, 2);
  });

  test('a month already paid is not taken again', () async {
    expect(
      () => service.savePayments([payment('2026-10')]),
      throwsA(isA<OfflineException>().having((e) => e.message, 'message', contains('already paid for Maths 10 (receipt REC-000001)'))),
    );
    expect(service.pending.value, 0);
  });

  test('a phone without a name cannot take offline payments', () async {
    await service.debugUse(dir: dir, pack: pack());
    expect(
      () => service.savePayments([payment('2026-11')]),
      throwsA(isA<OfflineException>().having((e) => e.message, 'message', contains('no name yet'))),
    );
  });

  test('a payment saved online is marked paid in the copy', () async {
    await service.markPaidOnline([payment('2026-11')], ['REC-000050']);

    final cls = service.find('SA10001')!['classes'][0] as Map;
    expect(cls['paid_months'], contains('2026-11'));
    expect(cls['last_payment']['receipt_number'], 'REC-000050');
  });

  test('network errors are told apart from server answers', () {
    expect(OfflineService.isNetworkError(const SocketException('x')), isTrue);
    expect(OfflineService.isNetworkError(Exception('Student not found')), isFalse);
  });
}
