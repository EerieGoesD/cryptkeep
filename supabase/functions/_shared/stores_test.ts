// npx deno test --allow-env supabase/functions/_shared/stores_test.ts
import { verifyHuaweiRecord } from "./huawei.ts";
import { runningRecurrence } from "./microsoft_store.ts";
import { runningReceipt } from "./amazon.ts";

function check(what: string, ok: boolean) {
  if (!ok) throw new Error(what);
}

Deno.test("AppGallery records", async () => {
  const now = Date.now(), day = 86_400_000;
  for (const name of ["RSASSA-PKCS1-v1_5", "RSA-PSS"]) {
    const pair = await crypto.subtle.generateKey(
      { name, modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]), hash: "SHA-256" },
      true,
      ["sign", "verify"],
    ) as CryptoKeyPair;
    const b64 = (b: ArrayBuffer) => btoa(String.fromCharCode(...new Uint8Array(b)));
    const publicKey = b64(await crypto.subtle.exportKey("spki", pair.publicKey));
    const algorithm = name === "RSA-PSS" ? "SHA256WithRSA/PSS" : "SHA256WithRSA";
    const good = {
      packageName: "com.eerie.cryptkeep",
      productId: "cryptkeep_pro_yearly",
      subIsvalid: true,
      expirationDate: now + 30 * day,
      oriSubscriptionId: "1700000000000.ABC",
    };
    const run = async (change: Record<string, unknown>, tamper = false) => {
      const data = JSON.stringify({ ...good, ...change });
      const sig = b64(await crypto.subtle.sign(
        name === "RSA-PSS" ? { name, saltLength: 32 } : name,
        pair.privateKey,
        new TextEncoder().encode(data),
      ));
      const sent = tamper ? data.replace(String(good.expirationDate), String(now + 900 * day)) : data;
      return verifyHuaweiRecord(publicKey, sent, sig, algorithm, now);
    };
    const ok = await run({});
    check(`${name} good`, ok?.expiresAt.getTime() === good.expirationDate && ok.subscriptionId === "1700000000000.ABC");
    check(`${name} edited`, await run({}, true) === null);
    check(`${name} other app`, await run({ packageName: "com.other" }) === null);
    check(`${name} other product`, await run({ productId: "coins" }) === null);
    check(`${name} ended`, await run({ expirationDate: now - day }) === null);
    check(`${name} not valid`, await run({ subIsvalid: false }) === null);
    check(`${name} junk`, await verifyHuaweiRecord(publicKey, "{}", "AAAA", algorithm) === null);
  }
});

Deno.test("Amazon receipts", () => {
  const now = Date.now(), day = 86_400_000;
  const good = {
    productType: "SUBSCRIPTION", productId: "cryptkeep_pro", termSku: "cryptkeep_pro_yearly",
    receiptId: "r1", cancelDate: null, renewalDate: now + 300 * day,
  };
  const run = (o: Record<string, unknown>) => runningReceipt({ ...good, ...o }, now);
  check("good", run({})?.expiresAt.getTime() === good.renewalDate && run({})?.productId === "cryptkeep_pro_yearly");
  check("ended", run({ cancelDate: now - day }) === null);
  check("ends later", run({ cancelDate: now + 5 * day })?.expiresAt.getTime() === now + 5 * day);
  check("renewal late", run({ renewalDate: now - day })?.expiresAt.getTime() === now + day);
  check("grace", run({ renewalDate: now - day, gracePeriodEndDate: now + 9 * day })?.expiresAt.getTime() === now + 9 * day);
  check("other product", run({ termSku: "coins" }) === null);
  check("one-time", run({ productType: "ENTITLED" }) === null);
  check("junk", runningReceipt({}, now) === null && runningReceipt(null, now) === null);
});

Deno.test("Microsoft recurrences", () => {
  const now = Date.now();
  const t = (days: number) => new Date(now + days * 86_400_000).toISOString();
  const item = (o: Record<string, string>) => ({
    id: "mdr:1", productId: "9N2PNM8XHP9T", recurrenceState: "Active", expirationTime: t(5), ...o,
  });
  check("active", runningRecurrence([item({})], now)?.productId === "cryptkeep_pro_monthly");
  check("longest wins", runningRecurrence([item({}), item({ id: "mdr:2", productId: "9NTGW2R1BVCK", expirationTime: t(300) })], now)?.recurrenceId === "mdr:2");
  check("dunning in grace", runningRecurrence([item({ recurrenceState: "InDunning", expirationTime: t(-1), expirationTimeWithGrace: t(3) })], now) !== null);
  for (const s of ["Canceled", "Inactive", "Failed"]) check(s, runningRecurrence([item({ recurrenceState: s })], now) === null);
  check("ended", runningRecurrence([item({ expirationTime: t(-1) })], now) === null);
  check("other product", runningRecurrence([item({ productId: "9NS8CXVWHH7X" })], now) === null);
  check("nothing", runningRecurrence([], now) === null);
});
