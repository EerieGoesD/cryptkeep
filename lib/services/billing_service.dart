import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app.dart';
import '../config.dart';
import 'access_service.dart';
import 'ms_store_service.dart';
import 'store.dart';

/// One plan as the store prices it for this person's country.
typedef Plan = ({String id, String price});

enum BuyOutcome {
  subscribed,
  canceled,

  /// Paid with something that clears later. The store tells us when it does.
  pending,

  /// Paid, but our server could not confirm it with the store yet.
  unconfirmed,
  unreachable,
  failed,
}

/// The subscription, bought in whichever store this copy came from:
///   Google Play, App Store   the in_app_purchase plugin
///   AppGallery               HUAWEI IAP (android/app/src/huawei)
///   Amazon Appstore          Amazon's IAP (android/app/src/amazon)
///   Microsoft Store          the add-ons, through windows/runner
/// Every one of them ends the same way: our server asks the store and writes
/// the subscription on the account. The app's own word is never enough.
class BillingService {
  BillingService._();
  static BillingService instance = BillingService._();

  @visibleForTesting
  BillingService.forTesting();

  static const _package = 'com.eerie.cryptkeep';
  static const _huawei = MethodChannel('cryptkeep/huawei');
  static const _amazon = MethodChannel('cryptkeep/amazon');
  static const productIds = {kProductIdMonthly, kProductIdYearly};

  StreamSubscription<List<PurchaseDetails>>? _stream;
  final Map<String, ProductDetails> _products = {};
  Completer<BuyOutcome>? _buying;

  /// The purchases still being checked with the server, and the last answer.
  Future<void> _checking = Future.value();
  bool _confirmed = false;

  void _listen() {
    _stream ??= InAppPurchase.instance.purchaseStream.listen(
      (purchases) =>
          _checking = _checking.then((_) => _onPurchases(purchases)),
      onError: (Object e) => _finish(BuyOutcome.failed),
    );
  }

  void _finish(BuyOutcome outcome) {
    final c = _buying;
    _buying = null;
    if (c != null && !c.isCompleted) c.complete(outcome);
  }

  /// The two plans with the store's own prices. A plan the store does not
  /// return is left out; its price is never made up. Throws when the store
  /// cannot be reached.
  Future<List<Plan>> plans() async {
    switch (Store.current) {
      case Store.googlePlay:
      case Store.apple:
        _listen();
        if (!await InAppPurchase.instance.isAvailable()) {
          throw StateError('store unavailable');
        }
        final r = await InAppPurchase.instance.queryProductDetails(productIds);
        if (r.error != null) throw StateError(r.error!.message);
        for (final p in r.productDetails) {
          _products[p.id] = p;
        }
        return [
          for (final id in productIds)
            if (_products[id] != null) (id: id, price: _products[id]!.price),
        ];
      case Store.appGallery:
      case Store.amazon:
        final channel = Store.current == Store.amazon ? _amazon : _huawei;
        final r = await channel.invokeMapMethod<String, String>('plans') ?? {};
        return [
          for (final id in productIds)
            if ((r[id] ?? '').isNotEmpty) (id: id, price: r[id]!),
        ];
      case Store.microsoft:
        final prices = await Future.wait(productIds.map(MsStoreService.price));
        final ids = productIds.toList();
        return [
          for (var i = 0; i < ids.length; i++)
            if ((prices[i] ?? '').isNotEmpty) (id: ids[i], price: prices[i]!),
        ];
      case Store.none:
        return const [];
    }
  }

