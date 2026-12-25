import 'dart:async';

import '../network/api_http.dart' as http;
import '../offline/offline_service.dart';
import 'app_exceptions.dart';

/// Turns any caught error into a short message that can be shown to staff.
///
/// Datasources often throw `Exception('...')` and re-wrap it
/// (`Exception('Unexpected error: $e')`), so `e.toString()` gave texts like
/// "Exception: Unexpected error: Exception: Student not found". This removes
/// those prefixes and replaces low-level network errors with plain wording.
String friendlyError(Object error) {
  if (error is AppException) {
    return _clean(error.message);
  }

  // offline messages are already written for staff
  if (error is OfflineException) {
    return error.message;
  }

  if (error is TimeoutException) {
    return http.timeoutMessage;
  }

  if (error is http.ClientException) {
    return error.message == http.timeoutMessage
        ? http.timeoutMessage
        : 'Cannot reach the server. Check the internet connection and try again.';
  }

  return _clean(error.toString());
}

final RegExp _prefixes = RegExp(
  r'^(\s*(Exception|Unexpected error|Network error|Error|ClientException)\s*:\s*)+',
  caseSensitive: false,
);

String _clean(String message) {
  var text = message.trim();

  // Strip repeated "Exception: Unexpected error: Exception: " style prefixes.
  var previous = '';
  while (previous != text) {
    previous = text;
    text = text.replaceFirst(_prefixes, '').trim();
  }

  final lower = text.toLowerCase();

  if (lower.contains('socketexception') ||
      lower.contains('failed host lookup') ||
      lower.contains('connection refused') ||
      lower.contains('connection reset') ||
      lower.contains('network is unreachable')) {
    return 'Cannot reach the server. Check the internet connection and try again.';
  }

  if (lower.contains('formatexception') || lower.contains('unexpected character') || lower.contains('<!doctype html')) {
    return 'The server gave an answer the app could not read. Try again; if it happens again, tell the admin.';
  }

  // a database / server error: not something staff can fix
  if (lower.contains('sqlstate') ||
      lower.contains('integrity constraint') ||
      lower == 'server error' ||
      lower.contains('internal server error') ||
      lower.contains('stack trace') ||
      lower.contains('call to a member function')) {
    return 'Server problem. Try again; if it happens again, tell the admin.';
  }

  if (lower == 'unauthenticated.' || lower == 'unauthorized' || lower.contains('unauthenticated')) {
    return 'You are logged out. Log in again.';
  }

  if (lower.contains('too many attempts')) {
    return 'Too many tries. Wait a minute and try again.';
  }

  if (text.isEmpty) {
    return 'Something went wrong. Please try again.';
  }

  return text;
}
