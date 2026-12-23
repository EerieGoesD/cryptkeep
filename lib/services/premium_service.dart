import '../app.dart';
import '../config.dart';
import 'access_service.dart';
import 'store.dart';

class PremiumService {
  /// Whether the extras (two-factor codes, health report, breach checks,
  /// website icons) are open. In the apps the trial and the subscription open
  /// everything. On the web, where nothing is sold, only a subscription bought
  /// in one of the apps does.
  static bool isPremium() {
    if (kProIncluded) return true;
    if (Store.current != Store.none) return AccessService.instance.allowed;
    // Written by our server after it asked the store. Never read from
    // user_metadata: anyone can write their own.
    final until = DateTime.tryParse(
      '${supabase.auth.currentUser?.appMetadata['premium_until']}',
    );
    return until != null && until.isAfter(DateTime.now());
  }
}
