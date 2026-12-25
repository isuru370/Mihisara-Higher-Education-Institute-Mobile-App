import 'package:flutter_test/flutter_test.dart';
import 'package:nexorait_education_app/core/errors/error_message.dart';
import 'package:nexorait_education_app/core/offline/offline_service.dart';

void main() {
  test('server and database errors read plainly', () {
    expect(friendlyError(Exception('SQLSTATE[23000]: Integrity constraint violation: 1062 Duplicate entry')),
        'Server problem. Try again; if it happens again, tell the admin.');
    expect(friendlyError(Exception('Exception: <!DOCTYPE html><html>')),
        startsWith('The server gave an answer the app could not read.'));
    expect(friendlyError(Exception('Unauthenticated.')), 'You are logged out. Log in again.');
    expect(friendlyError(Exception('Too Many Attempts.')), 'Too many tries. Wait a minute and try again.');
  });

  test('normal messages stay, prefixes go, offline messages are kept', () {
    expect(friendlyError(Exception('Exception: Unexpected error: Student not found')), 'Student not found');
    expect(friendlyError(const OfflineException('No internet: saved on this phone.')), 'No internet: saved on this phone.');
  });
}
