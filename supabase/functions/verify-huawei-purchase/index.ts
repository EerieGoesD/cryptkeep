import "@supabase/functions-js/edge-runtime.d.ts";
import { adminClient, grantPremium } from "../_shared/premium.ts";
import { rememberSubscription } from "../_shared/store_links.ts";
import { verifyHuaweiRecord } from "../_shared/huawei.ts";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, content-type, x-client-info, apikey",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

function json(body: Record<string, unknown>, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") {
    return new Response(null, { status: 204, headers: corsHeaders });
  }
  if (req.method !== "POST") {
    return json({ error: "Method not allowed" }, 405);
  }

  try {
    const jwt = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
    if (!jwt) {
      return json({ error: "Missing authorization token" }, 401);
    }
    const admin = adminClient();
    const { data: userData, error: userError } = await admin.auth.getUser(jwt);
    if (userError || !userData.user) {
      return json({ error: "Invalid user session" }, 401);
    }

    const body = await req.json();
    const publicKey = Deno.env.get("HUAWEI_IAP_PUBLIC_KEY");
    if (!publicKey) {
      return json({ error: "Not set up" }, 503);
    }

    const found = await verifyHuaweiRecord(
      publicKey,
      String(body.data ?? ""),
      String(body.signature ?? ""),
      String(body.algorithm ?? ""),
    );
    if (!found) {
      return json({ active: false });
    }

    await grantPremium(admin, userData.user.id, {
      until: found.expiresAt,
      source: "huawei",
      productId: found.productId,
    });
    await rememberSubscription(admin, {
      userId: userData.user.id,
      source: "huawei",
      storeSubscriptionId: found.subscriptionId,
      productId: found.productId,
      expiresAt: found.expiresAt,
    });
    return json({ active: true, premium_until: found.expiresAt.toISOString() });
  } catch (err) {
    console.error("verify-huawei-purchase failed:", err);
    return json({ error: "AppGallery verification failed" }, 500);
  }
});
