import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../constants/api_constants.dart';
import '../storage/session_storage.dart';

part 'offline_register.dart';

/// No internet (or the server did not answer in time).
class OfflineException implements Exception {
  final String message;

  const OfflineException([this.message = 'No internet']);

  @override
  String toString() => message;
}

/// Offline payments in the app (the same as the web payment screen).
///
/// With internet: keeps a copy of every active student on this phone
/// (classes, fees, paid months; no phone numbers) and keeps it fresh.
/// Without internet: the payment screen reads the student from the copy,
/// and a payment is saved on the phone with a receipt number of this
/// phone (PH1-000045). When the internet is back the waiting payments
/// are sent by themselves.
class OfflineService {
  OfflineService._();

  static final OfflineService instance = OfflineService._();

  static const Duration _checkEvery = Duration(seconds: 10);

  /// The time (tests set a fixed one).
  @visibleForTesting
  static DateTime Function() clock = DateTime.now;
  static const Duration _requestTimeout = Duration(seconds: 6);

  /// null: not known yet, true: online, false: no internet.
  final ValueNotifier<bool?> online = ValueNotifier<bool?>(null);

  /// Payments taken without internet, not sent yet.
  final ValueNotifier<int> pending = ValueNotifier<int>(0);

  /// Offline payments the server could not save (the admin fixes them).
  final ValueNotifier<int> problems = ValueNotifier<int>(0);

  /// When the copy was last updated, the number of students in it, and
  /// this phone's name: shown on the offline status page.
  final ValueNotifier<OfflineInfo> info = ValueNotifier<OfflineInfo>(const OfflineInfo());

  Directory? _dir;
  Map<String, dynamic>? _pack; // {meta, students, aliases, changes_since, saved_at, user}
  final Map<int, String> _byEnrollment = {};
  Map<String, dynamic>? _device; // {code, claim}
  List<Map<String, dynamic>> _queue = [];
  // attendance marked without internet, not sent yet
  List<Map<String, dynamic>> _attendance = [];
  // students registered / added to classes without internet, not sent yet
  List<Map<String, dynamic>> _registrations = [];
  List<Map<String, dynamic>> _enrollments = [];
  int _counter = 0;
  Timer? _timer;
  bool _busy = false;
  bool _started = false;

  bool get isOffline => online.value == false;

  String? get deviceCode => _device?['code']?.toString();

  /* ------------------------------------------------------------------ */
  /* start                                                              */
  /* ------------------------------------------------------------------ */

  /// Load what is kept on the phone and start the check every 10 s.
  Future<void> start() async {
    if (_started) return;
    _started = true;

    try {
      final docs = await getApplicationDocumentsDirectory();
      _dir = Directory('${docs.path}/offline');
      if (!await _dir!.exists()) await _dir!.create(recursive: true);

      _pack = await _readJson('pack.json') as Map<String, dynamic>?;
      _device = await _readJson('device.json') as Map<String, dynamic>?;
      final queue = await _readJson('queue.json');
      _queue = queue is List ? queue.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList() : [];
      final attendance = await _readJson('attendance.json');
      _attendance = attendance is List ? attendance.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList() : [];
      _registrations = await _readList('register.json');
      _enrollments = await _readList('enroll.json');
      final counter = await _readJson('counter.json');
      _counter = counter is int ? counter : 0;

      // another cashier logged in on this phone: not their copy
      final user = await SessionStorage.getUser();
      if (_pack != null && user != null && _pack!['user'] != null && _pack!['user'] != user.id) {
        _pack = null;
        await _delete('pack.json');
      }
    } catch (e) {
      debugPrint('Offline: could not load the kept data: $e');
    }

    _index();
    _publish();

    unawaited(check());
    _timer = Timer.periodic(_checkEvery, (_) => check());
  }

  /// After logout: the copy is removed (the waiting payments are kept and
  /// sent after the next login).
  Future<void> clearCopy() async {
    _pack = null;
    _byEnrollment.clear();
    await _delete('pack.json');
    _publish();
  }

  /* ------------------------------------------------------------------ */
  /* files                                                              */
  /* ------------------------------------------------------------------ */

  Future<Object?> _readJson(String name) async {
    final file = File('${_dir!.path}/$name');
    if (!await file.exists()) return null;
    try {
      return jsonDecode(await file.readAsString());
    } catch (_) {
      return null;
    }
  }

