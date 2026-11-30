import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import 'secure_storage_options.dart';

/// Authenticated client for the user's own FreeSpoti Worker library.
///
/// Credentials and the session cookie are stored in platform secure storage.
/// The cookie is sent only to the explicitly configured Worker origin. Audio
/// playback uses short-lived signed URLs returned by `/api/stream-urls`, so
/// native players never need to forward the session cookie to the CDN.
class FreeSpotiApi {
  FreeSpotiApi({http.Client? client, FlutterSecureStorage? storage})
    : _client = client ?? http.Client(),
      _storage =
          storage ??
          const FlutterSecureStorage(
            aOptions: secureStorageAndroidOptions,
            mOptions: secureStorageMacOsOptions,
          );

  static const _serverKey = 'freespoti_server_url';
  static const _cookieKey = 'freespoti_session_cookie';
  final http.Client _client;
  final FlutterSecureStorage _storage;

  Future<String?> getServerUrl() async => _storage.read(key: _serverKey);

  Future<void> saveServerUrl(String value) async {
    final uri = Uri.tryParse(value.trim());
    if (uri == null ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        !uri.hasScheme ||
        (uri.scheme != 'https' && uri.scheme != 'http')) {
      throw const FormatException('Enter a valid http(s) server URL');
    }
    if (uri.scheme == 'http' &&
        uri.host != 'localhost' &&
        uri.host != '127.0.0.1') {
      throw const FormatException('Production servers must use HTTPS');
    }
    final normalized = uri
        .replace(
          path: uri.path.replaceFirst(RegExp(r'/+$'), ''),
          query: null,
          fragment: null,
        )
        .toString()
        .replaceFirst(RegExp(r'/+$'), '');
    await _storage.write(key: _serverKey, value: normalized);
  }

  Future<bool> isSignedIn() async =>
      (await _storage.read(key: _cookieKey))?.isNotEmpty == true;

  Future<void> clearAccount() => _storage.delete(key: _cookieKey);

  Future<void> logout() async {
    final base = await getServerUrl();
    if (base != null && await isSignedIn()) {
      try {
        await _request('POST', '$base/api/auth/logout', body: '{}');
      } finally {
        await clearAccount();
      }
    } else {
      await clearAccount();
    }
  }

  Future<Map<String, dynamic>> login({
    required String username,
    required String password,
  }) async {
    final base = await _requireServer();
    final response = await _request(
      'POST',
      '$base/api/auth/login',
      body: jsonEncode({'username': username.trim(), 'password': password}),
      authenticated: false,
    );

    if (response.statusCode == 401) {
      throw const HttpException('Wrong username or password');
    }
    if (response.statusCode == 429) {
      throw const HttpException('Too many login attempts; try again later');
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw HttpException(_errorMessage(response));
    }
    final cookie = response.headers['set-cookie'];
    if (cookie == null) {
      throw const HttpException('Server did not return a session cookie');
    }
    final pair = cookie.split(';').first.trim();
    if (!pair.startsWith('hifi_session=') || pair.length <= 'hifi_session='.length) {
      throw const HttpException('Server returned an invalid session cookie');
    }
    await _storage.write(key: _cookieKey, value: pair);
    return _jsonObject(response);
  }

  Future<Map<String, dynamic>> fetchLibrary() async {
    final base = await _requireServer();
    final response = await _request('GET', '$base/api/library');
    if (response.statusCode == 401) {
      await clearAccount();
      throw const HttpException('Session expired; sign in again');
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw HttpException(_errorMessage(response));
    }
    return _jsonObject(response);
  }

  /// Resolves up to eight IDs into CDN URLs for direct streaming. Signed URLs
  /// expire, so callers should request them shortly before queue playback.
  Future<Map<String, Uri>> signedStreamUrls(List<String> trackIds) async {
    if (trackIds.isEmpty || trackIds.length > 8) {
      throw ArgumentError.value(trackIds.length, 'trackIds', 'Use 1–8 IDs');
    }
    final base = await _requireServer();
    final response = await _request(
      'POST',
      '$base/api/stream-urls',
      body: jsonEncode({'ids': trackIds}),
    );
    if (response.statusCode == 401) {
      await clearAccount();
      throw const HttpException('Session expired; sign in again');
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw HttpException(_errorMessage(response));
    }
    final payload = _jsonObject(response);
    final rawUrls = payload['urls'];
    if (rawUrls is! Map) return const {};
    final result = <String, Uri>{};
    for (final entry in rawUrls.entries) {
      if (entry.key is! String || entry.value is! Map) continue;
      final url = (entry.value as Map)['url'];
      final uri = url is String ? Uri.tryParse(url) : null;
      if (uri != null && uri.scheme == 'https' && uri.host.isNotEmpty) {
        result[entry.key as String] = uri;
      }
    }
    return result;
  }

