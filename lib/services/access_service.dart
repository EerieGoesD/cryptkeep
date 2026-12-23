import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import '../app.dart';
import '../config.dart';
import 'billing_service.dart';
import 'store.dart';

/// What decides whether the vault opens: a running subscription, or a free
/// trial that has not ended.
///
/// THE TRIAL DATE lives on the EERIE Worker (/trial/cryptkeep), written once,
/// under two keys: a hash of this device's ID and a hash of the account. The
/// earlier of the two counts, so neither a reinstall nor a new account on the
/// same device, nor the same account on a new device, starts it again.
///
/// THE SUBSCRIPTION is written on the account by our own server after it asked
/// the store (supabase/functions). Only app_metadata is read: a user can write
/// their own user_metadata.
///
/// OFFLINE it judges from the last answers kept, with "now" never earlier than
/// the latest time ever seen. It never opens up just because nothing answered.
class AccessRecord {
  const AccessRecord({
    this.subscribedUntilMs = 0,
    this.trialStartMs = 0,
    this.maxSeenMs = 0,
  });

  final int subscribedUntilMs;

  /// 0 means the trial has never been started.
  final int trialStartMs;
  final int maxSeenMs;

  Map<String, dynamic> toJson() => {
        'until': subscribedUntilMs,
        'trial': trialStartMs,
        'seen': maxSeenMs,
      };

  static AccessRecord fromJson(Map<String, dynamic> j) => AccessRecord(
        subscribedUntilMs: (j['until'] as num?)?.toInt() ?? 0,
        trialStartMs: (j['trial'] as num?)?.toInt() ?? 0,
        maxSeenMs: (j['seen'] as num?)?.toInt() ?? 0,
      );
}

enum AccessState {
  /// Nothing has answered yet, not even the kept record.
  unknown,

  /// The trial was never started: the start page.
  start,
  trial,

  /// The trial is over and there is no subscription: the lock.
  ended,
  subscribed,
}

/// The one rule. [online] false adds three days to a subscription's end: a
/// renewal that happened while the device was offline cannot be seen, and
/// someone who pays must still get to their passwords.
AccessState judge(
  AccessRecord r, {
  required int nowMs,
  required int trialDays,
  required bool online,
  bool storeActive = false,
  bool storeRunsTrial = false,
}) {
  const day = Duration.millisecondsPerDay;
  final grace = online || r.subscribedUntilMs == 0 ? 0 : 3 * day;
  if (storeActive || r.subscribedUntilMs + grace > nowMs) {
    return AccessState.subscribed;
  }
  // The App Store's 7 free days are part of the subscription itself.
  if (storeRunsTrial) return AccessState.start;
  if (r.trialStartMs == 0) return AccessState.start;
  return nowMs < r.trialStartMs + trialDays * day
      ? AccessState.trial
      : AccessState.ended;
}

class AccessService extends ChangeNotifier {
  AccessService._();
  static final instance = AccessService._();

  static const _trialUrl =
      'https://eerie-apps-sync.eeriegoesd.workers.dev/trial/cryptkeep';
  static const _key = 'cryptkeep_access';
  static const _device = MethodChannel('cryptkeep/device');
  static const _timeout = Duration(seconds: 8);
  static const _storage = FlutterSecureStorage(
    iOptions: IOSOptions(groupId: kAppleGroupId),
    mOptions: MacOsOptions(groupId: kAppleGroupId),
  );

  AccessRecord _record = const AccessRecord();
  AccessState _state = AccessState.unknown;
  String? _userId;
  bool _online = false;
  bool _storeActive = false;

  /// The server's clock when it last answered, and a timer the device's clock
  /// setting cannot move.
  int _serverNowMs = 0;
  final _since = Stopwatch();
  Future<void>? _refreshing;

  /// The offer page opens by itself once per launch while in the trial.
  bool offerShown = false;

  AccessState get state => _state;

  /// True when the vault and everything in it may be used.
  bool get allowed =>
      Store.current == Store.none ||
      _state == AccessState.trial ||
      _state == AccessState.subscribed;

  bool get subscribed => _state == AccessState.subscribed;

