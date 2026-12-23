package com.eerie.cryptkeep

import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.plugin.common.BinaryMessenger

/// Google Play purchases go through the in_app_purchase plugin, so there is
/// nothing to do here. The AppGallery build uses src/huawei instead.
class StoreBridge(@Suppress("UNUSED_PARAMETER") activity: FlutterFragmentActivity) {
    fun onCreate() {}
    fun register(@Suppress("UNUSED_PARAMETER") messenger: BinaryMessenger) {}
}
