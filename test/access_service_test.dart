import 'package:cryptkeep/services/access_service.dart';
import 'package:cryptkeep/services/billing_service.dart';
import 'package:cryptkeep/services/premium_service.dart';
import 'package:cryptkeep/services/store.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

const day = Duration.millisecondsPerDay;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final access = AccessService.instance;
  late World world;
  var n = 0;

  setUp(() async {
    world = World();
    await world.install();
    Store.override = Store.googlePlay;
    BillingService.instance = FakeBilling(world: world);
    await signIn('user-${n++}');
    await access.loadKept();
  });
  tearDown(() => Store.override = null);

  /// What a fresh start of the app does: a new account object, the kept record.
  Future<void> restart(String user) async {
    await signIn('nobody');
    await access.loadKept();
    await signIn(user);
    await access.refresh();
  }

  test('the rule', () {
    AccessState at(AccessRecord r, int now, {bool online = true, bool store = false, bool apple = false}) =>
        judge(r, nowMs: now, trialDays: 7, online: online, storeActive: store, storeRunsTrial: apple);
    const t = AccessRecord(trialStartMs: day);
    expect(at(const AccessRecord(), day), AccessState.start);
    expect(at(t, day), AccessState.trial);
    expect(at(t, 8 * day - 1), AccessState.trial);
    expect(at(t, 8 * day), AccessState.ended);
    const s = AccessRecord(trialStartMs: day, subscribedUntilMs: 40 * day);
    expect(at(s, 40 * day - 1), AccessState.subscribed);
    expect(at(s, 40 * day), AccessState.ended);
    expect(at(s, 42 * day, online: false), AccessState.subscribed);
    expect(at(s, 43 * day, online: false), AccessState.ended);
    expect(at(t, 20 * day, store: true), AccessState.subscribed);
    expect(at(t, 2 * day, apple: true), AccessState.start);
  });

  test('trial lengths per store', () {
    expect([for (final s in Store.values) s.trialDays], [15, 7, 7, 7, 7, 0]);
  });

  test('start, 15 days, locked, subscribed, lapsed', () async {
    await access.refresh();
    expect(access.state, AccessState.start);
    expect(access.allowed, isFalse);
    expect(PremiumService.isPremium(), isFalse,
        reason: 'premium_until in user_metadata must open nothing');

    await access.startTrial();
    expect(access.state, AccessState.trial);
    expect(access.daysLeft, 15);
    expect(world.trials.length, 2, reason: 'the device and the account');
    expect(PremiumService.isPremium(), isTrue);

    world.now += 14 * day + day ~/ 2;
    await access.refresh();
    expect(access.daysLeft, 1);
    world.now += day;
    await access.refresh();
    expect(access.state, AccessState.ended);

    world.until = world.now + 30 * day;
    await access.refresh();
    expect(access.state, AccessState.subscribed);
    world.now += 31 * day;
    await access.refresh();
    expect(access.state, AccessState.ended);
  });

  test('a reinstall does not restart it', () async {
    await signIn('again');
    await access.refresh();
    await access.startTrial();
    world.now += 16 * day;
    world.reinstall();
    await restart('again');
    expect(access.state, AccessState.ended);
  });

  test('a new account on the same phone does not restart it', () async {
    await access.refresh();
    await access.startTrial();
    world.now += 16 * day;
    await restart('someone-new');
    expect(access.state, AccessState.ended);
  });

  test('the same account on a new phone does not restart it', () async {
    await signIn('mover');
    await access.refresh();
    await access.startTrial();
    world
      ..now += 16 * day
      ..deviceId = 'phone-2'
      ..reinstall();
    await restart('mover');
    expect(access.state, AccessState.ended);
    // Phone 2 counts from now on too: another account there gets no more than
    // the days a new phone gets anyway.
    world.now += 16 * day;
    await restart('mover-2');
    expect(access.state, AccessState.ended);
  });

  test('offline: the kept record answers, and never opens the lock', () async {
    await signIn('traveller');
    await access.refresh();
    await access.startTrial();
    world.online = false;
    await restart('traveller');
    expect(access.state, AccessState.trial);

    world
      ..online = true
      ..now += 16 * day;
    await restart('traveller');
    expect(access.state, AccessState.ended);
    world.online = false;
    // The phone's clock still says day 0: the latest time ever seen counts.
    await restart('traveller');
    expect(access.state, AccessState.ended);

    world.reinstall();
    await restart('traveller');
    expect(access.allowed, isFalse);
    await expectLater(access.startTrial(), throwsA(anything));
    expect(access.allowed, isFalse);
  });

  test('offline: someone who pays gets in, with 3 days on top', () async {
    await signIn('payer');
    world.until = world.now + day;
    await access.refresh();
    expect(access.state, AccessState.subscribed);
    world.online = false;
    await restart('payer');
    expect(access.state, AccessState.subscribed);
  });

  test('a half answer does not wipe a subscription', () async {
    await signIn('half');
    world.until = world.now + 5 * day;
    await access.refresh();
    AccessService.accountSubscribedUntil = () async => throw StateError('down');
    await restart('half');
    expect(access.state, AccessState.subscribed);
  });

  test('a renewal the server has not heard of is found in the store', () async {
    (BillingService.instance as FakeBilling).owned = true;
    await access.refresh();
    expect(access.state, AccessState.subscribed);
  });

  test('autofill and passkeys', () async {
    expect(await access.mayAnswer(), isTrue, reason: 'nothing known yet');
    await signIn('filler');
    await access.refresh();
    expect(await access.mayAnswer(), isFalse, reason: 'trial not started');
    await access.startTrial();
    expect(await access.mayAnswer(), isTrue);
    world.now += 16 * day;
    await access.refresh();
    expect(await access.mayAnswer(), isFalse);
  });

  test('the web has no lock', () async {
    Store.override = Store.none;
    expect(access.allowed, isTrue);
    expect(await access.mayAnswer(), isTrue);
  });
}