  int get daysLeft {
    if (_state != AccessState.trial) return 0;
    final end = _record.trialStartMs +
        Store.current.trialDays * Duration.millisecondsPerDay;
    return ((end - _nowMs()) / Duration.millisecondsPerDay).ceil().clamp(1, 99);
  }

  int _nowMs() {
    if (_online) return _serverNowMs + _since.elapsedMilliseconds;
    final clock = DateTime.now().millisecondsSinceEpoch;
    return clock > _record.maxSeenMs ? clock : _record.maxSeenMs;
  }

  void _judge() {
    final next = judge(
      _record,
      nowMs: _nowMs(),
      trialDays: Store.current.trialDays,
      online: _online,
      storeActive: _storeActive,
      storeRunsTrial: Store.current == Store.apple,
    );
    if (next == _state) return;
    _state = next;
    notifyListeners();
  }

  /// Called on a timer: the moment the trial ends, without a restart.
  void tick() {
    if (_state == AccessState.unknown) return;
    _judge();
    // Offline, time that has passed is kept, so winding the clock back later
    // buys nothing.
    if (!_online) unawaited(_keep());
  }

  /// The kept record for the signed-in account. Enough to answer autofill and
  /// passkey requests, which run without the app and often without a network.
  Future<void> loadKept() async {
    final userId = supabase.auth.currentUser?.id;
    if (_userId != userId) {
      _userId = userId;
      _record = const AccessRecord();
      _state = AccessState.unknown;
      _online = false;
      _storeActive = false;
    }
    if (userId == null || _online) return;
    try {
      final raw = await _storage.read(key: _key);
      if (raw == null) return;
      final j = jsonDecode(raw) as Map<String, dynamic>;
      if (j['user'] != userId) return;
      _record = AccessRecord.fromJson(j);
      _judge();
    } catch (_) {}
  }

  /// True when an autofill or passkey request may be answered. A device with
  /// no record at all (just updated, never opened since) is let through: the
  /// app itself settles it the next time it opens.
  Future<bool> mayAnswer() async {
    if (Store.current == Store.none) return true;
    await loadKept();
    return _state == AccessState.unknown || allowed;
  }

  Future<void> _keep() async {
    final userId = _userId;
    if (userId == null) return;
    final now = _nowMs();
    _record = AccessRecord(
      subscribedUntilMs: _record.subscribedUntilMs,
      trialStartMs: _record.trialStartMs,
      maxSeenMs: _online ? now : (now > _record.maxSeenMs ? now : _record.maxSeenMs),
    );
    try {
      await _storage.write(
        key: _key,
        value: jsonEncode({'user': userId, ..._record.toJson()}),
      );
    } catch (_) {}
  }

  /// Asks the account, the trial server and the store. Several calls at once
  /// share one look.
  Future<void> refresh() =>
      _refreshing ??= _refresh().whenComplete(() => _refreshing = null);

  Future<void> _refresh() async {
    if (Store.current == Store.none) return;
    await loadKept();
    final userId = _userId;
    if (userId == null) return;

    final account = accountSubscribedUntil();
    final trial = Store.current == Store.apple ? null : _trial(start: false);
    // The Microsoft Store answers from the device, so it also answers offline.
    if (Store.current == Store.microsoft) {
      _storeActive = await BillingService.instance.activeOnDevice();
    }
    int? until;
    try {
      until = await account;
    } catch (_) {}
    ({int startedAt, int now})? t;
    try {
      t = await trial;
    } catch (_) {}
    if (_userId != userId) return;

    // Both answered, or nothing counts as online: a half answer must not
    // overwrite a paying user's record with "nothing bought".
    if (until != null && (t != null || Store.current == Store.apple)) {
      _serverNowMs = t?.now ?? DateTime.now().millisecondsSinceEpoch;
      _since
        ..reset()
        ..start();
      _online = true;
      _record = AccessRecord(
        subscribedUntilMs: until,
        trialStartMs: t?.startedAt ?? 0,
        maxSeenMs: _serverNowMs,
      );
    } else {
      _online = false;
    }
    _judge();
    await _keep();

    // No running subscription on the account: ask the store itself. A renewal
    // its notice has not reached us about yet, or a purchase that cleared
    // while the app was closed, is written on the account by the server here.
    // On Windows this also settles the PC's own answer (_storeActive), once
    // the server can ask Microsoft.
    if (_online && _record.subscribedUntilMs <= _nowMs()) {
      final found = await BillingService.instance.sync();
      if (found || Store.current == Store.microsoft) await reloadAccount();
    }
  }