  Future<List<Map<String, dynamic>>> _readList(String name) async {
    final list = await _readJson(name);
    return list is List ? list.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList() : [];
  }

  /// Written next to it, then swapped: never half a file.
  Future<void> _writeJson(String name, Object? value) async {
    if (_dir == null) return;
    final tmp = File('${_dir!.path}/$name.tmp');
    await tmp.writeAsString(jsonEncode(value), flush: true);
    await tmp.rename('${_dir!.path}/$name');
  }

  Future<void> _delete(String name) async {
    if (_dir == null) return;
    final file = File('${_dir!.path}/$name');
    if (await file.exists()) await file.delete();
  }

  /* ------------------------------------------------------------------ */
  /* requests                                                           */
  /* ------------------------------------------------------------------ */

  /// True when the error means "no internet" (not a server answer).
  static bool isNetworkError(Object e) {
    return e is SocketException ||
        e is TimeoutException ||
        e is HandshakeException ||
        e is http.ClientException ||
        e is OfflineException;
  }

  /// A request to the server, or null without internet (known offline:
  /// at once; else when the request fails or is slower than [timeout]).
  /// The caller then answers from the offline copy.
  Future<T?> tryOnline<T>(Future<T> Function() request, {Duration timeout = const Duration(seconds: 6)}) async {
    if (isOffline) return null;
    try {
      final result = await request().timeout(timeout);
      setOnline(true);
      return result;
    } catch (e) {
      if (!isNetworkError(e)) rethrow;
      setOnline(false);
      return null;
    }
  }

  void setOnline(bool value) {
    if (online.value != value) {
      online.value = value;
      if (value) unawaited(check());
    }
  }

  Future<Map<String, String>> _headers() async {
    final token = await SessionStorage.getToken();
    return ApiConstants.headers(token: token);
  }

  Future<http.Response> _get(String path, {Duration? timeout}) async {
    final response = await http
        .get(Uri.parse('${ApiConstants.apiUrl}$path'), headers: await _headers())
        .timeout(timeout ?? _requestTimeout);
    setOnline(true);
    return response;
  }

  Future<http.Response> _post(String path, Object body, {Duration? timeout}) async {
    final response = await http
        .post(Uri.parse('${ApiConstants.apiUrl}$path'), headers: await _headers(), body: jsonEncode(body))
        .timeout(timeout ?? _requestTimeout);
    setOnline(true);
    return response;
  }

  /* ------------------------------------------------------------------ */
  /* the check every 10 s                                               */
  /* ------------------------------------------------------------------ */

  /// Internet? Then: send the waiting payments, then bring the copy up
  /// to date (the whole copy when the server has a newer one).
  Future<void> check() async {
    if (_busy) return;
    final token = await SessionStorage.getToken();
    if (token == null || token.isEmpty) return;

    _busy = true;
    try {
      final response = await _get('/offline/status', timeout: const Duration(seconds: 5));
      if (response.statusCode == 401) return; // logged out
      if (response.statusCode != 200) return;

      final status = jsonDecode(response.body) as Map<String, dynamic>;
      problems.value = int.tryParse(status['open_problems']?.toString() ?? '') ?? 0;

      // in order: students, their classes, then payments and attendance
      await syncRegistrations();
      await syncEnrollments();
      await sync();
      await syncAttendance();

      final version = status['pack_version']?.toString();
      if (_pack == null || (_pack!['meta'] is Map && _pack!['meta']['version']?.toString() != version)) {
        await _downloadPack();
      } else {
        await _applyChanges();
      }
    } catch (e) {
      if (isNetworkError(e)) {
        setOnline(false);
      } else {
        debugPrint('Offline check: $e');
      }
    } finally {
      _busy = false;
      _publish();
    }
  }

  Future<void> _downloadPack() async {
    final response = await _get('/offline/pack', timeout: const Duration(seconds: 60));
    if (response.statusCode != 200) return;

    final json = jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
    final user = await SessionStorage.getUser();

    _pack = {
      'meta': json['meta'],
      'students': json['students'] is Map ? json['students'] : <String, dynamic>{},
      'aliases': json['aliases'] is Map ? json['aliases'] : <String, dynamic>{},
      // attendance: the classes of today and tomorrow, and who is marked
      'schedules': json['schedules'] is List ? json['schedules'] : <dynamic>[],
      'attended': json['attended'] is Map ? json['attended'] : <String, dynamic>{},
      // registration: grades, admissions, classes of each grade, free cards
      'register': json['register'] is Map ? json['register'] : <String, dynamic>{},
      'changes_since': json['meta']?['version'],
      'user': user?.id,
    };
    // students and classes added on this phone, not sent yet, stay in it
    _reapplyLocalRegistrations();
    _index();
    // payments of this phone that are not sent yet stay "paid" in the copy
    for (final item in _queue) {
      _markItemPaid(item);
    }
    await _save();
    await _applyChanges();
  }

