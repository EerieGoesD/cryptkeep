package com.eerie.cryptkeep

import android.content.Intent
import androidx.activity.result.ActivityResult
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.IntentSenderRequest
import androidx.activity.result.contract.ActivityResultContracts
import com.huawei.hms.api.ConnectionResult
import com.huawei.hms.api.HuaweiApiAvailability
import com.huawei.hms.iap.Iap
import com.huawei.hms.iap.IapApiException
import com.huawei.hms.iap.entity.InAppPurchaseData
import com.huawei.hms.iap.entity.OrderStatusCode
import com.huawei.hms.iap.entity.OwnedPurchasesReq
import com.huawei.hms.iap.entity.ProductInfoReq
import com.huawei.hms.iap.entity.PurchaseIntentReq
import com.huawei.hms.iap.entity.StartIapActivityReq
import com.huawei.hms.support.api.client.Status
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.Result

/// HUAWEI IAP for the AppGallery build: the CryptKeep subscription, monthly or
/// yearly. It only carries Huawei's signed record to Dart. Our server checks
/// the signature (supabase/functions/verify-huawei-purchase), so nothing on
/// this phone decides that someone has paid.
class StoreBridge(private val activity: FlutterFragmentActivity) {
    // One purchase at a time, waiting for Huawei's screens to close.
    private var pending: Result? = null
    private var step: ((ActivityResult) -> Unit)? = null
    private lateinit var senders: ActivityResultLauncher<IntentSenderRequest>
    private lateinit var intents: ActivityResultLauncher<Intent>

