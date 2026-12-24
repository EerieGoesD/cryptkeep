import 'dart:convert';
import 'dart:io';

import 'package:cryptkeep/config.dart';
import 'package:cryptkeep/services/access_service.dart';
import 'package:cryptkeep/services/billing_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// A font that comes with Flutter. Its file name has capitals on some computers.
Future<ByteData> flutterFont(String name) async {
  final root = Platform.environment['FLUTTER_ROOT'];
  final all = Directory('$root/bin/cache/artifacts/material_fonts').listSync();
  final file = all.whereType<File>().firstWhere(
      (f) => f.uri.pathSegments.last.toLowerCase() == name.toLowerCase());
  return ByteData.sublistView(await file.readAsBytes());
}

/// The trial server, an account server and a phone, all pretend.
class World {
  final Map<String, int> trials = {};
  int now = DateTime.now().millisecondsSinceEpoch;
  bool online = true;
  int until = 0;
  String deviceId = 'phone-1';

  Future<void> install() async {
    AccessService.client = MockClient((r) async {
      if (!online) throw http.ClientException('offline');
      if (r.method == 'POST') {
        final key = (jsonDecode(r.body) as Map)['device'] as String;
        trials.putIfAbsent(key, () => now);
        return http.Response(jsonEncode({'startedAt': trials[key], 'now': now}), 200);
      }
      final key = r.url.queryParameters['device'];
      return http.Response(jsonEncode({'startedAt': trials[key], 'now': now}), 200);
    });
    AccessService.accountSubscribedUntil = () async {
      if (!online) throw http.ClientException('offline');
      return until;
    };
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('cryptkeep/device'),
      (call) async => deviceId,
    );
    reinstall();
    AccessService.instance.offerShown = false;
  }

  /// Everything the app keeps on the phone is gone.
  void reinstall() => FlutterSecureStorage.setMockInitialValues({});
}

bool _ready = false;

/// What answers the app's calls to the account server. Nothing, unless a test
/// puts a [PretendServer] here.
http.Client? accountServer;

Future<void> startSupabase() async {
  if (_ready) return;
  _ready = true;
  SharedPreferences.setMockInitialValues({});
  await Supabase.initialize(
    url: 'http://localhost:1',
    // ignore: deprecated_member_use
    anonKey: 'test',
    httpClient: MockClient((r) async {
      final server = accountServer;
      if (server == null) throw http.ClientException('no account server');
      final a = await http.Response.fromStream(await server.send(
        http.Request(r.method, r.url)
          ..headers.addAll(r.headers)
          ..bodyBytes = r.bodyBytes,
      ));
      return http.Response.bytes(a.bodyBytes, a.statusCode,
          headers: a.headers, request: r);
    }),
    authOptions: const FlutterAuthClientOptions(
      localStorage: EmptyLocalStorage(),
      autoRefreshToken: false,
      detectSessionInUri: false,
    ),
  );
}

/// Signs [userId] in without a server.
Future<void> signIn(String userId) async {
  SharedPreferences.setMockInitialValues({});
  await startSupabase();
  await Supabase.instance.client.auth.setInitialSession(jsonEncode({
    'access_token': 'x',
    'token_type': 'bearer',
    'expires_in': 36000,
    'expires_at': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 36000,
    'refresh_token': 'x',
    'user': {
      'id': userId,
      'aud': 'authenticated',
      'created_at': '2026-01-01T00:00:00Z',
      'app_metadata': <String, dynamic>{},
      // A user can write this one themselves. It must open nothing.
      'user_metadata': {'premium_until': '2099-12-31T00:00:00Z'},
    },
  }));
}

class FakeBilling extends BillingService {
  FakeBilling({this.world}) : super.forTesting();

  final World? world;
  bool reachable = true;
  BuyOutcome outcome = BuyOutcome.subscribed;
  bool owned = false;
  String? bought;
  int managed = 0;

  @override
  Future<List<Plan>> plans() async {
    if (!reachable) throw StateError('no store');
    return const [
      (id: kProductIdMonthly, price: '€1.99'),
      (id: kProductIdYearly, price: '€9.99'),
    ];
  }

  Future<void> _pay() async {
    world?.until = world!.now + 30 * Duration.millisecondsPerDay;
    await AccessService.instance.reloadAccount();
  }

  @override
  Future<BuyOutcome> buy(String productId) async {
    bought = productId;
    if (outcome == BuyOutcome.subscribed) await _pay();
    return outcome;
  }

  @override
  Future<bool> sync({bool strict = false}) async {
    if (!reachable) {
      if (strict) throw StateError('no store');
      return false;
    }
    if (owned) await _pay();
    return owned;
  }

  @override
  Future<bool> activeOnDevice() async => false;

  @override
  Future<void> manage() async => managed++;
}
