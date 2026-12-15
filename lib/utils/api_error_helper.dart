import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

/// Classifies API/network errors into connectivity failures vs general API
/// failures and prevents raw exceptions (`ClientException`, `SocketException`,
/// stack traces, SQL errors, or bare HTTP codes) from leaking to the UI.
enum ApiErrorKind {
  offline,
  apiError,
}

class ApiErrorHelper {
  ApiErrorHelper._();

  static const String internetUnavailableTitle =
      'Internet Connection Not Available';
  static const String internetUnavailableMessage =
      'Something Went Wrong. Check your Internet Connectivity and try again.';

  static const String somethingWentWrongTitle = 'Something Went Wrong';
  static const String somethingWentWrongMessage =
      'Unable to complete your request right now. Please try again.';

  static const List<String> _offlineKeywords = [
    'socketexception',
    'failed host lookup',
    'connection refused',
    'network is unreachable',
    'connection reset',
    'connection timed out',
    'request timed out',
    'timed out',
    'timeout',
    'connection closed before full header',
    'software caused connection abort',
    'no route to host',
    'errno = 11001',
    'errno = 101',
    'errno = 111',
    'econnrefused',
    'econnreset',
    'econnaborted',
    'etimedout',
    'enotfound',
    'ehostunreach',
    'enetunreach',
    'clientexception',
    'xmlhttprequest',
    'failed to fetch',
    'internet connection not available',
    'internet connection is unavailable',
    'no internet connection',
    'check your internet connectivity',
    'check your internet connection',
    'check your network connection',
    'check your connection',
  ];

  static const List<String> _technicalKeywords = [
    'clientexception',
    'socketexception',
    'timeoutexception',
    'handshakeexception',
    'formatexception',
    'httpexception',
    'xmlhttprequest',
    'failed host lookup',
    'connection refused',
    'network is unreachable',
    'error connecting to server',
    'failed to save to server',
    'saved locally in sqlite, but failed',
    'error updating floor plan:',
    'error saving',
    'network error:',
    'errno =',
    'os error:',
    'stack trace',
    'sqlstate',
    'sqlmessage',
    'sequelize',
    'syntaxerror',
    'typeerror',
    'exception:',
  ];

  static final RegExp _mysqlErrorCodePattern = RegExp(r'\bER_[A-Z0-9_]+');

  static bool _containsAny(String text, List<String> needles) {
    final lower = text.toLowerCase();
    for (final needle in needles) {
      if (lower.contains(needle)) return true;
    }
    return false;
  }

  /// Returns true when [error] indicates the device is offline or cannot reach
  /// the server (SocketException, TimeoutException, DNS failure, ClientException, etc.).
  static bool isOfflineException(Object error) {
    if (error is SocketException ||
        error is TimeoutException ||
        error is HandshakeException ||
        error is http.ClientException) {
      return true;
    }
    return _containsAny(error.toString(), _offlineKeywords);
  }

  /// Returns true when [message] contains offline/connectivity failure cues.
  static bool isOfflineMessage(String? message) {
    if (message == null || message.trim().isEmpty) return false;
    return _containsAny(message, _offlineKeywords);
  }

  /// Returns true when [message] contains raw exception or technical details
  /// that should never be displayed directly to end users.
  static bool isTechnicalErrorMessage(String? message) {
    if (message == null) return false;
    final trimmed = message.trim();
    if (trimmed.isEmpty) return false;
    if (_containsAny(trimmed, _technicalKeywords)) return true;
    if (_mysqlErrorCodePattern.hasMatch(trimmed)) return true;
    if (RegExp(r'^HTTP\s+\d{3}$', caseSensitive: false).hasMatch(trimmed)) {
      return true;
    }
    if (RegExp(r'^Server returned HTTP\s+\d{3}', caseSensitive: false)
        .hasMatch(trimmed)) {
      return true;
    }
    return false;
  }

  /// Classifies a service result map into [ApiErrorKind.offline] or
  /// [ApiErrorKind.apiError].
  static ApiErrorKind classifyResult(Map<String, dynamic> result) {
    if (result['offline'] == true || result['errorType'] == 'offline') {
      return ApiErrorKind.offline;
    }
    if (isOfflineMessage(result['message']?.toString())) {
      return ApiErrorKind.offline;
    }
    return ApiErrorKind.apiError;
  }

  /// Converts a caught exception into a consistent failure map.
  static Map<String, dynamic> fromException(
    Object error, {
    Map<String, dynamic>? extra,
  }) {
    final offline = isOfflineException(error);
    return {
      'success': false,
      'offline': offline,
      'errorType': offline ? 'offline' : 'api_error',
      'message': offline ? internetUnavailableMessage : somethingWentWrongMessage,
      ...?extra,
    };
  }

  /// Parses an [http.Response] safely into a result map without throwing
  /// [FormatException] or leaking raw server/HTTP technical strings.
  static Map<String, dynamic> fromHttpResponse(
    http.Response response, {
    bool preserveBusinessMessage = true,
  }) {
    Map<String, dynamic>? decoded;
    try {
      final rawText = response.bodyBytes.isNotEmpty
          ? utf8.decode(response.bodyBytes, allowMalformed: true)
          : response.body;
      final raw = jsonDecode(rawText);
      if (raw is Map<String, dynamic>) {
        decoded = raw;
      } else if (raw is Map) {
        decoded = Map<String, dynamic>.from(raw);
      }
    } catch (_) {
      decoded = null;
    }

    final okStatus = response.statusCode >= 200 && response.statusCode < 300;
    if (decoded == null) {
      return {
        'success': false,
        'offline': false,
        'errorType': 'api_error',
        'statusCode': response.statusCode,
        'message': somethingWentWrongMessage,
      };
    }

    if (okStatus && decoded['success'] == true) {
      return decoded;
    }

    if (response.statusCode >= 500) {
      return {
        'success': false,
        'offline': false,
        'errorType': 'api_error',
        'statusCode': response.statusCode,
        'message': somethingWentWrongMessage,
      };
    }

    final rawMsg = decoded['message']?.toString().trim() ?? '';
    final safeMsg = (preserveBusinessMessage &&
            rawMsg.isNotEmpty &&
            !isTechnicalErrorMessage(rawMsg))
        ? rawMsg
        : somethingWentWrongMessage;

    return {
      ...decoded,
      'success': false,
      'offline': false,
      'errorType': 'api_error',
      'statusCode': response.statusCode,
      'message': safeMsg,
    };
  }

  /// Returns a safe user-facing success string, falling back when [rawMessage]
  /// is null, empty, or contains technical details.
  static String sanitizeSuccessMessage(dynamic rawMessage, String fallback) {
    final text = rawMessage?.toString().trim() ?? '';
    if (text.isEmpty || isTechnicalErrorMessage(text)) {
      return fallback;
    }
    return text;
  }
}
