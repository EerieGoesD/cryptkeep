import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app.dart';
import '../../config.dart';
import '../../providers/app_state.dart';
import '../../services/access_service.dart';
import '../../services/billing_service.dart';
import '../../services/store.dart';
import '../../services/vault_service.dart';
import 'export_vault.dart';
import 'settings_screen.dart';

/// Which of the purchase pages this is. One layout, filled in three ways
/// (app_related/android/android_user-experience.txt, THE PURCHASE SCREENS).
enum PlanPage {
  /// The trial was never started. No way out.
  start,

  /// The trial is over and nothing is paid. No way out.
  ended,

  /// Opened from the app, or once per launch during the trial. Has a cross.
  offer,
}

const _bg = Color(0xFF0A0A12);
const _card = Color(0xFF1A1A2E);
const _primary = Color(0xFF8B5CF6);
const _light = Color(0xFFB79CFB);
const _text = Color(0xFFE2E8F0);
const _muted = Color(0xFF94A3B8);
const _line = Color(0xFF2A2A3E);
const _danger = Color(0xFFFF6B8A);

class PremiumScreen extends StatefulWidget {
  const PremiumScreen({super.key, this.page = PlanPage.offer});

  final PlanPage page;

  @override
  State<PremiumScreen> createState() => _PremiumScreenState();
}

class _PremiumScreenState extends State<PremiumScreen> {
  List<Plan> _plans = const [];
  bool _loaded = false;
  String _picked = kProductIdYearly;
  bool _busy = false;
  String? _message;
  bool _note = false;

  Store get _store => Store.current;
  bool get _apple => _store == Store.apple;

  String get _unreachable =>
      "Can't connect to ${_apple ? 'the App Store' : _store == Store.microsoft ? 'the Microsoft Store' : _store.label}. "
      'Check your internet connection and try again.';

  @override
  void initState() {
    super.initState();
    AccessService.instance.addListener(_changed);
    if (_store != Store.none) _loadPlans();
  }

