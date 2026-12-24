import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:cryptkeep/app.dart';
import 'package:cryptkeep/providers/app_state.dart';
import 'package:cryptkeep/screens/auth/register_screen.dart';
import 'package:cryptkeep/screens/vault/add_edit_entry_screen.dart';
import 'package:cryptkeep/screens/vault/entry_detail_screen.dart';
import 'package:cryptkeep/screens/vault/password_health_screen.dart';
import 'package:cryptkeep/screens/vault/vault_gate.dart';
import 'package:cryptkeep/screens/vault/vault_screen.dart';
import 'package:cryptkeep/services/access_service.dart';
import 'package:cryptkeep/services/billing_service.dart';
import 'package:cryptkeep/services/store.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'support/fakes.dart';
import 'support/pretend_server.dart';

/// Set STORE_SHOTS to a folder to write the store screenshots.
final out = Platform.environment['STORE_SHOTS'];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late World world;
  late PretendServer server;

  setUpAll(() async {
    Future<ByteData> file(String f) async =>
        ByteData.sublistView(await File(f).readAsBytes());
    Future<void> family(String name, List<String> files) {
      final l = FontLoader(name);
      for (final f in files) {
        if (File(f).existsSync()) l.addFont(file(f));
      }
      return l.load();
    }

    await (FontLoader('Roboto')
          ..addFont(flutterFont('roboto-regular.ttf'))
          ..addFont(flutterFont('roboto-medium.ttf'))
          ..addFont(flutterFont('roboto-bold.ttf')))
        .load();
    await (FontLoader('MaterialIcons')
          ..addFont(flutterFont('materialicons-regular.otf')))
        .load();
    const w = 'C:/Windows/Fonts';
    await family('Segoe UI', ['$w/segoeui.ttf', '$w/seguisb.ttf', '$w/segoeuib.ttf']);
    await family('monospace', ['$w/consola.ttf']);
  });

  setUp(() async {
    world = World();
    await world.install();
    server = PretendServer();
    await startSupabase();
    accountServer = server.client;
    Store.override = Store.googlePlay;
    BillingService.instance = FakeBilling(world: world);
  });
  tearDown(() {
    Store.override = null;
    accountServer = null;
  });

  /// Buttons name no font of their own; on a device they get the system's.
  ThemeData theme(String font) {
    final t = const CryptKeepApp().themeForTesting;
    final style = t.elevatedButtonTheme.style!;
    return t.copyWith(
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: style.copyWith(
          textStyle: WidgetStatePropertyAll(
              style.textStyle!.resolve({})!.copyWith(fontFamily: font)),
        ),
      ),
    );
  }

  /// Real time goes by (the key derivation runs outside the test's clock).
  Future<void> settle(WidgetTester t, Finder until) async {
    for (var i = 0; i < 100 && until.evaluate().isEmpty; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await t.pump(const Duration(milliseconds: 400));
      // Button text falls back to the test's own, far wider letters here.
      final e = t.takeException();
      if (e != null) expect('$e', contains('overflowed by 2.0 pixels'));
    }
    expect(until, findsWidgets,
        reason: '${server.asked}\non screen: ${t.widgetList<Text>(find.byType(Text)).map((x) => x.data).join(' | ')}');
    await t.pump(const Duration(milliseconds: 500));
  }

  testWidgets('sign up, sign in, trial, save a password, trial over, subscribe', (t) async {
    t.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(480, 960);
    addTearDown(t.view.reset);
    final app = AppState();
    await t.pumpWidget(ChangeNotifierProvider<AppState>.value(
        value: app, child: const CryptKeepApp()));
    await settle(t, find.text('Sign In'));
    await t.tap(find.text('Create one'));
    await t.pump(const Duration(seconds: 1));
    await t.pump(const Duration(seconds: 1));

    const master = 'Correct-Horse-7-Battery!';
    final fields = find.descendant(
        of: find.byType(RegisterScreen), matching: find.byType(TextFormField));
    await t.enterText(fields.at(0), 'ana@example.com');
    await t.enterText(fields.at(1), master);
    await t.enterText(fields.at(2), master);
    await t.pump();
    final create = find.text('Create Vault');
    await t.ensureVisible(create);
    await t.tap(create);
    await settle(t, find.text('Check your email'));
    // The server never sees the master password.
    expect(jsonEncode(server.user), isNot(contains(master)));
    await t.tap(find.text('OK'));
    await t.pump(const Duration(seconds: 1));
    await t.pump(const Duration(seconds: 1));

    await t.enterText(find.byType(TextFormField).at(0), 'ana@example.com');
    await t.enterText(find.byType(TextFormField).at(1), master);
    await t.tap(find.text('Sign In'));
    await settle(t, find.text('Start Free Trial'));
    expect(find.byType(VaultScreen), findsNothing);
    await t.tap(find.text('Start Free Trial'));
    await settle(t, find.text('Tap + to add your first password.'));

    await t.tap(find.byIcon(Icons.add));
    await t.pump(const Duration(seconds: 1));
    await t.pump(const Duration(seconds: 1));
    await t.enterText(find.byType(TextFormField).at(0), 'Bank');
    await t.enterText(find.byType(TextFormField).at(1), 'ana');
    await t.enterText(find.byType(TextFormField).at(2), 'S3cret!pass');
    await t.tap(find.text('Save'));
    await settle(t, find.text('Bank'));
    final stored = jsonEncode(server.tables['vault_entries']);
    expect(server.tables['vault_entries'], hasLength(1));
    expect(stored, isNot(contains('S3cret!pass')));
    expect(stored, isNot(contains('Bank')));

    // Sixteen days later the vault is closed until there is a subscription.
    world.now += 16 * Duration.millisecondsPerDay;
    await t.runAsync(() => AccessService.instance.refresh());
    await t.pump(const Duration(seconds: 1));
    await t.pump(const Duration(seconds: 1));
    expect(find.byType(VaultScreen), findsNothing);
    expect(find.textContaining('ended'), findsWidgets);
    world.until = world.now + 30 * Duration.millisecondsPerDay;
    await t.runAsync(() => AccessService.instance.refresh());
    await settle(t, find.text('Bank'));

    app.lock();
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(minutes: 6));
  });

  testWidgets('store screenshots', skip: out == null, (t) async {
    final vaultKey = Uint8List.fromList(List.generate(32, (i) => i * 7 % 256));
    await signIn('user-1');
    world.until = world.now + 300 * Duration.millisecondsPerDay;
    final entries = server.fill(vaultKey);
    final app = AppState();
    await t.runAsync(() => app.unlock(vaultKey));
    await t.runAsync(() => AccessService.instance.loadKept());
    await t.runAsync(() => AccessService.instance.refresh());
    debugDisableShadows = false;

    final key = GlobalKey();
    for (final s in const [
      ('Microsoft Store 1920x1080', Size(1920, 1080), 1.35, true),
      ('Phone screenshots 1080x1920', Size(1080, 1920), 2.4, false),
      ('7-inch tablet screenshots 1152x2048', Size(1152, 2048), 1.92, false),
      ('10-inch tablet screenshots 2560x1440', Size(2560, 1440), 1.8, false),
      ('Desktop screenshots 1920x1080', Size(1920, 1080), 1.35, false),
      ('Foldable screenshots 2160x1620', Size(2160, 1620), 2.0, false),
    ]) {
      final (folder, size, dpr, windows) = s;
      debugDefaultTargetPlatformOverride =
          windows ? TargetPlatform.windows : TargetPlatform.android;
      Store.override = windows ? Store.microsoft : Store.googlePlay;
      t.view
        ..devicePixelRatio = dpr
        ..physicalSize = size;
      Future<void> page(String name, Widget home, {Future<void> Function()? then}) async {
        await t.pumpWidget(RepaintBoundary(
          key: key,
          child: ChangeNotifierProvider<AppState>.value(
            value: app,
            child: MaterialApp(
              key: UniqueKey(),
              debugShowCheckedModeBanner: false,
              theme: theme(windows ? 'Segoe UI' : 'Roboto'),
              home: home,
            ),
          ),
        ));
        for (var i = 0; i < 8; i++) {
          await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
          await t.pump(const Duration(milliseconds: 300));
        }
        if (then != null) await then();
        final err = t.takeException();
        if (err is Error) debugPrint("$err\n${err.stackTrace}");
        expect(err, isNull);
        final b = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        await t.runAsync(() async {
          final image = await b.toImage(pixelRatio: dpr);
          final png = await image.toByteData(format: ui.ImageByteFormat.png);
          Directory('$out/$folder').createSync(recursive: true);
          File('$out/$folder/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
        });
      }

      await page('01 Your vault', const VaultGate());
      await page('02 A login and its two-factor code',
          EntryDetailScreen(entry: entries[3]));
      await page('03 Generate a password', const AddEditEntryScreen(), then: () async {
        await t.tap(find.byIcon(Icons.auto_awesome));
        await t.pump(const Duration(seconds: 1));
        await t.pump(const Duration(seconds: 1));
        expect(find.text('Regenerate'), findsOneWidget);
    await t.pump(const Duration(seconds: 1));
      });
      await page('04 Password health', PasswordHealthScreen(entries: entries));
    }
    debugDefaultTargetPlatformOverride = null;
    debugDisableShadows = true;
    app.lock();
    t.view.reset();
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(minutes: 6));
  });
}