    fun onCreate() {
        senders = activity.activityResultRegistry.register(
            "huawei-iap-sender", ActivityResultContracts.StartIntentSenderForResult()
        ) { takeStep(it) }
        intents = activity.activityResultRegistry.register(
            "huawei-iap-intent", ActivityResultContracts.StartActivityForResult()
        ) { takeStep(it) }
    }

    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, "cryptkeep/huawei").setMethodCallHandler { call, result ->
            when (call.method) {
                "plans" -> plans(result)
                "owned" -> owned(result)
                "buy" -> buy(call, result)
                "manage" -> manage(result)
                else -> result.notImplemented()
            }
        }
    }

    private fun client() = Iap.getIapClient(activity)

    // Without HMS Core every call opens Huawei's own notice. The quiet checks
    // stop here instead; Buy goes through, so a tap on it shows that notice.
    private fun hmsReady() = HuaweiApiAvailability.getInstance()
        .isHuaweiMobileServicesAvailable(activity) == ConnectionResult.SUCCESS

    /// Product ID to price, as AppGallery formats it for this HUAWEI ID's
    /// country. A plan AppGallery does not know is left out.
    private fun plans(result: Result) {
        if (!hmsReady()) return result.error(UNREACHABLE, "HMS Core is not installed.", null)
        val req = ProductInfoReq()
        req.setPriceType(SUBSCRIPTION)
        req.setProductIds(PRODUCT_IDS)
        client().obtainProductInfo(req)
            .addOnSuccessListener { r ->
                result.success(r.productInfoList.orEmpty().associate { it.productId to (it.price ?: "") })
            }
            .addOnFailureListener { result.error(codeOf(it), textOf(it), null) }
    }

    private fun owned(result: Result) {
        if (!hmsReady()) return result.error(UNREACHABLE, "HMS Core is not installed.", null)
        query({ result.success(it) }, { result.error(codeOf(it), textOf(it), null) })
    }

    /// The running plan's record exactly as Huawei signed it, or null.
    private fun query(done: (Map<String, String>?) -> Unit, failed: (Exception) -> Unit) {
        val req = OwnedPurchasesReq()
        req.setPriceType(SUBSCRIPTION)
        client().obtainOwnedPurchases(req)
            .addOnSuccessListener { r ->
                val data = r.inAppPurchaseDataList.orEmpty()
                val signs = r.inAppSignature.orEmpty()
                val at = data.indices.firstOrNull { i -> running(data[i]) && !signs.getOrNull(i).isNullOrEmpty() }
                done(at?.let { record(data[it], signs[it], r.signatureAlgorithm) })
            }
            .addOnFailureListener { failed(it) }
    }

    private fun running(data: String?): Boolean = try {
        val p = InAppPurchaseData(data)
        p.productId in PRODUCT_IDS && p.isSubValid
    } catch (e: Exception) {
        false
    }

    private fun record(data: String, sign: String, algorithm: String?) =
        mapOf("data" to data, "signature" to sign, "algorithm" to (algorithm ?: ""))

    private fun buy(call: MethodCall, result: Result) {
        val productId = call.argument<String>("productId")
        if (productId !in PRODUCT_IDS) return result.error("failed", "Unknown plan.", null)
        if (pending != null) return result.error("failed", "A purchase is already open.", null)
        pending = result
        // Not signed in to a HUAWEI ID: its sign-in opens first, then this
        // carries on by itself.
        client().isEnvReady
            .addOnSuccessListener { pay(productId!!) }
            .addOnFailureListener { e ->
                val status = (e as? IapApiException)?.status
                if (status?.statusCode == OrderStatusCode.ORDER_HWID_NOT_LOGIN && status.hasResolution()) {
                    open(status) {
                        client().isEnvReady
                            .addOnSuccessListener { pay(productId!!) }
                            .addOnFailureListener { fail(it) }
                    }
                } else {
                    fail(e)
                }
            }
    }

    private fun pay(productId: String) {
        val req = PurchaseIntentReq()
        req.productId = productId
        req.setPriceType(SUBSCRIPTION)
        client().createPurchaseIntent(req)
            .addOnSuccessListener { r ->
                if (r.status?.hasResolution() == true) open(r.status) { paid(it) }
                else end { it.error("failed", "Can't open the AppGallery checkout.", null) }
            }
            .addOnFailureListener { e ->
                // Already subscribed on this HUAWEI ID: hand over that record.
                if ((e as? IapApiException)?.statusCode == OrderStatusCode.ORDER_PRODUCT_OWNED) answerOwned()
                else fail(e)
            }
    }

    private fun paid(r: ActivityResult) {
        val info = r.data?.let { client().parsePurchaseResultInfoFromIntent(it) }
        when (info?.returnCode) {
            OrderStatusCode.ORDER_STATE_SUCCESS -> {
                val data = info.inAppPurchaseData
                val sign = info.inAppDataSignature
                if (data.isNullOrEmpty() || sign.isNullOrEmpty()) answerOwned()
                else end { it.success(record(data, sign, info.signatureAlgorithm)) }
            }
            OrderStatusCode.ORDER_PRODUCT_OWNED,
            OrderStatusCode.ORDER_STATE_FAILED,
            OrderStatusCode.ORDER_STATE_DEFAULT_CODE -> answerOwned()
            null, OrderStatusCode.ORDER_STATE_CANCEL -> end { it.error("canceled", "Purchase canceled.", null) }
            else -> end { it.error("failed", "iap:${info.returnCode}", null) }
        }
    }

    // Huawei's guide: after a failed or unknown answer, look at what is owned.
    private fun answerOwned() = query(
        { rec ->
            end { if (rec != null) it.success(rec) else it.error("failed", "The purchase did not go through.", null) }
        },
        { fail(it) }
    )

    private fun manage(result: Result) {
        val req = StartIapActivityReq()
        req.type = StartIapActivityReq.TYPE_SUBSCRIBE_MANAGER_ACTIVITY
        client().startIapActivity(req)
            .addOnSuccessListener { r ->
                r.startActivity(activity)
                result.success(null)
            }
            .addOnFailureListener { result.error(codeOf(it), textOf(it), null) }
    }

    private fun open(status: Status, then: (ActivityResult) -> Unit) {
        step = then
        try {
            val sender = status.resolution
            val intent = status.resolutionIntent
            when {
                sender != null -> senders.launch(IntentSenderRequest.Builder(sender).build())
                intent != null -> intents.launch(intent)
                else -> {
                    step = null
                    end { it.error("failed", "Can't open the AppGallery screen.", null) }
                }
            }
        } catch (e: Exception) {
            step = null
            fail(e)
        }
    }

    private fun takeStep(result: ActivityResult) {
        val next = step ?: return
        step = null
        next(result)
    }

    private fun fail(e: Exception) = end { it.error(codeOf(e), textOf(e), null) }

    private fun end(answer: (Result) -> Unit) {
        val r = pending ?: return
        pending = null
        answer(r)
    }

    private fun codeOf(e: Exception) = when ((e as? IapApiException)?.statusCode) {
        OrderStatusCode.ORDER_STATE_CANCEL -> "canceled"
        OrderStatusCode.ORDER_STATE_NET_ERROR -> UNREACHABLE
        else -> "failed"
    }

    private fun textOf(e: Exception) =
        (e as? IapApiException)?.let { "iap:${it.statusCode}" } ?: e.message ?: e.toString()

    private companion object {
        // Huawei's priceType: 0 consumable, 1 non-consumable, 2 subscription.
        const val SUBSCRIPTION = 2
        const val UNREACHABLE = "unreachable"
        // The same IDs as lib/config.dart and supabase/functions/_shared/huawei.ts.
        val PRODUCT_IDS = listOf("cryptkeep_pro_monthly", "cryptkeep_pro_yearly")
    }
}