  /// Payments made since the copy was built (any computer or phone).
  Future<void> _applyChanges() async {
    if (_pack == null) return;
    final since = Uri.encodeQueryComponent(_pack!['changes_since']?.toString() ?? '');
    final response = await _get('/offline/changes?since=$since');
    if (response.statusCode != 200) return;

    final json = jsonDecode(response.body) as Map<String, dynamic>;
    final data = json['data'] is Map ? json['data'] as Map : const {};

    for (final p in (data['paid'] as List? ?? const [])) {
      if (p is! Map) continue;
      final cls = _classOf(int.tryParse(p['enrollment_id'].toString()) ?? 0);
      if (cls != null) _addPaid(cls, p['month'].toString(), p['receipt']?.toString() ?? '', p['date']?.toString() ?? '');
    }
    for (final p in (data['deleted'] as List? ?? const [])) {
      if (p is! Map) continue;
      final cls = _classOf(int.tryParse(p['enrollment_id'].toString()) ?? 0);
      if (cls != null) _removePaid(cls, p['month'].toString());
    }
    if (data['schedules'] is List) _pack!['schedules'] = data['schedules'];
    for (final qr in (data['cards_used'] as List? ?? const [])) {
      _useCard(qr.toString());
    }
    for (final a in (data['attended'] as List? ?? const [])) {
      if (a is Map) _addAttended(int.tryParse(a['student_id'].toString()) ?? 0, int.tryParse(a['class_schedule_id'].toString()) ?? 0);
    }

    _pack!['changes_since'] = json['server_time'];
    await _save();
  }

  Future<void> _save() async {
    if (_pack == null) return;
    _pack!['saved_at'] = DateTime.now().toIso8601String();
    await _writeJson('pack.json', _pack);
  }

  /* ------------------------------------------------------------------ */
  /* the copy                                                           */
  /* ------------------------------------------------------------------ */

  void _index() {
    _byEnrollment.clear();
    final students = _pack?['students'];
    if (students is! Map) return;
    students.forEach((key, value) {
      if (value is! Map) return;
      for (final c in (value['classes'] as List? ?? const [])) {
        if (c is Map) {
          final id = int.tryParse(c['enrollment_id'].toString());
          if (id != null) _byEnrollment[id] = key.toString();
        }
      }
    });
  }

  Map? _classOf(int enrollmentId) {
    final key = _byEnrollment[enrollmentId];
    final student = key == null ? null : (_pack?['students'] as Map?)?[key];
    if (student is! Map) return null;
    for (final c in (student['classes'] as List? ?? const [])) {
      if (c is Map && int.tryParse(c['enrollment_id'].toString()) == enrollmentId) return c;
    }
    return null;
  }

  static const List<String> _monthNames = [
    'January', 'February', 'March', 'April', 'May', 'June',
    'July', 'August', 'September', 'October', 'November', 'December',
  ];

  /// month "2026-12": paid (paid months, receipts, and the last payment
  /// the payment screen goes by).
  void _addPaid(Map cls, String month, String receipt, String date, {double? amount, String? method}) {
    month = month.length >= 7 ? month.substring(0, 7) : month;

    final paid = (cls['paid_months'] is List) ? List<String>.from(cls['paid_months']) : <String>[];
    if (!paid.contains(month)) paid.add(month);
    paid.sort();
    cls['paid_months'] = paid;

    final receipts = cls['paid_receipts'] is Map ? Map<String, dynamic>.from(cls['paid_receipts']) : <String, dynamic>{};
    receipts[month] = {'receipt': receipt, 'date': date};
    cls['paid_receipts'] = receipts;

    final last = cls['last_payment'];
    final lastMonth = last is Map ? (last['payment_month']?.toString() ?? '') : '';
    if (lastMonth.isEmpty || lastMonth.substring(0, 7).compareTo(month) <= 0) {
      final m = int.tryParse(month.substring(5, 7)) ?? 1;
      cls['last_payment'] = {
        'id': 0,
        'receipt_number': receipt,
        'amount': amount ?? (last is Map ? last['amount'] : 0),
        'payment_month': '$month-01',
        'payment_month_name': '${_monthNames[(m - 1).clamp(0, 11)]} ${month.substring(0, 4)}',
        'paid_at': date,
        'payment_method': method ?? 'cash',
      };
    }
  }