  Future<BuyOutcome> buy(String productId) async {
    try {
      switch (Store.current) {
        case Store.googlePlay:
        case Store.apple:
          if (_products[productId] == null) await plans();
          final product = _products[productId];
          if (product == null) return BuyOutcome.unreachable;
          _finish(BuyOutcome.canceled);
          final done = _buying = Completer<BuyOutcome>();
          final opened = await InAppPurchase.instance.buyNonConsumable(
            purchaseParam: PurchaseParam(
              productDetails: product,
              // Ties the purchase to this account in the store's own record.
              applicationUserName: supabase.auth.currentUser?.id,
            ),
          );
          if (!opened) _finish(BuyOutcome.failed);
          return await done.future;
        case Store.appGallery:
          final bought = await _huawei.invokeMapMethod<String, String>(
            'buy',
            {'productId': productId},
          );
          return await _confirmHuawei(bought)
              ? BuyOutcome.subscribed
              : BuyOutcome.unconfirmed;
        case Store.amazon:
          final receipt = await _amazon.invokeMapMethod<String, String>(
            'buy',
            {'productId': productId},
          );
          try {
            return await _confirmAmazon(receipt)
                ? BuyOutcome.subscribed
                : BuyOutcome.unconfirmed;
          } catch (e) {
            debugPrint('Amazon check: $e');
            return BuyOutcome.unconfirmed;
          }
        case Store.microsoft:
          final status = await MsStoreService.purchase(productId);
          switch (status) {
            case 'succeeded' || 'alreadyPurchased':
              // Microsoft's server can be a few seconds behind the purchase.
              for (var i = 0; i < 4; i++) {
                if (await _confirmMicrosoft() != false) break;
                await Future<void>.delayed(const Duration(seconds: 2));
              }
              // Still behind: this PC's answer counts until the next launch.
              if (_microsoftSays == false) _microsoftSays = null;
              return await AccessService.instance.reloadAccount()
                  ? BuyOutcome.subscribed
                  : BuyOutcome.unconfirmed;
            case 'notPurchased':
              return BuyOutcome.canceled;
            case 'networkError' || 'serverError' || 'productNotFound':
              return BuyOutcome.unreachable;
            default:
              return BuyOutcome.failed;
          }
        case Store.none:
          return BuyOutcome.failed;
      }
    } on PlatformException catch (e) {
      _buying = null;
      if ('${e.code} ${e.message}'.toLowerCase().contains('cancel')) {
        return BuyOutcome.canceled;
      }
      return e.code == 'unreachable'
          ? BuyOutcome.unreachable
          : BuyOutcome.failed;
    } catch (e) {
      _buying = null;
      debugPrint('Buy error: $e');
      return BuyOutcome.failed;
    }
  }

  /// Asks the store what this person holds and has the server check it. True
  /// when a running subscription was found and written on the account. Throws
  /// when [strict] and the store did not answer.
  Future<bool> sync({bool strict = false}) async {
    try {
      switch (Store.current) {
        case Store.googlePlay:
        case Store.apple:
          _listen();
          if (!await InAppPurchase.instance.isAvailable()) {
            throw StateError('store unavailable');
          }
          _confirmed = false;
          await InAppPurchase.instance.restorePurchases();
          // The purchases arrive on the stream just after this returns.
          await Future<void>.delayed(
            Duration(milliseconds: Store.current == Store.apple ? 2500 : 600),
          );
          await _checking;
          return _confirmed;
        case Store.appGallery:
          return await _confirmHuawei(
            await _huawei.invokeMapMethod<String, String>('owned'),
          );
        case Store.amazon:
          return await _confirmAmazon(
            await _amazon.invokeMapMethod<String, String>('owned'),
          );
        case Store.microsoft:
          final confirmed = await _confirmMicrosoft();
          return confirmed ?? await activeOnDevice();
        case Store.none:
          return false;
      }
    } catch (e) {
      debugPrint('Store sync: $e');
      if (strict) rethrow;
      return false;
    }
  }

  bool? _microsoftSays;

  /// The Microsoft Store's answer on this PC. Counts only while our server
  /// cannot ask Microsoft itself; once it can, its answer decides.
  Future<bool> activeOnDevice() async {
    if (_microsoftSays == false) return false;
    return MsStoreService.isSubscriptionActive();
  }

