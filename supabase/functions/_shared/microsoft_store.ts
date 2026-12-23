// The Microsoft Store. The app trades a ticket from here for a Store ID key: a
// text signed by Microsoft that stands for the person signed in to the Store.
// With it we ask Microsoft itself which subscriptions that person has.
//
// Off until the three secrets are there: MS_TENANT_ID, MS_CLIENT_ID and
// MS_CLIENT_SECRET. Until then the app goes by the Store's licence on the PC.

const storeIds: Record<string, string> = {
  "9N2PNM8XHP9T": "cryptkeep_pro_monthly",
  "9NTGW2R1BVCK": "cryptkeep_pro_yearly",
};

const TICKET_AUDIENCE = "https://onestore.microsoft.com/b2b/keys/create/purchase";
const API_AUDIENCE = "https://onestore.microsoft.com";
const QUERY_URL = "https://purchase.mp.microsoft.com/v8.0/b2b/recurrences/query";

const tokens = new Map<string, { token: string; expiresAtMs: number }>();

export function microsoftReady(): boolean {
  return ["MS_TENANT_ID", "MS_CLIENT_ID", "MS_CLIENT_SECRET"].every((n) => Boolean(Deno.env.get(n)));
}

async function token(audience: string): Promise<string> {
  const kept = tokens.get(audience);
  if (kept && kept.expiresAtMs > Date.now() + 5 * 60_000) return kept.token;
  const res = await fetch(
    `https://login.microsoftonline.com/${Deno.env.get("MS_TENANT_ID")}/oauth2/token`,
    {
      method: "POST",
      headers: { "Content-Type": "application/x-www-form-urlencoded" },
      body: new URLSearchParams({
        grant_type: "client_credentials",
        client_id: Deno.env.get("MS_CLIENT_ID")!,
        client_secret: Deno.env.get("MS_CLIENT_SECRET")!,
        resource: audience,
      }),
    },
  );
  if (!res.ok) throw new Error(`Microsoft token request failed: ${res.status}`);
  const data = await res.json();
  tokens.set(audience, {
    token: data.access_token,
    expiresAtMs: Date.now() + Number(data.expires_in || 3600) * 1000,
  });
  return data.access_token;
}

/// Only good for asking the Store on the PC for its key, so it is safe to give
/// to a signed-in person. Null while the secrets are missing.
export async function microsoftTicket(): Promise<string | null> {
  return microsoftReady() ? await token(TICKET_AUDIENCE) : null;
}

export type Recurrence = {
  id?: string;
  productId?: string;
  recurrenceState?: string;
  expirationTime?: string;
  expirationTimeWithGrace?: string;
};

export type MicrosoftSubscription = {
  productId: string;
  recurrenceId: string;
  expiresAt: Date;
};

/// The CryptKeep subscription that runs longest, or null.
export function runningRecurrence(items: Recurrence[], now = Date.now()): MicrosoftSubscription | null {
  let best: MicrosoftSubscription | null = null;
  for (const i of items) {
    const productId = storeIds[String(i.productId ?? "").toUpperCase()];
    if (!productId || !i.id) continue;
    if (!["Active", "InDunning"].includes(i.recurrenceState ?? "")) continue;
    const end = Math.max(Date.parse(i.expirationTime ?? "") || 0, Date.parse(i.expirationTimeWithGrace ?? "") || 0);
    if (end <= now || (best && best.expiresAt.getTime() >= end)) continue;
    best = { productId, recurrenceId: i.id, expiresAt: new Date(end) };
  }
  return best;
}

/// Microsoft's answer. Throws when Microsoft did not give one.
export async function verifyMicrosoftKey(key: string): Promise<MicrosoftSubscription | null> {
  if (!key || key.length > 16384) return null;
  const res = await fetch(QUERY_URL, {
    method: "POST",
    headers: { Authorization: `Bearer ${await token(API_AUDIENCE)}`, "Content-Type": "application/json" },
    body: JSON.stringify({ b2bKey: key }),
  });
  if (!res.ok) throw new Error(`Microsoft answered ${res.status}: ${(await res.text()).slice(0, 300)}`);
  return runningRecurrence((await res.json()).items ?? []);
}
