package com.eerie.cryptkeep

import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import com.amazon.device.iap.PurchasingListener
import com.amazon.device.iap.PurchasingService
import com.amazon.device.iap.model.FulfillmentResult
import com.amazon.device.iap.model.ProductDataResponse
import com.amazon.device.iap.model.PurchaseResponse
import com.amazon.device.iap.model.PurchaseUpdatesResponse
import com.amazon.device.iap.model.Receipt
import com.amazon.device.iap.model.UserDataResponse
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.Result
import java.util.Date

/// Amazon's in-app purchase for the Amazon Appstore build (Fire tablets): the
/// CryptKeep subscription, monthly or yearly. It only carries the receipt's id
/// to Dart. Our server asks Amazon about it (supabase/functions/
/// verify-amazon-purchase), so nothing on this tablet decides that someone has
/// paid. Amazon answers every request later, through the listener; the
/// request's id says which call it belongs to.
class StoreBridge(private val activity: FlutterFragmentActivity) : PurchasingListener {
    private val main = Handler(Looper.getMainLooper())

    // Calls waiting for Amazon's answer, by request id. Main thread only.
    private val products = HashMap<String, Result>()
    private val reads = HashMap<String, Read>()

    // The purchase whose Amazon screen is open. One at a time.
    private var buying: Result? = null

    // One read of everything this Amazon account bought here, in pages.
    private class Read(val done: (Map<String, String>?) -> Unit, val failed: (String, String) -> Unit) {
        var found: Receipt? = null
        var over = false
    }

    fun onCreate() {
        PurchasingService.registerListener(activity.applicationContext, this)
    }

    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, "cryptkeep/amazon").setMethodCallHandler { call, result ->
            when (call.method) {
                "plans" -> plans(result)
                "owned" -> read({ result.success(it) }, { code, text -> result.error(code, text, null) })
                "buy" -> buy(call, result)
                "manage" -> manage(result)
                else -> result.notImplemented()
            }
        }
    }

    /// Product ID to price, as Amazon formats it for this account's country. A
    /// plan Amazon does not know is left out.
    private fun plans(result: Result) {
        val id = PurchasingService.getProductData(PRODUCT_IDS).toString()
        products[id] = result
        main.postDelayed({ products.remove(id)?.error(UNREACHABLE, NO_ANSWER, null) }, ANSWER_MS)
    }

    /// The running plan's receipt, or null.
    private fun read(done: (Map<String, String>?) -> Unit, failed: (String, String) -> Unit) {
        val read = Read(done, failed)
        // true: the whole history, not only what changed since the last look.
        reads[PurchasingService.getPurchaseUpdates(true).toString()] = read
        main.postDelayed({
            if (!read.over) {
                read.over = true
                read.failed(UNREACHABLE, NO_ANSWER)
            }
        }, ANSWER_MS)
    }

    // An ended subscription has a cancel date in the past. Amazon names the
    // plan in termSku and the subscription both plans belong to in sku.
    private fun running(r: Receipt?) = r != null &&
        (r.cancelDate == null || r.cancelDate.after(Date())) &&
        (r.termSku in PRODUCT_IDS || r.sku in PRODUCT_IDS)

    private fun record(r: Receipt, userId: String?) =
        mapOf("receiptId" to r.receiptId, "userId" to (userId ?: ""))

    private fun buy(call: MethodCall, result: Result) {
        val productId = call.argument<String>("productId")
        if (productId !in PRODUCT_IDS) return result.error("failed", "Unknown plan.", null)
        buying?.error("canceled", "Purchase canceled.", null)
        buying = result
        PurchasingService.purchase(productId!!)
    }

    private fun end(answer: (Result) -> Unit) {
        val r = buying ?: return
        buying = null
        answer(r)
    }

    /// Amazon's own page for this account's app subscriptions: cancel, renew.
    private fun manage(result: Result) = try {
        activity.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("amzn://apps/library/subscriptions")))
        result.success(null)
    } catch (e: Exception) {
        result.error("failed", e.message, null)
    }

    override fun onProductDataResponse(response: ProductDataResponse) {
        main.post {
            val result = products.remove(response.requestId.toString()) ?: return@post
            if (response.requestStatus == ProductDataResponse.RequestStatus.SUCCESSFUL) {
                result.success(response.productData.mapValues { it.value.price ?: "" })
            } else {
                result.error(UNREACHABLE, "iap:${response.requestStatus}", null)
            }
        }
    }

    override fun onPurchaseUpdatesResponse(response: PurchaseUpdatesResponse) {
        main.post {
            val read = reads.remove(response.requestId.toString()) ?: return@post
            if (read.over) return@post
            if (response.requestStatus != PurchaseUpdatesResponse.RequestStatus.SUCCESSFUL) {
                read.over = true
                read.failed(UNREACHABLE, "iap:${response.requestStatus}")
                return@post
            }
            response.receipts.firstOrNull { running(it) }?.let { read.found = it }
            if (response.hasMore()) {
                // false: the next page of the same history.
                reads[PurchasingService.getPurchaseUpdates(false).toString()] = read
                return@post
            }
            read.over = true
            read.done(read.found?.let {
                handedOver(it)
                record(it, response.userData?.userId)
            })
        }
    }

    override fun onPurchaseResponse(response: PurchaseResponse) {
        main.post {
            when (response.requestStatus) {
                PurchaseResponse.RequestStatus.SUCCESSFUL -> {
                    val r = response.receipt
                    if (running(r)) {
                        handedOver(r)
                        end { it.success(record(r, response.userData?.userId)) }
                    } else {
                        end { it.error("failed", "iap:receipt", null) }
                    }
                }
                // Already subscribed on this Amazon account: hand over that receipt.
                PurchaseResponse.RequestStatus.ALREADY_PURCHASED -> read(
                    { rec ->
                        end { if (rec != null) it.success(rec) else it.error("failed", "iap:ALREADY_PURCHASED", null) }
                    },
                    { code, text -> end { it.error(code, text, null) } }
                )
                // Amazon answers FAILED when the person closes its screen, and
                // shows its own message for anything else.
                PurchaseResponse.RequestStatus.FAILED -> end { it.error("canceled", "Purchase canceled.", null) }
                else -> end { it.error("failed", "iap:${response.requestStatus}", null) }
            }
        }
    }

    // Tells Amazon the purchase arrived. The app reads the whole history again
    // on every launch, so the server hears of it even if it missed this one.
    private fun handedOver(r: Receipt) =
        PurchasingService.notifyFulfillment(r.receiptId, FulfillmentResult.FULFILLED)

    override fun onUserDataResponse(response: UserDataResponse) {}

    private companion object {
        const val UNREACHABLE = "unreachable"
        const val NO_ANSWER = "The Amazon Appstore did not answer."
        const val ANSWER_MS = 15_000L

        // The same IDs as lib/config.dart and supabase/functions/_shared/amazon.ts.
        val PRODUCT_IDS = setOf("cryptkeep_pro_monthly", "cryptkeep_pro_yearly")
    }
}