  /// Re-reads the subscription after the server wrote it.
  Future<bool> reloadAccount() async {
    if (Store.current == Store.microsoft) {
      _storeActive = await BillingService.instance.activeOnDevice();
    }
    try {
      final until = await accountSubscribedUntil();
      _record = AccessRecord(
        subscribedUntilMs: until,
        trialStartMs: _record.trialStartMs,
        maxSeenMs: _record.maxSeenMs,
      );
    } catch (_) {}
    _judge();
    await _keep();
    return subscribed;
  }

  /// The end of the paid time as the server holds it, never the copy kept in
  /// the session on this device. 0 when there is none.
  @visibleForTesting
  static Future<int> Function() accountSubscribedUntil = () async {
    final user = (await supabase.auth.getUser().timeout(_timeout)).user;
    final until = DateTime.tryParse('${user?.appMetadata['premium_until']}');
    return until?.millisecondsSinceEpoch ?? 0;
  };

  /// Starts the trial, or picks up the one this device or account started
  /// before. Throws when the server cannot be reached.
  Future<void> startTrial() async {
    final t = await _trial(start: true);
    _serverNowMs = t.now;
    _since
      ..reset()
      ..start();
    _online = true;
    _record = AccessRecord(
      subscribedUntilMs: _record.subscribedUntilMs,
      trialStartMs: t.startedAt,
      maxSeenMs: t.now,
    );
    offerShown = true;
    _judge();
    await _keep();
  }

  @visibleForTesting
  static http.Client client = http.Client();

  static String _hash(String text) =>
      sha256.convert(utf8.encode(text)).toString();

  /// The device's hash (when it has an ID) and the account's.
  Future<List<String>> _keys() async {
    String? id;
    try {
      id = await _device.invokeMethod<String>('id');
    } catch (_) {}
    return [
      if (id != null && id.isNotEmpty) _hash('cryptkeep|$id'),
      _hash('cryptkeep|user:$_userId'),
    ];
  }

  Future<({int startedAt, int now})> _trial({required bool start}) async {
    Future<({int startedAt, int now})> ask(String key, {bool post = false}) async {
      final r = await (post
              ? client.post(
                  Uri.parse(_trialUrl),
                  headers: {'content-type': 'application/json'},
                  body: jsonEncode({'device': key}),
                )
              : client.get(Uri.parse('$_trialUrl?device=$key')))
          .timeout(_timeout);
      if (r.statusCode != 200) throw StateError('trial ${r.statusCode}');
      final j = jsonDecode(r.body) as Map<String, dynamic>;
      return (
        startedAt: (j['startedAt'] as num?)?.toInt() ?? 0,
        now: (j['now'] as num).toInt(),
      );
    }

    final keys = await _keys();
    var answers = await Future.wait(keys.map(ask));
    final begun = answers.any((a) => a.startedAt > 0);
    // Started under one key only (a new account on this device, or this
    // account on a new device): the other key is written too, so it counts
    // there from now on. The earlier date still decides.
    if (start || begun) {
      answers = await Future.wait([
        for (var i = 0; i < keys.length; i++)
          answers[i].startedAt > 0
              ? Future.value(answers[i])
              : ask(keys[i], post: true),
      ]);
    }
    final starts = answers.map((a) => a.startedAt).where((s) => s > 0);
    return (
      startedAt: starts.isEmpty ? 0 : starts.reduce((a, b) => a < b ? a : b),
      now: answers.map((a) => a.now).reduce((a, b) => a > b ? a : b),
    );
  }

  @visibleForTesting
  void setForTesting(AccessRecord record, {bool online = true, bool storeActive = false}) {
    _record = record;
    _online = online;
    _storeActive = storeActive;
    _serverNowMs = DateTime.now().millisecondsSinceEpoch;
    _since
      ..reset()
      ..start();
    _state = AccessState.unknown;
    _judge();
  }
}
