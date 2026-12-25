import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexorait_education_app/core/offline/offline_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

String two(int n) => n.toString().padLeft(2, '0');
final DateTime fixedNow = DateTime(2026, 12, 7, 10, 0);

String today() {
  final d = fixedNow;
  return '${d.year}-${two(d.month)}-${two(d.day)}';
}

String hm(DateTime t) => '${two(t.hour)}:${two(t.minute)}:00';

Map<String, dynamic> schedule(int id, int feeId, DateTime start, DateTime end) => {
      'id': id,
      'student_class_id': 5,
      'class_category_fee_id': feeId,
      'class_date': today(),
      'start_time': hm(start),
      'end_time': hm(end),
      'hall': 'Hall A',
      'class': {'id': 5, 'class_name': 'Class $id', 'teacher': 'T', 'subject': 'S', 'grade': '10', 'category': 'Theory'},
    };

Map<String, dynamic> pack(List<Map<String, dynamic>> schedules) => {
      'meta': {'version': 'v1', 'students': 1},
      'students': {
        'SA10001': {
          'student': {'id': 7, 'custom_id': 'SA10001', 'initial_name': 'A. Silva', 'full_name': 'Amal Silva', 'grade': '10'},
          'classes': [
            {'enrollment_id': 11, 'fee_id': 21, 'class_name': 'Maths', 'final_fee': 2000, 'paid_months': <String>[]},
            {'enrollment_id': 12, 'fee_id': 22, 'class_name': 'Science', 'final_fee': 2000, 'paid_months': <String>[]},
          ],
        },
      },
      'aliases': <String, dynamic>{},
      'schedules': schedules,
      'attended': <String, dynamic>{},
      'changes_since': 'v1',
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  final service = OfflineService.instance;
  final now = fixedNow;

  setUp(() async {
    OfflineService.clock = () => fixedNow;
    SharedPreferences.setMockInitialValues({});
    dir = await Directory.systemTemp.createTemp('offline-att');
  });

  tearDown(() async {
    OfflineService.clock = DateTime.now;
    await dir.delete(recursive: true);
  });

  test('one open class: marked on the phone, then "already marked"', () async {
    await service.debugUse(dir: dir, pack: pack([schedule(1, 21, now.subtract(const Duration(minutes: 10)), now.add(const Duration(hours: 1)))]));

    final answer = await service.markAttendance(code: 'sa10001', markMethod: 'qr_mobile');
    expect(answer['requires_selection'], false);
    expect(answer['data']['schedule']['id'], 1);
    expect(answer['data']['enrollment']['id'], 11);
    expect(answer['data']['student']['custom_id'], 'SA10001');
    expect(service.pending.value, 1);

    expect(
      () => service.markAttendance(code: 'SA10001', markMethod: 'qr_mobile'),
      throwsA(isA<OfflineException>().having((e) => e.message, 'message', 'Attendance has already been marked.')),
    );
  });

  test('two open classes: asks which, then marks the chosen one', () async {
    final start = now.subtract(const Duration(minutes: 10));
    final end = now.add(const Duration(hours: 1));
    await service.debugUse(dir: dir, pack: pack([schedule(1, 21, start, end), schedule(2, 22, start, end)]));

    final ask = await service.markAttendance(code: 'SA10001', markMethod: 'qr_mobile');
    expect(ask['requires_selection'], true);
    expect((ask['data']['options'] as List).map((o) => o['class_schedule_id']), [1, 2]);
    expect(service.pending.value, 0);

    final done = await service.markAttendance(code: 'SA10001', markMethod: 'qr_mobile', classScheduleId: 2);
    expect(done['data']['schedule']['id'], 2);
    expect(done['data']['enrollment']['id'], 12);
    expect(service.pending.value, 1);

    // the other one is left: marked without asking
    final other = await service.markAttendance(code: 'SA10001', markMethod: 'qr_mobile');
    expect(other['data']['schedule']['id'], 1);
  });

  test('no class today, not open yet, and unknown cards get the server\'s messages', () async {
    await service.debugUse(dir: dir, pack: pack([]));
    expect(
      () => service.markAttendance(code: 'SA10001', markMethod: 'qr_mobile'),
      throwsA(isA<OfflineException>().having((e) => e.message, 'message', 'Student found. No classes are scheduled for today.')),
    );

    await service.debugUse(dir: dir, pack: pack([schedule(1, 21, now.add(const Duration(hours: 3)), now.add(const Duration(hours: 4)))]));
    expect(
      () => service.markAttendance(code: 'SA10001', markMethod: 'qr_mobile'),
      throwsA(isA<OfflineException>().having((e) => e.message, 'message', startsWith('Attendance opens at'))),
    );

    expect(
      () => service.markAttendance(code: 'SA99999', markMethod: 'qr_mobile'),
      throwsA(isA<OfflineException>().having((e) => e.message, 'message', contains('not in this phone\'s offline copy'))),
    );
  });
}