  Future<Uri> coverUri(String? cover, {int size = 512}) async {
    final base = await _requireServer();
    if (cover == null || cover.trim().isEmpty) {
      throw const FormatException('Cover is missing');
    }
    final safeCover = cover.trim();
    if (!RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(safeCover)) {
      throw const FormatException('Invalid cover id');
    }
    return Uri.parse('$base/covers/$safeCover-$size.webp');
  }

  Future<String> _requireServer() async {
    final server = await getServerUrl();
    if (server == null || server.isEmpty) {
      throw StateError('Configure the FreeSpoti server first');
    }
    return server;
  }

  Future<http.Response> _request(
    String method,
    String url, {
    Object? body,
    bool authenticated = true,
  }) async {
    final uri = Uri.parse(url);
    final server = await _requireServer();
    if (Uri.parse(server).origin != uri.origin) {
      throw const HttpException('Request origin is not the configured server');
    }

    final request = http.Request(method, uri)
      ..followRedirects = false
      ..headers['accept'] = 'application/json';
    if (body != null) {
      request.headers['content-type'] = 'application/json';
      request.body = body.toString();
    }
    if (authenticated) {
      final cookie = await _storage.read(key: _cookieKey);
      if (cookie != null && cookie.isNotEmpty) {
        request.headers['cookie'] = cookie;
      }
    }
    // FreeSpoti's Worker applies same-origin/CSRF checks to non-GET requests.
    if (method != 'GET' && method != 'HEAD') {
      request.headers['origin'] = server;
    }

    final streamed = await _client.send(request).timeout(
      const Duration(seconds: 30),
    );
    final response = await http.Response.fromStream(streamed);
    // Never let http.Client automatically carry credentials across a redirect.
    if (response.isRedirect && response.headers['location'] != null) {
      return response;
    }
    return response;
  }

  static Map<String, dynamic> _jsonObject(http.Response response) {
    final value = jsonDecode(utf8.decode(response.bodyBytes));
    if (value is! Map<String, dynamic>) {
      throw const FormatException('Unexpected server response');
    }
    return value;
  }

  static String _errorMessage(http.Response response) {
    try {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is Map && decoded['error'] is String) {
        return decoded['error'] as String;
      }
    } catch (_) {}
    return 'Request failed (${response.statusCode})';
  }

  @visibleForTesting
  Future<void> setSessionCookieForTesting(String cookie) =>
      _storage.write(key: _cookieKey, value: cookie);
}

class FreeSpotiTrack {
  const FreeSpotiTrack({
    required this.id,
    required this.title,
    required this.artist,
    required this.album,
    required this.duration,
    this.cover,
    this.codec,
    this.lossless = false,
    this.bitDepth,
    this.sampleRate,
    this.bitrate,
  });

  factory FreeSpotiTrack.fromJson(Map<String, dynamic> json) => FreeSpotiTrack(
    id: json['id']?.toString() ?? '',
    title: json['title']?.toString() ?? '',
    artist: json['artistLine']?.toString() ?? '',
    album: json['album']?.toString() ?? '',
    duration: (json['duration'] is num)
        ? (json['duration'] as num).round()
        : 0,
    cover: json['cover']?.toString(),
    codec: json['codec']?.toString(),
    lossless: json['lossless'] == true || json['lossless'] == 1,
    bitDepth: (json['bitDepth'] as num?)?.toInt(),
    sampleRate: (json['sampleRate'] as num?)?.toInt(),
    bitrate: (json['bitrate'] as num?)?.toInt(),
  );

  final String id;
  final String title;
  final String artist;
  final String album;
  final int duration;
  final String? cover;
  final String? codec;
  final bool lossless;
  final int? bitDepth;
  final int? sampleRate;
  final int? bitrate;
}
