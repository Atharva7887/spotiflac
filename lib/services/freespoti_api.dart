import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import 'secure_storage_options.dart';

/// FreeSpoti account and owned-library API client.
///
/// The session is a server-issued HttpOnly cookie. This client keeps the
/// cookie exclusively for requests to the configured Worker origin and clears
/// it with logout. It never forwards the cookie to signed Hugging Face URLs.
class FreeSpotiApi {
  FreeSpotiApi({http.Client? client, FlutterSecureStorage? storage})
      : _client = client ?? http.Client(),
        _storage = storage ?? const FlutterSecureStorage(aOptions: secureStorageAndroidOptions, mOptions: secureStorageMacOsOptions);

  static const _serverKey = 'freespoti_server_url';
  static const _cookieKey = 'freespoti_session_cookie';

  final http.Client _client;
  final FlutterSecureStorage _storage;

  Future<String?> getServerUrl() async => _storage.read(key: _serverKey);

  Future<void> saveServerUrl(String value) async {
    final uri = Uri.tryParse(value.trim());
    if (uri == null || uri.host.isEmpty || uri.userInfo.isNotEmpty || !uri.hasScheme || (uri.scheme != 'https' && uri.scheme != 'http')) {
      throw const FormatException('Enter a valid http(s) server URL');
    }
    if (uri.scheme == 'http' && uri.host != 'localhost' && uri.host != '127.0.0.1') {
      throw const FormatException('Production servers must use HTTPS');
    }
    await _storage.write(key: _serverKey, value: uri.replace(path: uri.path.replaceFirst(RegExp(r'/+$'), ''), query: null, fragment: null).toString());
  }

  Future<void> clearAccount() async {
    await _storage.delete(key: _cookieKey);
  }

  Future<bool> isSignedIn() async => (await _storage.read(key: _cookieKey))?.isNotEmpty == true;

  Future<void> logout() async {
    final base = await getServerUrl();
    if (base != null) {
      await _request('POST', '$base/api/auth/logout', headers: const {'content-type': 'application/json'}, body: '{}');
    }
    await clearAccount();
  }

  Future<Map<String, dynamic>> login({required String username, required String password}) async {
    final base = await getServerUrl();
    if (base == null) throw StateError('Configure the FreeSpoti server first');

    final response = await _request(
      'POST',
      '$base/api/auth/login',
      headers: const {'content-type': 'application/json'},
      body: jsonEncode({'username': username.trim(), 'password': password}),
    );

    if (response.statusCode == 401) throw const HttpException('Wrong username or password');
    if (response.statusCode == 429) throw const HttpException('Too many login attempts');
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw HttpException(_errorMessage(response));
    }

    final setCookie = response.headers['set-cookie'];
    if (setCookie == null) throw const HttpException('Server did not return a session cookie');
    final cookiePair = setCookie.split(';').first;
    await _storage.write(key: _cookieKey, value: cookiePair);
    return jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> fetchLibrary() async {
    final base = await getServerUrl();
    if (base == null) throw StateError('Configure the FreeSpoti server first');

    final response = await _request('GET', '$base/api/library');
    if (response.statusCode == 401) {
      await clearAccount();
      throw const HttpException('Session expired');
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw HttpException(_errorMessage(response));
    }
    return jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
  }

  Future<Uri> streamUri(String trackId) async {
    final base = await getServerUrl();
    if (base == null) throw StateError('Configure the FreeSpoti server first');
    final safeId = Uri.encodeComponent(trackId);
    final uri = Uri.parse('$base/api/stream/$safeId');

    // Return the authenticated Worker endpoint. Native players receive Range
    // requests and use the existing media/session transport without storing the
    // audio file. Do not add the session cookie to any external redirect target.
    return uri;
  }

  Future<http.Response> _request(String method, String url, {Map<String, String>? headers, Object? body}) async {
    final requestHeaders = <String, String>{...?headers};
    final cookie = await _storage.read(key: _cookieKey);
    if (cookie != null && cookie.isNotEmpty) requestHeaders['cookie'] = cookie;

    final uri = Uri.parse(url);
    final server = await getServerUrl();
    if (server == null || Uri.parse(server).origin != uri.origin) {
      throw const HttpException('Request origin is not the configured server');
    }

    final request = http.Request(method, uri)..headers.addAll(requestHeaders);
    if (body is String) request.body = body;
    if (body is List<int>) request.bodyBytes = body;
    final streamed = await _client.send(request);
    return http.Response.fromStream(streamed);
  }

  static String _errorMessage(http.Response response) {
    try {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is Map && decoded['error'] is String) return decoded['error'] as String;
    } catch (_) {}
    return 'Request failed (${response.statusCode})';
  }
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
  });

  factory FreeSpotiTrack.fromJson(Map<String, dynamic> json) => FreeSpotiTrack(
        id: json['id']?.toString() ?? '',
        title: json['title']?.toString() ?? '',
        artist: json['artistLine']?.toString() ?? '',
        album: json['albumName']?.toString() ?? json['album']?.toString() ?? '',
        duration: (json['duration'] is num) ? (json['duration'] as num).round() : 0,
        cover: json['cover']?.toString(),
        codec: json['codec']?.toString(),
        lossless: json['lossless'] == true,
      );

  final String id;
  final String title;
  final String artist;
  final String album;
  final int duration;
  final String? cover;
  final String? codec;
  final bool lossless;
}