  @override
  void dispose() {
    AccessService.instance.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _say(String? text, {bool note = false}) {
    if (!mounted) return;
    setState(() {
      _message = text;
      _note = note;
    });
  }

  Future<void> _loadPlans() async {
    try {
      final plans = await BillingService.instance.plans();
      if (!mounted) return;
      setState(() {
        _plans = plans;
        _loaded = true;
        if (plans.isNotEmpty && !plans.any((p) => p.id == _picked)) {
          _picked = plans.first.id;
        }
      });
    } catch (e) {
      debugPrint('Plans: $e');
      if (mounted) setState(() => _loaded = true);
    }
  }

  /// One job at a time: the buttons are off while it runs.
  Future<void> _run(Future<void> Function() job) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await job();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _startTrial() => _run(() async {
        try {
          await AccessService.instance.startTrial();
        } catch (e) {
          debugPrint('Trial: $e');
          _say("Can't start your free trial. Check your internet connection "
              'and try again.');
        }
      });

  Future<void> _subscribe() => _run(() async {
        if (_plans.isEmpty) {
          await _loadPlans();
          if (_plans.isEmpty) _say(_unreachable);
          return;
        }
        final outcome = await BillingService.instance.buy(_picked);
        switch (outcome) {
          case BuyOutcome.subscribed:
            if (mounted && widget.page == PlanPage.offer) {
              Navigator.of(context).pop();
            }
          case BuyOutcome.canceled:
            _say('Purchase canceled.', note: true);
          case BuyOutcome.pending:
            _say('Your purchase is waiting for ${_store.label}.', note: true);
          case BuyOutcome.unconfirmed:
            _say('Your payment went through, but it could not be checked yet. '
                'Press Restore Purchases in a moment.');
          case BuyOutcome.unreachable:
            _say(_unreachable);
          case BuyOutcome.failed:
            _say('The purchase did not go through. Try again.');
        }
      });

  Future<void> _restore() => _run(() async {
        try {
          final found = await BillingService.instance.sync(strict: true);
          final open = await AccessService.instance.reloadAccount();
          if (!mounted) return;
          if (found || open) {
            if (widget.page == PlanPage.offer) Navigator.of(context).pop();
            return;
          }
          _say(
            'No subscription found for this ${switch (_store) {
              Store.googlePlay => 'Google account',
              Store.appGallery => 'HUAWEI ID',
              Store.amazon => 'Amazon account',
              Store.apple => 'Apple ID',
              _ => 'Microsoft account',
            }}.',
            note: true,
          );
        } catch (_) {
          _say(_unreachable);
        }
      });

  Future<void> _export() => _run(() async {
        final state = context.read<AppState>();
        if (!state.isUnlocked) return;
        try {
          final entries = await VaultService.fetchAll(state.encryptionKey);
          if (!mounted) return;
          final said = await exportVault(context, entries, state.categories);
          if (said != null) _say(said, note: true);
        } catch (_) {
          _say("Can't load your vault. Check your internet connection and try "
              'again.');
        }
      });

  @override
  Widget build(BuildContext context) {
    if (_store == Store.none) return _plain(_webBody());
    if (AccessService.instance.subscribed) return _plain(_subscribedBody());
    final page = widget.page;
    // The App Store's free days come with the subscription, so its first page
    // already shows the plans.
    final startsHere = page == PlanPage.start && !_apple;

    return Scaffold(
      backgroundColor: _bg,
      body: Container(
        decoration: const BoxDecoration(
          gradient: RadialGradient(
            center: Alignment(0, -1.1),
            radius: 1.1,
            colors: [Color(0x298B5CF6), Color(0x008B5CF6)],
          ),
        ),
        child: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SizedBox(
                            height: page == PlanPage.offer ? 48 : 16,
                            child: page == PlanPage.offer
                                ? Align(
                                    alignment: Alignment.centerLeft,
                                    child: Transform.translate(
                                      offset: const Offset(-12, 0),
                                      child: IconButton(
                                        icon: const Icon(Icons.close,
                                            color: _muted),
                                        tooltip: 'Not Now',
                                        onPressed: () =>
                                            Navigator.of(context).pop(),
                                      ),
                                    ),
                                  )
                                : null,
                          ),
                          // A short screen gives the room to the plans.
                          if (startsHere ||
                              MediaQuery.sizeOf(context).height >= 700) ...[
                            _hero(),
                            const SizedBox(height: 14),
                          ],
                          _title(_titleText()),
                          const SizedBox(height: 6),
                          _lineText(_subtitle()),
                          const SizedBox(height: 16),
                          _benefits(),
                          const SizedBox(height: 16),
                          if (startsHere) _timeline() else _planBoxes(),
                          const SizedBox(height: 8),
                        ],
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                    child: _foot(startsHere),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  String _titleText() {
    if (_apple && widget.page == PlanPage.start) return 'CryptKeep';
    switch (widget.page) {
      case PlanPage.start:
        // Kept together, so a narrow phone breaks it after the name.
        return 'Try CryptKeep free\u00a0for\u00a0${_store.trialDays}\u00a0days';
      case PlanPage.ended:
        return 'Your free trial has ended';
      case PlanPage.offer:
        final d = AccessService.instance.daysLeft;
        return d > 0
            ? '$d ${d == 1 ? 'day' : 'days'} left in your free trial'
            : 'Subscribe to CryptKeep';
    }
  }

  String _subtitle() => switch (widget.page) {
        PlanPage.start => _apple
            ? 'Your passwords, encrypted on your device.'
            : 'Every feature included. No card needed.',
        PlanPage.ended =>
          'Subscribe to open your vault. Your passwords are safe, right where '
              'you left them.',
        PlanPage.offer => 'Subscribe now and keep your vault open.',
      };

  Widget _hero() => Center(
        child: Container(
          width: 80,
          height: 80,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            boxShadow: const [
              BoxShadow(
                color: Color(0x598B5CF6),
                blurRadius: 30,
                offset: Offset(0, 10),
              ),
            ],
          ),
          child: Image.asset('assets/icon.png', excludeFromSemantics: true),
        ),
      );

  Widget _title(String text) => Text(
        text,
        textAlign: TextAlign.center,
        style: const TextStyle(
          fontSize: 25,
          height: 1.2,
          fontWeight: FontWeight.bold,
          color: _text,
        ),
      );

  Widget _lineText(String text) => Text(
        text,
        textAlign: TextAlign.center,
        style: const TextStyle(fontSize: 15, height: 1.4, color: _muted),
      );

  List<String> get _benefitLines => [
        'Unlimited passwords, encrypted',
        if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android)
          'Autofill in apps and websites'
        else
          'Synced across your devices',
        'Two-factor codes built in',
        'Finds weak and leaked passwords',
      ];

  Widget _benefits() => Container(
        decoration: BoxDecoration(
          color: _card,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          children: [
            for (final (i, b) in _benefitLines.indexed)
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                decoration: BoxDecoration(
                  border: i == 0
                      ? null
                      : const Border(top: BorderSide(color: _line)),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 24,
                      height: 24,
                      decoration: const BoxDecoration(
                        color: Color(0x298B5CF6),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(Icons.check, size: 15, color: _light),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        b,
                        style: const TextStyle(fontSize: 14.5, color: _text),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      );

  String? _price(String id) {
    for (final p in _plans) {
      if (p.id == id) return p.price;
    }
    return null;
  }

  Widget _timeline() {
    final month = _price(kProductIdMonthly), year = _price(kProductIdYearly);
    final after = month != null && year != null
        ? '$month a month or $year a year to keep using CryptKeep. You choose.'
        : 'A monthly or yearly subscription to keep using CryptKeep. You '
            'choose.';
    final steps = [
      ('Today', 'Every feature, free.'),
      ('Day ${_store.trialDays}', 'The free trial ends. Nothing is charged.'),
      ('After that', after),
    ];
    return Column(
      children: [
        for (final (i, s) in steps.indexed)
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: 30,
                  child: Column(
                    children: [
                      const SizedBox(height: 3),
                      Container(
                        width: 14,
                        height: 14,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: i == 0 ? _primary : _bg,
                          border: Border.all(
                            color: i == 0 ? _primary : const Color(0xFF55556B),
                            width: 2,
                          ),
                        ),
                      ),
                      if (i < steps.length - 1)
                        Expanded(
                          child: Container(
                            width: 2,
                            color: const Color(0xFF3A3A52),
                          ),
                        ),
                    ],
                  ),
                ),
                Expanded(
                  child: Padding(
                    padding:
                        EdgeInsets.only(bottom: i < steps.length - 1 ? 9 : 0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          s.$1,
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: _text,
                          ),
                        ),
                        Text(
                          s.$2,
                          style: const TextStyle(
                            fontSize: 14,
                            height: 1.35,
                            color: _muted,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _planBoxes() {
    if (_plans.isEmpty) {
      return SizedBox(
        height: 60,
        child: _loaded
            ? null
            : const Center(
                child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
      );
    }
    return Column(
      children: [
        for (final p in _plans)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _planBox(p),
          ),
      ],
    );
  }

  Widget _planBox(Plan p) {
    final yearly = p.id == kProductIdYearly;
    final on = p.id == _picked;
    return Semantics(
      inMutuallyExclusiveGroup: true,
      selected: on,
      button: true,
      child: Material(
        color: on ? const Color(0x298B5CF6) : Colors.transparent,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: _busy ? null : () => setState(() => _picked = p.id),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: on ? _primary : _line, width: 2),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        yearly ? 'YEARLY' : 'MONTHLY',
                        style: const TextStyle(
                          fontSize: 12,
                          letterSpacing: 1,
                          fontWeight: FontWeight.bold,
                          color: _light,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        yearly ? 'Renews every year' : 'Renews every month',
                        style: const TextStyle(fontSize: 13, color: _text),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Text(
                  p.price,
                  style: const TextStyle(
                    fontSize: 24,
                    fontWeight: FontWeight.bold,
                    color: _text,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Pinned under the scrolling part, so a message never moves the button.
  Widget _foot(bool startsHere) {
    // Locked out: the passwords and the account stay within reach.
    final locked = widget.page != PlanPage.offer && !startsHere;
    final oneRow = locked && MediaQuery.sizeOf(context).width >= 600;
    final price = _price(_picked);
    final label = startsHere
        ? 'Start Free Trial'
        : price != null
            ? 'Subscribe for $price a ${_picked == kProductIdYearly ? 'year' : 'month'}'
            : _loaded
                ? 'Try Again'
                : 'Subscribe';
    final cancelIn = switch (_store) {
      Store.apple => "your Apple ID's subscription settings",
      Store.microsoft => 'your Microsoft account',
      Store.amazon => 'your Amazon account',
      _ => _store.label,
    };
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          constraints: const BoxConstraints(minHeight: 24),
          alignment: Alignment.center,
          padding: const EdgeInsets.only(bottom: 6),
          child: Text(
            _message ?? '',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13,
              height: 1.35,
              color: _note ? _muted : _danger,
            ),
          ),
        ),
        SizedBox(
          height: 52,
          child: ElevatedButton(
            onPressed: _busy ? null : (startsHere ? _startTrial : _subscribe),
            style: ElevatedButton.styleFrom(
              backgroundColor: _primary,
              disabledBackgroundColor: const Color(0x998B5CF6),
              disabledForegroundColor: Colors.white,
              shape: const StadiumBorder(),
              elevation: 0,
            ),
            child: Text(
              label,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          startsHere
              ? 'Nothing is charged automatically.'
              : _apple
                  ? '7 days free for new subscribers, then it renews '
                      'automatically. Cancel any time in $cancelIn.'
                  : 'Renews automatically. Cancel any time in $cancelIn.',
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 12.5, color: _muted),
        ),
        if (!oneRow) _link('Restore Purchases', _restore),
        if (locked)
          Row(
            children: [
              if (oneRow)
                Expanded(child: _link('Restore Purchases', _restore)),
              Expanded(child: _link('Export Passwords', _export)),
              Expanded(
                child: _link(
                  'Settings',
                  () => Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const SettingsScreen()),
                  ),
                ),
              ),
            ],
          ),
        if (_apple)
          Row(
            children: [
              Expanded(
                child: _link(
                  'Terms of Use',
                  () => _open(
                    'https://www.apple.com/legal/internet-services/itunes/dev/stdeula/',
                  ),
                ),
              ),
              Expanded(
                child: _link(
                  'Privacy Policy',
                  () => _open('https://eeriegoesd.com/privacy-policy/cryptkeep/'),
                ),
              ),
            ],
          ),
      ],
    );
  }

  Future<void> _open(String url) =>
      launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);

  Widget _link(String text, VoidCallback onTap) => SizedBox(
        height: 44,
        child: TextButton(
          onPressed: _busy ? null : onTap,
          style: TextButton.styleFrom(
            foregroundColor: _muted,
            padding: const EdgeInsets.symmetric(horizontal: 4),
          ),
          child: Text(
            text,
            maxLines: 1,
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
          ),
        ),
      );

  Widget _plain(List<Widget> body) => Scaffold(
        appBar: AppBar(title: const Text('CryptKeep Pro')),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.all(20),
              children: body,
            ),
          ),
        ),
      );

  List<Widget> _webBody() => [
        _hero(),
        const SizedBox(height: 16),
        _title('CryptKeep Pro'),
        const SizedBox(height: 8),
        _lineText(
          kProIncluded
              ? 'Every feature is included.'
              : 'Pro is sold in the CryptKeep app for Android and Windows. '
                  'Subscribe there with this account and it opens here too.',
        ),
      ];

  List<Widget> _subscribedBody() {
    // Bought in another store: only that store can change or cancel it.
    final source =
        supabase.auth.currentUser?.appMetadata['premium_source'] as String?;
    final here = switch (_store) {
      Store.googlePlay => 'google_play',
      Store.appGallery => 'huawei',
      Store.amazon => 'amazon',
      Store.microsoft => 'microsoft_store',
      _ => 'app_store',
    };
    final elsewhere = source != null && source != here;
    final where = switch (elsewhere ? source : here) {
      'google_play' => 'Google Play',
      'huawei' => 'AppGallery',
      'amazon' => 'the Amazon Appstore',
      'microsoft_store' => 'the Microsoft Store',
      'app_store' => 'the App Store',
      _ => 'another store',
    };
    return [
      _hero(),
      const SizedBox(height: 16),
      _title('You are subscribed'),
      const SizedBox(height: 8),
      _lineText(
        elsewhere
            ? 'Every feature is open. You subscribed through $where: change '
                'or cancel it there.'
            : 'Every feature is open. Your subscription is managed by $where.',
      ),
      const SizedBox(height: 16),
      _benefits(),
      if (!elsewhere) ...[
        const SizedBox(height: 20),
        SizedBox(
          height: 52,
          child: ElevatedButton(
            onPressed: _busy
                ? null
                : () => _run(() async {
                      try {
                        await BillingService.instance.manage();
                      } catch (_) {
                        _say(_unreachable);
                      }
                    }),
            style: ElevatedButton.styleFrom(shape: const StadiumBorder()),
            child: const Text('Manage Subscription'),
          ),
        ),
        if (_message != null) ...[
          const SizedBox(height: 10),
          Text(
            _message!,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 13, color: _danger),
          ),
        ],
      ],
    ];
  }
}
