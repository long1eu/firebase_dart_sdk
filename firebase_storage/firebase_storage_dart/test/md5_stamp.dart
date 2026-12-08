import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// The response header that a fake server sets when it computed `md5Hash` itself (`FakeUploadServer`); the
/// stamper leaves those responses alone.
const String fakeMd5Header = 'x-test-md5-computed';

/// Gives the upload responses of a hand-written fake server the `md5Hash` that production would return: the
/// MD5 of the bytes the client sent. Every upload checks that hash, so a fake answering a fixed resource (such
/// as `serverResource`, with `md5Hash: deadbeef`) would fail every upload with `invalid-checksum`.
///
/// It follows the requests: a multipart upload is hashed from its data part; a resumable session from its
/// chunks by offset (a chunk sent again replaces what followed its offset); the metadata read after a query
/// that found the session final gets the hash of that session. A session whose bytes it cannot know (one
/// started elsewhere, with bytes it never saw) is left alone.
final class Md5Stamper {
  final Map<String, _Bytes?> _sessions = <String, _Bytes?>{};
  String? _finalHash;

  /// Records the bytes of [body], sent to [url] with [headers]; call it before the request is handled.
  void request(Uri url, Map<String, String> headers, List<int> body) {
    if (!url.queryParameters.containsKey('upload_id')) {
      return;
    }
    final String command = _header(headers, 'x-goog-upload-command') ?? '';
    if (!command.contains('upload') && command != 'finalize') {
      return;
    }
    final int offset =
        int.tryParse(_header(headers, 'x-goog-upload-offset') ?? '') ?? -1;
    final String key = '$url';
    if (!_sessions.containsKey(key) && offset == 0) {
      _sessions[key] = _Bytes();
    }
    final _Bytes? bytes = _sessions[key];
    if (bytes == null || offset < 0 || offset > bytes.length) {
      _sessions[key] = null;
      return;
    }
    bytes.put(offset, body);
  }

  /// Whether [response] may change the body of the response to this request; when false, it needs only the
  /// status and the headers (pass an empty body), so a streamed body need not be read.
  bool wantsBody(String method, Uri url, Map<String, String> headers) {
    if (url.queryParameters.containsKey('upload_id')) {
      return (_header(headers, 'x-goog-upload-command') ?? '').contains(
        'finalize',
      );
    }
    return _header(headers, 'x-goog-upload-protocol') == 'multipart' ||
        (method == 'GET' &&
            url.queryParameters['alt'] != 'media' &&
            url.pathSegments.length > 4 &&
            _finalHash != null);
  }

  /// The body to answer the request with: [responseBody] with the `md5Hash` that production would return,
  /// when the request completes an upload (or reads the metadata of a finished session).
  List<int> response(
    String method,
    Uri url,
    Map<String, String> headers,
    List<int> requestBody,
    int status,
    Map<String, String> responseHeaders,
    List<int> responseBody,
  ) {
    final String key = '$url';
    final String? hash;
    if (_header(responseHeaders, 'x-goog-upload-url') case final String s
        when _header(headers, 'x-goog-upload-command') == 'start') {
      _sessions[s] = _Bytes();
      return responseBody;
    }
    if (url.queryParameters.containsKey('upload_id')) {
      final String command = _header(headers, 'x-goog-upload-command') ?? '';
      final _Bytes? bytes = _sessions[key];
      if (command == 'query') {
        if (_header(responseHeaders, 'x-goog-upload-status') == 'final') {
          _finalHash = bytes?.md5;
        }
        return responseBody;
      }
      if (!command.contains('finalize')) {
        return responseBody;
      }
      hash = bytes?.md5;
    } else if (_header(headers, 'x-goog-upload-protocol') == 'multipart') {
      final List<int>? data = _multipartData(headers, requestBody);
      hash = data == null ? null : _md5(data);
    } else if (method == 'GET' &&
        url.queryParameters['alt'] != 'media' &&
        url.pathSegments.length > 4) {
      hash = _finalHash;
      _finalHash = null;
    } else {
      return responseBody;
    }
    if (hash == null ||
        status < 200 ||
        status > 299 ||
        _header(responseHeaders, fakeMd5Header) != null) {
      return responseBody;
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(responseBody));
    } on FormatException {
      return responseBody;
    }
    if (decoded is! Map<String, Object?>) {
      return responseBody;
    }
    return utf8.encode(
      jsonEncode(<String, Object?>{...decoded, 'md5Hash': hash}),
    );
  }

  static String _md5(List<int> data) => base64Encode(md5.convert(data).bytes);

  static String? _header(Map<String, String> headers, String name) {
    for (final MapEntry<String, String> entry in headers.entries) {
      if (entry.key.toLowerCase() == name) {
        return entry.value;
      }
    }
    return null;
  }

  static List<int>? _multipartData(
    Map<String, String> headers,
    List<int> body,
  ) {
    final String type = _header(headers, 'content-type') ?? '';
    final int at = type.indexOf('boundary=');
    if (at < 0) {
      return null;
    }
    final String boundary = type.substring(at + 9);
    final String text = latin1.decode(body);
    final int second = text.indexOf('--$boundary', 10);
    final int end = text.lastIndexOf('\r\n--$boundary--');
    if (second < 0 || end < 0) {
      return null;
    }
    final int start = text.indexOf('\r\n\r\n', second) + 4;
    if (start < 4 || start > end) {
      return null;
    }
    return body.sublist(start, end);
  }
}

/// The bytes of a session, by offset.
final class _Bytes {
  final List<Uint8List> _parts = <Uint8List>[];
  int length = 0;

  void put(int offset, List<int> bytes) {
    // Cut what follows offset: the chunk replaces it.
    int position = 0;
    for (int i = 0; i < _parts.length; i++) {
      final Uint8List part = _parts[i];
      if (position + part.length > offset) {
        _parts
          ..[i] = Uint8List.sublistView(part, 0, offset - position)
          ..removeRange(i + 1, _parts.length);
        break;
      }
      position += part.length;
    }
    _parts.add(Uint8List.fromList(bytes));
    length = offset + bytes.length;
  }

  String get md5 {
    final BytesBuilder all = BytesBuilder(copy: false);
    _parts.forEach(all.add);
    return Md5Stamper._md5(all.takeBytes());
  }
}
