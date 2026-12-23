import 'dart:convert';

import 'package:cryptkeep/models/totp_config.dart';
import 'package:cryptkeep/models/vault_entry.dart';
import 'package:cryptkeep/services/crypto_service.dart';
import 'package:flutter/foundation.dart' hide Category;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// The account server in memory: sign-up, sign-in, the vault and the
/// categories. It only ever holds what the real one would hold.
class PretendServer {
  Map<String, dynamic>? user;
  String? _password;
  final tables = <String, List<Map<String, dynamic>>>{
    'vault_entries': [],
    'categories': [],
  };

  /// Every call the app made.
  final asked = <String>[];

  /// How many of the passwords sent to breach-check are in a known leak.
  int breached = 0;

  late final http.Client client = MockClient(_answer);

  http.Response _json(Object? body, [int status = 200]) =>
      http.Response.bytes(utf8.encode(jsonEncode(body)), status,
          headers: {'content-type': 'application/json; charset=utf-8'});

  static String _part(Object o) =>
      base64Url.encode(utf8.encode(jsonEncode(o))).replaceAll('=', '');

  Map<String, dynamic> get session {
    final exp = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 36000;
    return {
      'access_token':
          '${_part({'alg': 'HS256', 'typ': 'JWT'})}.${_part({'sub': 'user-1', 'exp': exp, 'aal': 'aal1', 'amr': []})}.${_part('sig')}',
      'token_type': 'bearer',
      'expires_in': 36000,
      'expires_at': exp,
      'refresh_token': 'r',
      'user': user,
    };
  }

  Future<http.Response> _answer(http.Request r) async {
    final path = r.url.path;
    asked.add('${r.method} $path');
    Map<String, dynamic> body() =>
        (jsonDecode(r.body) as Map).cast<String, dynamic>();
    if (path == '/auth/v1/signup') {
      final b = body();
      _password = b['password'] as String;
      user = {
        'id': 'user-1',
        'aud': 'authenticated',
        'email': b['email'],
        'created_at': '2026-01-01T00:00:00Z',
        'app_metadata': <String, dynamic>{},
        'user_metadata': b['data'],
      };
      return _json(user);
    }
    if (path == '/auth/v1/token') {
      if (r.url.queryParameters['grant_type'] == 'password' &&
          (user == null || body()['password'] != _password)) {
        return _json({'error_code': 'invalid_credentials', 'msg': 'no'}, 400);
      }
      return _json(session);
    }
    if (path == '/auth/v1/user') return _json(user);
    if (path == '/auth/v1/logout') return http.Response('', 204);
    if (path == '/functions/v1/breach-check') {
      final hashes = (body()['hashes'] as List).cast<Map>();
      return _json({
        'results': {for (final h in hashes.take(breached)) h['id']: 1204},
      });
    }
    if (path.startsWith('/rest/v1/')) {
      final rows = tables[path.split('/').last];
      if (rows == null) return _json({'message': 'no such table'}, 404);
      final id = r.url.queryParameters['id']?.replaceFirst('eq.', '');
      switch (r.method) {
        case 'POST':
          final b = body();
          rows.add({'created_at': DateTime.now().toIso8601String(), ...b});
          return http.Response('', 201);
        case 'PATCH':
          rows.where((x) => x['id'] == id).forEach((x) => x.addAll(body()));
          return http.Response('', 204);
        case 'DELETE':
          rows.removeWhere((x) => x['id'] == id);
          return http.Response('', 204);
      }
      final desc = r.url.queryParameters['order']?.contains('desc') ?? false;
      final sorted = [...rows]..sort((a, b) =>
          '${a['created_at']}'.compareTo('${b['created_at']}'));
      return _json(desc ? sorted.reversed.toList() : sorted);
    }
    return _json({'message': 'not pretended: $path'}, 404);
  }

  /// A vault to look at. No real company, no real login.
  List<VaultEntry> fill(Uint8List key) {
    const cats = ['Home', 'Money', 'Work'];
    for (final (i, c) in cats.indexed) {
      tables['categories']!.add({
        'id': 'c$i',
        'name': CryptoService.encrypt(c, key),
        'created_at': '2026-01-0${i + 1}T00:00:00Z',
      });
    }
    final now = DateTime.now();
    var n = 0;
    VaultEntry e(String title, String user, String pw, int cat,
            {String url = '', String notes = '', TotpConfig? totp}) =>
        VaultEntry(
          id: 'e${n++}',
          title: title,
          username: user,
          password: pw,
          url: url,
          notes: notes,
          category: 'c$cat',
          totp: totp,
          createdAt: now.subtract(Duration(days: 20 + 9 * n)),
          updatedAt: now.subtract(Duration(days: 3 + 5 * n)),
        );
    final entries = [
      e('Home Wi-Fi', 'router', 'Marble-Otter-Lantern-58', 0),
      e('Photo storage', 'ana@example.com', r'vK8#tq2!Rz6mWx', 0,
          url: 'https://photos.example.com'),
      e('Library card', '2048 1177', 'Quiet-Harbour-93-Fern', 0),
      e('Bank', 'ana.costa', r'uT7$wPq9@Le4nHs', 1,
          url: 'https://bank.example.com',
          notes: 'Card reader is in the desk drawer.',
          totp: const TotpConfig(secret: 'JBSWY3DPEHPK3PXP')),
      e('Tax office', 'PT 123 456', 'Copper-Window-Violin-41', 1,
          url: 'https://tax.example.com'),
      e('Old forum', 'ana_c', 'sunshine', 0, url: 'https://forum.example.com'),
      e('Office laptop', 'acosta', r'Zr5!hN8^cVb2kY', 2,
          totp: const TotpConfig(secret: 'KRSXG5CTMVRXEZLU')),
      e('Team calendar', 'ana@example.com', 'Pepper-Glacier-Anchor-76', 2,
          url: 'https://calendar.example.com'),
    ];
    for (final x in entries) {
      tables['vault_entries']!.add({
        'id': x.id,
        'encrypted_data': CryptoService.encrypt(jsonEncode(x.toJson()), key),
        'created_at': x.createdAt.toIso8601String(),
      });
    }
    return entries;
  }
}
