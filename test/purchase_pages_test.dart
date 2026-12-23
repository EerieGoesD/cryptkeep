import 'dart:io';
import 'dart:ui' as ui;

import 'package:cryptkeep/app.dart';
import 'package:cryptkeep/config.dart';
import 'package:cryptkeep/providers/app_state.dart';
import 'package:cryptkeep/screens/vault/premium_screen.dart';
import 'package:cryptkeep/screens/vault/unlock_screen.dart';
import 'package:cryptkeep/screens/vault/vault_gate.dart';
import 'package:cryptkeep/services/access_service.dart';
import 'package:cryptkeep/services/billing_service.dart';
import 'package:cryptkeep/services/store.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'support/fakes.dart';

/// Unlocked without a server.
class OpenState extends AppState {
  bool open = true;

  @override
  bool get isUnlocked => open;

  void close() {
    open = false;
    notifyListeners();
  }
}

/// Set SHOTS to a folder to keep a picture of every page.
final shots = Platform.environment['SHOTS'];

const day = Duration.millisecondsPerDay;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late World world;
  late FakeBilling billing;
  late OpenState appState;
  var n = 0;

  setUpAll(() async {
    // The real letters, so a cut or wrapped line shows up here too.
    final root = Platform.environment['FLUTTER_ROOT'];
    final fonts = '$root/bin/cache/artifacts/material_fonts';
    Future<ByteData> file(String f) async =>
        ByteData.sublistView(await File('$fonts/$f').readAsBytes());
    final roboto = FontLoader('Roboto')
      ..addFont(file('roboto-regular.ttf'))
      ..addFont(file('roboto-medium.ttf'))
      ..addFont(file('roboto-bold.ttf'));
    await roboto.load();
    await (FontLoader('MaterialIcons')
          ..addFont(file('materialicons-regular.otf')))
        .load();
  });

  setUp(() async {
    world = World();
    await world.install();
    Store.override = Store.googlePlay;
    billing = FakeBilling(world: world);
    BillingService.instance = billing;
    appState = OpenState();
    await signIn('page-${n++}');
    await AccessService.instance.loadKept();
  });
  tearDown(() => Store.override = null);

  Future<void> show(WidgetTester t, Widget home, {Size size = const Size(393, 852)}) async {
    t.view
      ..devicePixelRatio = 1
      ..physicalSize = size;
    addTearDown(t.view.reset);
    final base = const CryptKeepApp().themeForTesting;
    // Buttons name no font of their own; on a device they get the system's.
    final button = base.elevatedButtonTheme.style!;
    final theme = base.copyWith(
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: button.copyWith(
          textStyle: WidgetStatePropertyAll(
              button.textStyle!.resolve({})!.copyWith(fontFamily: 'Roboto')),
        ),
      ),
    );
    await t.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot'),
        child: ChangeNotifierProvider<AppState>.value(
          value: appState,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: theme,
            home: home,
          ),
        ),
      ),
    );
    if (shots != null) {
      await t.runAsync(() => precacheImage(
          const AssetImage('assets/icon.png'), t.element(find.byType(MaterialApp))));
    }
    await t.pumpAndSettle(const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate, const Duration(seconds: 5));
  }

  Future<void> shoot(WidgetTester t, String name) async {
    if (shots == null) return;
    final b = t.renderObject<RenderRepaintBoundary>(find.byKey(const ValueKey('shot')));
    await t.runAsync(() async {
      final image = await b.toImage(pixelRatio: 2);
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      File('$shots/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
    });
  }

  const vault = Scaffold(body: Center(child: Text('THE VAULT')));
  const gate = VaultGate(vault: vault);

  /// No text cut off: every line of text got the width it needs.
  void nothingCut(WidgetTester t) {
    for (final p in t.renderObjectList<RenderParagraph>(find.byType(RichText))) {
      expect(p.didExceedMaxLines, isFalse, reason: p.text.toPlainText());
      if (p.maxLines == 1) {
        expect(p.getMaxIntrinsicWidth(double.infinity), lessThanOrEqualTo(p.size.width + .5),
            reason: p.text.toPlainText());
      }
    }
  }

  final sizes = {
    '360': const Size(360, 740),
    '375': const Size(375, 667),
    '390': const Size(390, 844),
    '402': const Size(402, 874),
    '440': const Size(440, 956),
    'windows': const Size(1000, 720),
  };

  for (final store in [Store.googlePlay, Store.appGallery, Store.microsoft, Store.apple]) {
    testWidgets('every page at every width: ${store.name}', (t) async {
      Store.override = store;
      for (final s in sizes.entries) {
        if (store == Store.microsoft && s.key != 'windows') continue;
        final now = DateTime.now().millisecondsSinceEpoch;
        final pages = {
          PlanPage.start: const AccessRecord(),
          PlanPage.ended: const AccessRecord(trialStartMs: day),
          PlanPage.offer: AccessRecord(trialStartMs: now - 2 * day),
        };
        for (final p in pages.entries) {
          AccessService.instance.setForTesting(p.value);
          await show(t, PremiumScreen(key: UniqueKey(), page: p.key), size: s.value);
          expect(t.takeException(), isNull);
          nothingCut(t);
          final button = t.getRect(find.byType(ElevatedButton));
          expect(button.bottom, lessThan(s.value.height));
          await shoot(t, '${store.name}-${p.key.name}-${s.key}');
        }
      }
    });
  }

  testWidgets('start: the trial opens the vault, then the offer comes once', (t) async {
    await show(t, gate);
    expect(find.text('THE VAULT'), findsNothing);
    expect(find.text('Try CryptKeep free\u00a0for\u00a015\u00a0days'), findsOneWidget);
    await t.tap(find.text('Start Free Trial'));
    await t.pumpAndSettle();
    expect(find.text('THE VAULT'), findsOneWidget);
    expect(find.byType(PremiumScreen), findsNothing);

    // Next launch.
    AccessService.instance.offerShown = false;
    await show(t, const SizedBox());
    await show(t, gate);
    expect(find.text('15 days left in your free trial'), findsOneWidget);
    await t.tap(find.byTooltip('Not Now'));
    await t.pumpAndSettle();
    expect(find.text('THE VAULT'), findsOneWidget);
  });

  testWidgets('start: offline says so and stays', (t) async {
    world.online = false;
    billing.reachable = false;
    await show(t, gate);
    await t.tap(find.text('Start Free Trial'));
    await t.pumpAndSettle();
    expect(find.textContaining("Can't start your free trial"), findsOneWidget);
    expect(find.text('THE VAULT'), findsNothing);
    await shoot(t, 'start-offline');
  });

  Future<void> lock(WidgetTester t) async {
    await AccessService.instance.refresh();
    await AccessService.instance.startTrial();
    world.now += 16 * day;
    await show(t, gate);
    expect(find.text('Your free trial has ended'), findsOneWidget);
    expect(find.text('THE VAULT'), findsNothing);
    expect(find.byTooltip('Not Now'), findsNothing);
  }

  testWidgets('ended: yearly is picked, monthly can be, and paying opens it', (t) async {
    await lock(t);
    expect(find.text('Subscribe for €9.99 a year'), findsOneWidget);
    await t.tap(find.text('MONTHLY'));
    await t.pumpAndSettle();
    await shoot(t, 'ended-monthly');
    await t.tap(find.text('Subscribe for €1.99 a month'));
    await t.pumpAndSettle();
    expect(billing.bought, kProductIdMonthly);
    expect(find.text('THE VAULT'), findsOneWidget);
  });

  testWidgets('ended: every answer that is not a payment keeps it shut', (t) async {
    await lock(t);
    for (final (outcome, says) in [
      (BuyOutcome.canceled, 'Purchase canceled.'),
      (BuyOutcome.pending, 'waiting for Google Play'),
      (BuyOutcome.unconfirmed, 'Press Restore Purchases'),
      (BuyOutcome.unreachable, "Can't connect to Google Play"),
      (BuyOutcome.failed, 'did not go through'),
    ]) {
      billing.outcome = outcome;
      await t.tap(find.byType(ElevatedButton));
      await t.pumpAndSettle();
      expect(find.textContaining(says), findsOneWidget);
      expect(find.text('THE VAULT'), findsNothing);
      nothingCut(t);
    }
    await shoot(t, 'ended-message');
  });

  testWidgets('ended: restore with nothing, with no store, and with a plan', (t) async {
    await lock(t);
    await t.tap(find.text('Restore Purchases'));
    await t.pumpAndSettle();
    expect(find.text('No subscription found for this Google account.'), findsOneWidget);
    billing.reachable = false;
    await t.tap(find.text('Restore Purchases'));
    await t.pumpAndSettle();
    expect(find.textContaining("Can't connect to Google Play"), findsOneWidget);
    billing
      ..reachable = true
      ..owned = true;
    await t.tap(find.text('Restore Purchases'));
    await t.pumpAndSettle();
    expect(find.text('THE VAULT'), findsOneWidget);
  });

  testWidgets('ended: no prices, then Try Again brings them', (t) async {
    billing.reachable = false;
    await lock(t);
    expect(find.text('YEARLY'), findsNothing);
    expect(find.textContaining('€'), findsNothing);
    await t.tap(find.text('Try Again'));
    await t.pumpAndSettle();
    expect(find.textContaining("Can't connect to Google Play"), findsOneWidget);
    await shoot(t, 'ended-offline');
    billing.reachable = true;
    await t.tap(find.text('Try Again'));
    await t.pumpAndSettle();
    expect(find.text('YEARLY'), findsOneWidget);
  });

  testWidgets('Android back does not get past the lock', (t) async {
    await lock(t);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('THE VAULT'), findsNothing);
  });

  testWidgets('the trial ends while the vault is open', (t) async {
    await AccessService.instance.refresh();
    await AccessService.instance.startTrial();
    await show(t, gate);
    expect(find.text('THE VAULT'), findsOneWidget);
    // A page of the app is open on top.
    t.state<NavigatorState>(find.byType(Navigator)).push(
          MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('ENTRY'))),
        );
    await t.pumpAndSettle();
    world.now += 16 * day;
    await AccessService.instance.refresh();
    await t.pumpAndSettle();
    expect(find.text('ENTRY'), findsNothing);
    expect(find.text('Your free trial has ended'), findsOneWidget);
  });

  testWidgets('auto-lock on the purchase page asks for the password again', (t) async {
    await lock(t);
    appState.close();
    for (var i = 0; i < 5; i++) {
      await t.pump(const Duration(milliseconds: 200));
    }
    expect(find.byType(UnlockScreen), findsOneWidget);
  });

  testWidgets('subscribed: manage goes to the store', (t) async {
    AccessService.instance.setForTesting(
      AccessRecord(subscribedUntilMs: DateTime.now().millisecondsSinceEpoch + 9 * day),
    );
    for (final s in ['360', '440', 'windows']) {
      await show(t, PremiumScreen(key: UniqueKey()), size: sizes[s]!);
      expect(t.takeException(), isNull);
      nothingCut(t);
      await shoot(t, 'subscribed-$s');
    }
    await t.tap(find.text('Manage Subscription'));
    await t.pumpAndSettle();
    expect(billing.managed, 1);
  });

  testWidgets('the web sells nothing', (t) async {
    Store.override = Store.none;
    await show(t, const PremiumScreen());
    expect(find.byType(ElevatedButton), findsNothing);
    expect(find.textContaining('€'), findsNothing);
    await shoot(t, 'web');
  });
}