  void _removePaid(Map cls, String month) {
    month = month.length >= 7 ? month.substring(0, 7) : month;
    if (cls['paid_months'] is List) {
      cls['paid_months'] = List<String>.from(cls['paid_months'])..remove(month);
    }
    if (cls['paid_receipts'] is Map) {
      (cls['paid_receipts'] as Map).remove(month);
    }
  }

  /// The student as the payment screen reads it online (`data` of
  /// /new-payment/read), from the copy. null: not in the copy.
  Map<String, dynamic>? find(String code) {
    final students = _pack?['students'];
    if (students is! Map) return null;
    var key = code.trim().toUpperCase();
    if (!students.containsKey(key)) {
      final alias = (_pack?['aliases'] as Map?)?[key];
      if (alias != null) key = alias.toString();
    }
    final data = students[key];
    if (data is! Map) return null;
    return jsonDecode(jsonEncode(data)) as Map<String, dynamic>;
  }

  /* ------------------------------------------------------------------ */
  /* payments                                                           */
  /* ------------------------------------------------------------------ */

  static String uuid() {
    final r = Random.secure();
    final b = List<int>.generate(16, (_) => r.nextInt(256));
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
    return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}';
  }

  String _today() {
    final d = clock();
    return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  /// A payment saved online: shown paid in the copy at once.
  Future<void> markPaidOnline(List<Map<String, dynamic>> payments, List<String> receipts) async {
    if (_pack == null) return;
    for (var i = 0; i < payments.length; i++) {
      final p = payments[i];
      final cls = _classOf(int.tryParse(p['enrollment_id'].toString()) ?? 0);
      if (cls != null) {
        _addPaid(cls, p['payment_month'].toString(), i < receipts.length ? receipts[i] : '', _today(),
            amount: double.tryParse(p['amount'].toString()), method: p['payment_method']?.toString());
      }
    }
    await _save();
    _publish();
  }

  void _markItemPaid(Map<String, dynamic> item) {
    for (final p in (item['payments'] as List? ?? const [])) {
      if (p is! Map) continue;
      final cls = _classOf(int.tryParse(p['enrollment_id'].toString()) ?? 0);
      if (cls != null) {
        _addPaid(cls, p['payment_month'].toString(), p['offline_receipt_no']?.toString() ?? '', item['paid_at']?.toString().substring(0, 10) ?? _today(),
            amount: double.tryParse(p['amount'].toString()), method: p['payment_method']?.toString());
      }
    }
  }

  /// Save payments on this phone (no internet). Each gets this phone's
  /// receipt number (PH1-000045); the months are marked paid in the copy;
  /// the answer is built like the server's (`data` of /new-payment/bulk-pay)
  /// so the receipt prints as usual.
  ///
  /// [payments]: the bulk-pay rows, each with its local_uuid.
  Future<Map<String, dynamic>> savePayments(List<Map<String, dynamic>> payments) async {
    if (_device == null) {
      throw const OfflineException(
        'This phone has no name yet, so it cannot take payments without internet. '
        'When the internet is back, open Menu > "Offline mode" and give it a name, for example PH1.',
      );
    }

    // a month already paid (in the copy, or taken on this phone): refused
    for (final p in payments) {
      final cls = _classOf(int.tryParse(p['enrollment_id'].toString()) ?? 0);
      final month = p['payment_month'].toString().substring(0, 7);
      if (cls != null && (cls['paid_months'] as List? ?? const []).contains(month)) {
        final r = (cls['paid_receipts'] as Map?)?[month];
        throw OfflineException(
          '$month is already paid for ${cls['class_name'] ?? 'this class'}'
          '${r is Map && (r['receipt'] ?? '') != '' ? ' (receipt ${r['receipt']})' : ''}. It is not paid again.',
        );
      }
    }

    // a class added offline has no enrollment id yet: the server finds it
    // by the class and category
    for (final p in payments) {
      final cls = _classOf(int.tryParse(p['enrollment_id'].toString()) ?? 0);
      if (cls != null && (int.tryParse(p['enrollment_id'].toString()) ?? 0) <= 0) {
        p['student_class_id'] = cls['student_class_id'];
        p['class_category_fee_id'] = cls['fee_id'];
      }
    }

    final now = DateTime.now();
    final rows = <Map<String, dynamic>>[];
    final saved = <Map<String, dynamic>>[];
    String? code;
    double total = 0;

    for (final p in payments) {
      _counter += 1;
      final no = '${_device!['code']}-${_counter.toString().padLeft(6, '0')}';
      p['offline_receipt_no'] = no;
      code ??= p['code']?.toString();

      final cls = _classOf(int.tryParse(p['enrollment_id'].toString()) ?? 0) ?? const {};
      final amount = double.tryParse(p['amount'].toString()) ?? 0;
      total += amount;
      final option = cls['fee_option'];

      rows.add({
        'class_name': cls['class_name'] ?? '',
        'grade': cls['grade'] ?? '',
        'teacher': cls['teacher_initials'] ?? '',
        'category': cls['category_name'] ?? '',
        'fee_option': option is Map ? (option['label'] ?? option['name'] ?? '') : '',
        'class_fee': amount,
        'receipt_number': no,
      });
      saved.add({
        'id': 0,
        'receipt_number': no,
        'payment_month': p['payment_month'],
        'payment_method': p['payment_method'] ?? 'cash',
        'status': 'offline',
        'amount': amount,
        'discount_amount': 0,
        'paid_at': now.toIso8601String(),
      });
    }
    await _writeJson('counter.json', _counter);

    final user = await SessionStorage.getUser();
    final item = {
      'id': uuid(),
      'device': _device!['code'],
      'paid_at': now.toIso8601String(),
      'user_id': user?.id,
      'payments': payments,
    };
    _queue.add(item);
    await _writeJson('queue.json', _queue);

    _markItemPaid(item);
    await _save();
    _publish();

    final student = code == null ? null : find(code)?['student'];
    return {
      'payments': saved,
      'count': saved.length,
      'total_paid': total,
      'total_payable': total,
      'paid_at': now.toIso8601String(),
      'receipt': {
        'student': {
          'student_id': student is Map ? student['id'] : 0,
          'custom_id': student is Map ? student['custom_id'] : code,
          'initial_name': student is Map ? student['initial_name'] : '',
          'full_name': student is Map ? student['full_name'] : '',
        },
        'rows': rows,
        'payment_method': payments.isNotEmpty ? (payments.first['payment_method'] ?? 'cash') : 'cash',
        'payment_count': rows.length,
        'summary': {'total_class_fee': total},
      },
    };
  }

  /// Send the waiting payments. Per payment the server answers synced
  /// (saved), conflict (kept for the admin) or retry (sent again later).
  Future<void> sync() async {
    if (_queue.isEmpty) return;

    // a payment of a student or class added on this phone waits until they
    // are on the server
    final waiting = {
      ..._registrations.map((r) => r['card_qr_code'].toString()),
      ..._enrollments.map((e) => e['code'].toString()),
    };
    final ready = _queue.where((item) => !(item['payments'] as List).any((p) => waiting.contains((p as Map)['code'].toString()))).toList();

    for (var i = 0; i < ready.length; i += 20) {
      final batch = ready.sublist(i, min(i + 20, ready.length));
      final response = await _post('/offline/sync', {'items': batch}, timeout: const Duration(seconds: 30));
      if (response.statusCode != 200) {
        debugPrint('Offline sync: ${response.statusCode} ${response.body}');
        return;
      }

      final results = (jsonDecode(response.body) as Map<String, dynamic>)['results'];
      if (results is! Map) return;

      for (final item in batch) {
        final left = (item['payments'] as List).where((p) {
          final res = results[(p as Map)['local_uuid']];
          return res is! Map || res['status'] == 'retry';
        }).toList();
        item['payments'] = left;
      }
    }

    _queue.removeWhere((item) => (item['payments'] as List).isEmpty);
    await _writeJson('queue.json', _queue);
    _publish();
  }

  /* ------------------------------------------------------------------ */
  /* attendance                                                         */
  /* ------------------------------------------------------------------ */

  void _addAttended(int studentId, int scheduleId) {
    if (_pack == null || studentId == 0 || scheduleId == 0) return;
    final attended = _pack!['attended'] is Map ? Map<String, dynamic>.from(_pack!['attended']) : <String, dynamic>{};
    final list = attended['$studentId'] is List ? List<dynamic>.from(attended['$studentId']) : <dynamic>[];
    if (!list.map((e) => e.toString()).contains('$scheduleId')) list.add(scheduleId);
    attended['$studentId'] = list;
    _pack!['attended'] = attended;
  }

  bool _isMarked(int studentId, int scheduleId) {
    final list = (_pack?['attended'] as Map?)?['$studentId'];
    return list is List && list.map((e) => e.toString()).contains('$scheduleId');
  }

  static String _hhmm(DateTime t) {
    final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
    return '${h.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')} ${t.hour < 12 ? 'AM' : 'PM'}';
  }

  static DateTime? _at(String date, String time) {
    final parts = time.split(':');
    final day = DateTime.tryParse(date);
    if (day == null || parts.length < 2) return null;
    return DateTime(day.year, day.month, day.day, int.tryParse(parts[0]) ?? 0, int.tryParse(parts[1]) ?? 0);
  }

  /// Mark attendance on this phone (no internet), as the server does:
  /// a class is open from one hour before it starts until it ends; one
  /// open class not marked: marked; more than one: the answer asks which
  /// (requires_selection, like the server). Returns the server's answer
  /// shape (/new-attendance/scan). Throws OfflineException with the
  /// message to show.
  Future<Map<String, dynamic>> markAttendance({
    required String code,
    required String markMethod,
    int? classScheduleId,
  }) async {
    final data = find(code);
    if (data == null) {
      throw OfflineException(
        'No internet, and student ${code.trim()} is not in this phone\'s offline copy. '
        'Check the card, or mark the attendance when the internet is back.',
      );
    }

    final student = Map<String, dynamic>.from(data['student'] as Map);
    final studentId = int.tryParse(student['id'].toString()) ?? 0;
    final classes = (data['classes'] as List? ?? const []).whereType<Map>().toList();
    final feeIds = {for (final c in classes) c['fee_id'].toString(): c};

    final now = clock();
    final today = _today();
    final schedules = (_pack?['schedules'] as List? ?? const [])
        .whereType<Map>()
        .where((s) => s['class_date'].toString() == today && feeIds.containsKey(s['class_category_fee_id'].toString()))
        .toList();

    if (classes.isEmpty) {
      throw const OfflineException('This student is not enrolled in any active classes.');
    }
    if (schedules.isEmpty) {
      throw const OfflineException('Student found. No classes are scheduled for today.');
    }

    final open = <Map>[];
    DateTime? nextOpen;
    for (final sch in schedules) {
      final start = _at(today, sch['start_time'].toString());
      final end = _at(today, sch['end_time'].toString());
      if (start == null || end == null) continue;
      final opens = start.subtract(const Duration(hours: 1));
      if (!now.isBefore(opens) && !now.isAfter(end)) {
        open.add(sch);
      } else if (opens.isAfter(now) && (nextOpen == null || opens.isBefore(nextOpen))) {
        nextOpen = opens;
      }
    }

    if (open.isEmpty) {
      throw OfflineException(nextOpen != null
          ? 'Attendance opens at ${_hhmm(nextOpen)}.'
          : 'All scheduled classes for today have finished.');
    }

    bool marked(Map sch) => _isMarked(studentId, int.tryParse(sch['id'].toString()) ?? 0);

    Map? chosen;
    if (classScheduleId != null) {
      chosen = open.where((sch) => sch['id'].toString() == '$classScheduleId').firstOrNull;
      if (chosen == null) throw const OfflineException('The selected class is not open for attendance now.');
      if (marked(chosen)) throw const OfflineException('Attendance has already been marked.');
    } else {
      final unmarked = open.where((sch) => !marked(sch)).toList();
      if (unmarked.isEmpty) throw const OfflineException('Attendance has already been marked.');
      if (unmarked.length > 1) {
        return {
          'success': true,
          'requires_selection': true,
          'message': 'This student has more than one class right now. Select the class.',
          'data': {
            'student': _studentPayload(student),
            'options': open
                .map((sch) => {
                      ...Map<String, dynamic>.from(sch),
                      'class_schedule_id': sch['id'],
                      'already_marked': marked(sch),
                    })
                .toList(),
          },
        };
      }
      chosen = unmarked.first;
    }

    final scheduleId = int.tryParse(chosen['id'].toString()) ?? 0;
    final cls = feeIds[chosen['class_category_fee_id'].toString()]!;
    final user = await SessionStorage.getUser();

    _attendance.add({
      'local_uuid': uuid(),
      'code': student['custom_id'] ?? code.trim(),
      'class_schedule_id': scheduleId,
      'attended_at': now.toIso8601String(),
      'mark_method': markMethod,
      'user_id': user?.id,
      'device': deviceCode,
    });
    await _writeJson('attendance.json', _attendance);
    _addAttended(studentId, scheduleId);
    await _save();
    _publish();

    final month = today.substring(0, 7);
    final paid = (cls['paid_months'] as List? ?? const []).map((e) => e.toString()).contains(month);
    final last = cls['last_payment'];
    final receipt = (cls['paid_receipts'] as Map?)?[month];

    return {
      'success': true,
      'requires_selection': false,
      'message': 'No internet: attendance saved on this phone. It is sent when the internet is back.',
      'data': {
        'student': _studentPayload(student),
        'schedule': Map<String, dynamic>.from(chosen),
        'enrollment': {
          'id': cls['enrollment_id'],
          'student_class_id': chosen['student_class_id'],
          'class_category_fee_id': chosen['class_category_fee_id'],
          'final_fee': cls['final_fee'],
          'is_free_card': cls['is_free_card'] ?? false,
        },
        'last_payment': last is Map
            ? {
                'payment_id': last['id'],
                'amount': last['amount'],
                'payment_month': last['payment_month'],
                'payment_method': last['payment_method'],
                'receipt_number': last['receipt_number'],
                'paid_at': last['paid_at'],
                'status': 'completed',
              }
            : null,
        'current_month_payment': {
          'month': month,
          'month_label': '${_monthNames[(int.parse(month.substring(5, 7)) - 1).clamp(0, 11)]} ${month.substring(0, 4)}',
          'is_paid': paid,
          'is_free_card': cls['is_free_card'] ?? false,
          'receipt_number': receipt is Map ? receipt['receipt'] : null,
          'paid_at': receipt is Map ? receipt['date'] : null,
        },
        'attendance': {
          'month': month,
          'total_count': 0,
          'present_count': 0,
          'absent_count': 0,
          'attendance_percentage': 0,
          'id': 0,
          'status': 'present',
          'marked_at': now.toIso8601String().replaceFirst('T', ' ').substring(0, 19),
          'mark_method': markMethod,
          'already_marked': false,
        },
        'tute': {'month': month, 'is_issued': false, 'issued_at': null, 'note': 'Not known without internet'},
      },
    };
  }

  Map<String, dynamic> _studentPayload(Map<String, dynamic> student) => {
        'id': student['id'],
        'student_code': student['custom_id'],
        'custom_id': student['custom_id'],
        'initial_name': student['initial_name'],
        'full_name': student['full_name'],
        'guardian_mobile': '',
        'img_url': student['image_url'],
        'grade': student['grade'] is Map ? student['grade'] : {'id': 0, 'grade_name': student['grade']?.toString() ?? ''},
      };

  /// Send the attendance marked without internet.
  Future<void> syncAttendance() async {
    if (_attendance.isEmpty) return;

    for (var i = 0; i < _attendance.length; i += 100) {
      final batch = _attendance.sublist(i, min(i + 100, _attendance.length));
      final response = await _post('/offline/attendance', {'items': batch}, timeout: const Duration(seconds: 30));
      if (response.statusCode != 200) {
        debugPrint('Offline attendance sync: ${response.statusCode} ${response.body}');
        return;
      }
      final results = (jsonDecode(response.body) as Map<String, dynamic>)['results'];
      if (results is! Map) return;
      for (final item in batch) {
        final res = results[item['local_uuid']];
        item['_done'] = res is Map && res['status'] != 'retry';
      }
    }

    _attendance.removeWhere((item) => item['_done'] == true);
    await _writeJson('attendance.json', _attendance);
    _publish();
  }

  /* ------------------------------------------------------------------ */
  /* this phone's name (PH1)                                            */
  /* ------------------------------------------------------------------ */

  /// A name another phone or computer has is refused (receipt numbers
  /// never clash).
  Future<String> registerDevice(String code) async {
    final claim = _device?['claim']?.toString() ?? '${uuid()}${uuid()}'.replaceAll('-', '').substring(0, 48);

    final http.Response response;
    try {
      response = await _post('/offline/device', {'code': code, 'claim': claim});
    } catch (e) {
      if (isNetworkError(e)) {
        setOnline(false);
        throw const OfflineException('No internet: connect to the internet to save the name.');
      }
      rethrow;
    }

    final json = jsonDecode(response.body);
    if (response.statusCode != 200 || json is! Map || json['status'] != 'success') {
      final errors = json is Map && json['errors'] is Map
          ? (json['errors'] as Map).values.expand((v) => v is List ? v : [v]).join(' ')
          : '';
      throw OfflineException(errors.isNotEmpty ? errors : (json is Map ? json['message']?.toString() ?? 'The name was not saved.' : 'The name was not saved.'));
    }

    _device = {'code': json['code'], 'claim': claim};
    await _writeJson('device.json', _device);
    _publish();
    return json['code'].toString();
  }

  /* ------------------------------------------------------------------ */

  /// What is waiting to be sent, in the order it goes: for the offline
  /// page. {type, title, subtitle, at}
  List<Map<String, String>> pendingItems() {
    String time(Object? iso) {
      final d = DateTime.tryParse(iso?.toString() ?? '');
      if (d == null) return '';
      return '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')} '
          '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
    }

    String className(Object? enrollmentId, Object? feeId) {
      final cls = _classOf(int.tryParse(enrollmentId.toString()) ?? 0);
      return cls?['class_name']?.toString() ?? '';
    }

    return [
      for (final r in _registrations)
        {
          'type': 'Registration',
          'title': '${r['card_qr_code']} · ${r['initial_name']}',
          'subtitle': r['admission_receipt_no'] != null ? 'Admission ${r['admission_receipt_no']}' : 'No admission fee',
          'at': time(r['registered_at']),
        },
      for (final e in _enrollments)
        {
          'type': 'Add to class',
          'title': '${e['code']} · ${className(e['_enrollment_id'], e['class_category_fee_id'])}',
          'subtitle': e['is_free_card'] == true ? 'Free card' : '',
          'at': time(e['enrolled_at']),
        },
      for (final item in _queue)
        for (final p in (item['payments'] as List? ?? const []).whereType<Map>())
          {
            'type': 'Payment',
            'title': '${p['code']} · ${className(p['enrollment_id'], null)} · ${p['payment_month'].toString().substring(0, 7)}',
            'subtitle': '${p['offline_receipt_no'] ?? ''} · Rs. ${p['amount']}',
            'at': time(item['paid_at']),
          },
      for (final a in _attendance)
        {
          'type': 'Attendance',
          'title': '${a['code']}',
          'subtitle': _scheduleName(a['class_schedule_id']),
          'at': time(a['attended_at']),
        },
    ];
  }

  String _scheduleName(Object? id) {
    for (final s in (_pack?['schedules'] as List? ?? const [])) {
      if (s is Map && s['id'].toString() == id.toString()) {
        final cls = s['class'];
        return cls is Map ? (cls['class_name']?.toString() ?? '') : '';
      }
    }
    return '';
  }

  void _publish() {
    pending.value = _queue.fold<int>(0, (n, item) => n + ((item['payments'] as List?)?.length ?? 0)) +
        _attendance.length +
        _registrations.length +
        _enrollments.length;
    final meta = _pack?['meta'];
    info.value = OfflineInfo(
      savedAt: DateTime.tryParse(_pack?['saved_at']?.toString() ?? ''),
      students: meta is Map ? int.tryParse(meta['students'].toString()) ?? 0 : 0,
      device: deviceCode,
    );
  }

  @visibleForTesting
  void debugReset() {
    _timer?.cancel();
    _started = false;
  }

  /// Tests: a copy and a phone name without the server.
  @visibleForTesting
  Future<void> debugUse({required Directory dir, Map<String, dynamic>? pack, String? device}) async {
    _dir = dir;
    _pack = pack;
    _device = device == null ? null : {'code': device, 'claim': 'test'};
    _queue = [];
    _attendance = [];
    _registrations = [];
    _enrollments = [];
    _counter = 0;
    _index();
    _publish();
  }
}

class OfflineInfo {
  final DateTime? savedAt;
  final int students;
  final String? device;

  const OfflineInfo({this.savedAt, this.students = 0, this.device});
}
