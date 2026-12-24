import 'package:flutter/foundation.dart';

import '../config.dart';

/// Where this copy of CryptKeep was installed from, which decides who takes
/// the money and how long the free trial runs.
enum Store {
  googlePlay('Google Play', 15),
  appGallery('AppGallery', 7),
  amazon('the Amazon Appstore', 7),
  microsoft('Microsoft Store', 7),

  /// The App Store runs the 7 free days itself, as the subscription's
  /// introductory offer. The app keeps no trial of its own there.
  apple('App Store', 7),

  /// The web app, and builds that sell nothing. No trial and no lock.
  none('', 0);

  const Store(this.label, this.trialDays);

  final String label;

  /// 15 on Google Play so the trial outlasts Google's 14-day closed test.
  final int trialDays;

  /// The AppGallery build is made with --dart-define=STORE=huawei and
  /// CRYPTKEEP_STORE=huawei (android/app/build.gradle.kts), the Amazon
  /// Appstore build with amazon in both.
  static const _define = String.fromEnvironment('STORE');

  @visibleForTesting
  static Store? override;

  static Store get current {
    if (override != null) return override!;
    if (kIsWeb || kProIncluded) return none;
    return switch (defaultTargetPlatform) {
      TargetPlatform.android => switch (_define) {
          'huawei' => appGallery,
          'amazon' => amazon,
          _ => googlePlay,
        },
      TargetPlatform.windows => microsoft,
      TargetPlatform.iOS || TargetPlatform.macOS => apple,
      _ => none,
    };
  }
}
