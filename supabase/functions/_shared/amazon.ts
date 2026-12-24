// Amazon Appstore. The app sends its receipt's id and Amazon's id for the
// person. We ask Amazon's Receipt Verification Service about it with the
// developer account's shared key (secret AMAZON_SHARED_KEY), so nothing the app
// says is taken as proof.

export const amazonProductIds = ["cryptkeep_pro_monthly", "cryptkeep_pro_yearly"];
const RVS_URL = "https://appstore-sdk.amazon.com/version/1.0/verifyReceiptId/developer";
const DAY_MS = 86_400_000;

export type AmazonSubscription = {
  productId: string;
  subscriptionId: string;
  expiresAt: Date;
};

/// The running subscription in Amazon's answer, or null. A cancel date in the
/// past means it ended or was refunded.
export function runningReceipt(
  // deno-lint-ignore no-explicit-any
  r: any,
  now = Date.now(),
): AmazonSubscription | null {
  const productId = [r?.termSku, r?.productId].find((id) => amazonProductIds.includes(id));
  if (!productId || r.productType !== "SUBSCRIPTION" || !r.receiptId) return null;
  if (r.cancelDate != null && !(Number(r.cancelDate) > now)) return null;
  // Amazon says it runs. The end is the next renewal, or the end of the days
  // Amazon gives to fix a failed payment. A renewal date just gone by is one
  // Amazon is still working on: a day more, and the next launch asks again.
  const end = r.cancelDate != null
    ? Number(r.cancelDate)
    : Math.max(Number(r.renewalDate) || 0, Number(r.gracePeriodEndDate) || 0, now + DAY_MS);
  return { productId, subscriptionId: String(r.receiptId), expiresAt: new Date(end) };
}

/// null is Amazon's no. Throws when Amazon did not answer the question.
export async function verifyAmazonReceipt(
  sharedKey: string,
  userId: string,
  receiptId: string,
): Promise<AmazonSubscription | null> {
  if (!userId || !receiptId || userId.length > 1024 || receiptId.length > 1024) return null;
  const res = await fetch(
    `${RVS_URL}/${encodeURIComponent(sharedKey)}/user/${encodeURIComponent(userId)}` +
      `/receiptId/${encodeURIComponent(receiptId)}`,
  );
  if (res.ok) return runningReceipt(await res.json());
  await res.body?.cancel();
  // 496 is our own key being refused: not the customer's fault.
  if (res.status >= 500 || res.status === 429 || res.status === 496) {
    throw new Error(`Amazon answered ${res.status}`);
  }
  return null;
}
