// AppGallery. The app sends Huawei's own signed record of the subscription.
// Only Huawei can sign it for this app, so checking the signature with the
// app's IAP public key (secret HUAWEI_IAP_PUBLIC_KEY) and reading the end date
// inside is enough.

export const huaweiPackageName = "com.eerie.cryptkeep";
export const huaweiProductIds = ["cryptkeep_pro_monthly", "cryptkeep_pro_yearly"];

export type HuaweiSubscription = {
  productId: string;
  subscriptionId: string;
  expiresAt: Date;
};

function fromBase64(text: string): Uint8Array<ArrayBuffer> {
  const binary = atob(text.replace(/\s/g, ""));
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
  return bytes;
}

/// The running subscription in [data], or null. [data] is the exact text
/// Huawei signed: parsing and rebuilding it would lose the long numbers in it
/// and break the signature.
export async function verifyHuaweiRecord(
  publicKey: string,
  data: string,
  signature: string,
  signatureAlgorithm: string,
  now = Date.now(),
): Promise<HuaweiSubscription | null> {
  if (!data || !signature || data.length > 8192 || signature.length > 2048) return null;
  try {
    const pss = /PSS/i.test(signatureAlgorithm);
    const key = await crypto.subtle.importKey(
      "spki",
      fromBase64(publicKey),
      { name: pss ? "RSA-PSS" : "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
      false,
      ["verify"],
    );
    const signed = await crypto.subtle.verify(
      pss ? { name: "RSA-PSS", saltLength: 32 } : "RSASSA-PKCS1-v1_5",
      key,
      fromBase64(signature),
      new TextEncoder().encode(data),
    );
    if (!signed) return null;

    const p = JSON.parse(data);
    if (p.packageName !== huaweiPackageName || !huaweiProductIds.includes(p.productId)) return null;
    // subIsvalid is Huawei's own word at the time it signed; the end date is
    // what makes an old record stop working.
    const end = Number(p.expirationDate);
    if (p.subIsvalid !== true || !(end > now)) return null;
    const id = String(p.oriSubscriptionId || p.subscriptionId || "");
    if (!id) return null;
    return { productId: p.productId, subscriptionId: id, expiresAt: new Date(end) };
  } catch {
    return null;
  }
}
