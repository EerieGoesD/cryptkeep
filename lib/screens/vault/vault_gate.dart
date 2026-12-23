import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../providers/app_state.dart';
import '../../services/access_service.dart';
import '../../services/store.dart';
import 'premium_screen.dart';
import 'unlock_screen.dart';
import 'vault_screen.dart';

/// Stands in front of the vault once it is unlocked: the vault during the free
/// trial and with a subscription, otherwise the page that starts the trial or
/// the one that says it has ended.
class VaultGate extends StatefulWidget {
  const VaultGate({super.key, this.vault = const VaultScreen()});

  final Widget vault;

  @override
  State<VaultGate> createState() => _VaultGateState();
}

class _VaultGateState extends State<VaultGate> with WidgetsBindingObserver {
  final _access = AccessService.instance;
  Timer? _timer;

  /// True once this launch's look at the account, the trial server and the
  /// store has come back, answered or not. A page with no way out waits for
  /// it, so it never flashes up for someone who pays.
  bool _settled = false;
  bool _wasAllowed = false;
  DateTime _lastLook = DateTime.now();

  @override
  void initState() {
    super.initState();
    if (Store.current == Store.none) return;
    WidgetsBinding.instance.addObserver(this);
    _access.addListener(_changed);
    _timer = Timer.periodic(const Duration(minutes: 1), (_) => _access.tick());
    _look();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _access.removeListener(_changed);
    _timer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Back from the store's screens, or from anywhere after a while.
    if (state != AppLifecycleState.resumed) return;
    if (_access.subscribed &&
        DateTime.now().difference(_lastLook) < const Duration(minutes: 10)) {
      return;
    }
    _look();
  }

  Future<void> _look() async {
    _lastLook = DateTime.now();
    await _access.loadKept();
    if (mounted) setState(() {});
    await _access.refresh();
    if (!mounted) return;
    setState(() => _settled = true);
    _offerOnce();
  }

  /// Once per launch while the trial runs: the page to subscribe, with a cross.
  void _offerOnce() {
    if (_access.offerShown || _access.state != AccessState.trial) return;
    _access.offerShown = true;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => const PremiumScreen(),
      ),
    );
  }

  void _changed() {
    if (!mounted) return;
    // The trial ended with an entry or a setting open: back to the lock.
    if (_wasAllowed && !_access.allowed && _settled) {
      Navigator.of(context).popUntil((r) => r.isFirst);
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    _wasAllowed = _access.allowed;
    if (_access.allowed) return widget.vault;

    // The vault screen watches the auto-lock itself; these pages do it here.
    if (!context.watch<AppState>().isUnlocked) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(builder: (_) => const UnlockScreen()),
          (_) => false,
        );
      });
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (!_settled) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final page = _access.state == AccessState.ended
        ? PlanPage.ended
        : PlanPage.start;
    return PremiumScreen(key: ValueKey(page), page: page);
  }
}