  /// The store's own page to change or cancel the subscription.
  Future<void> manage() async {
    if (Store.current == Store.appGallery) {
      await _huawei.invokeMethod<void>('manage');
      return;
    }
    if (Store.current == Store.amazon) {
      await _amazon.invokeMethod<void>('manage');
      return;
    }
    await launchUrl(
      Uri.parse(switch (Store.current) {
        Store.googlePlay =>
          'https://play.google.com/store/account/subscriptions?package=$_package',
        Store.apple => 'https://apps.apple.com/account/subscriptions',
        _ => 'https://account.microsoft.com/services',
      }),
      mode: LaunchMode.externalApplication,
    );
  }

  Future<void> _onPurchases(List<PurchaseDetails> purchases) async {
    for (final p in purchases) {
      if (!productIds.contains(p.productID)) continue;
      switch (p.status) {
        case PurchaseStatus.pending:
          _finish(BuyOutcome.pending);
        case PurchaseStatus.canceled:
          _finish(BuyOutcome.canceled);
        case PurchaseStatus.error:
          _finish(BuyOutcome.failed);
        case PurchaseStatus.purchased:
        case PurchaseStatus.restored:
          bool active;
          try {
            active = await _confirmPlugin(p);
            // Google refunds a purchase nobody acknowledged within 3 days.
            // Only after the server has it, so nothing paid can be lost.
            if (active && p.pendingCompletePurchase) {
              await InAppPurchase.instance.completePurchase(p);
            }
          } catch (e) {
            debugPrint('Subscription check: $e');
            _finish(BuyOutcome.unconfirmed);
            continue;
          }
          if (active) {
            _confirmed = true;
            await AccessService.instance.reloadAccount();
          }
          _finish(active ? BuyOutcome.subscribed : BuyOutcome.unconfirmed);
      }
    }
  }

  Future<Map<dynamic, dynamic>> _server(
    String function,
    Map<String, dynamic> body,
  ) async {
    final r = await supabase.functions
        .invoke(function, body: body)
        .timeout(const Duration(seconds: 20));
    return r.data is Map ? r.data as Map : const {};
  }

  Future<bool> _confirmPlugin(PurchaseDetails p) async {
    final token = p.verificationData.serverVerificationData;
    if (token.isEmpty) throw StateError('no purchase token');
    final r = Store.current == Store.apple
        ? await _server('verify-app-store-purchase', {
            'receiptData': token,
            'productId': p.productID,
          })
        : await _server('verify-google-play-purchase', {
            'packageName': _package,
            'productId': p.productID,
            'purchaseToken': token,
          });
    return r['active'] == true;
  }

  /// [record] is Huawei's signed record of the subscription. The server checks
  /// the signature with this app's key.
  Future<bool> _confirmHuawei(Map<String, String>? record) async {
    if (record == null || (record['data'] ?? '').isEmpty) return false;
    final r = await _server('verify-huawei-purchase', record);
    if (r['active'] != true) return false;
    await AccessService.instance.reloadAccount();
    return true;
  }

  /// [receipt] names the purchase and the Amazon account. The server asks
  /// Amazon about it.
  Future<bool> _confirmAmazon(Map<String, String>? receipt) async {
    if (receipt == null || (receipt['receiptId'] ?? '').isEmpty) return false;
    final r = await _server('verify-amazon-purchase', receipt);
    if (r['active'] != true) return false;
    await AccessService.instance.reloadAccount();
    return true;
  }

  /// Microsoft's answer through our server: true, false, or null while the
  /// server has no key to ask with (or did not answer).
  Future<bool?> _confirmMicrosoft() async {
    try {
      final t = await _server('verify-microsoft-store-purchase', {
        'action': 'ticket',
      });
      final ticket = t['ticket'];
      if (ticket is! String) return null;
      final key = await MsStoreService.customerKey(
        ticket,
        supabase.auth.currentUser?.id ?? '',
      );
      if (key == null) return null;
      final r = await _server('verify-microsoft-store-purchase', {
        'action': 'verify',
        'key': key,
      });
      return _microsoftSays = r['active'] == true;
    } catch (e) {
      debugPrint('Microsoft check: $e');
      return null;
    }
  }
}
