/** Africa's Talking SMS over plain HTTPS. The fetch function is injected so the status handling is testable offline. */
import type { SendResult } from "../notify/outbox";

export interface AtConfig { username: string; apiKey: string; sandbox?: boolean; senderId?: string }
type Fetch = (url: string, init: { method: string; headers: Record<string, string>; body: string }) => Promise<{ status: number; ok: boolean; json: () => Promise<unknown> }>;

const SUCCESS = new Set([100, 101, 102]);            // Processed, Sent, Queued
const PERMANENT = new Set([403, 404, 406]);          // invalid number, unsupported number type, recipient blacklisted

export const atUrl = (sandbox?: boolean) =>
  sandbox ? "https://api.sandbox.africastalking.com/version1/messaging" : "https://api.africastalking.com/version1/messaging";

/** One message to one +254 number. Anything that will not fix itself on retry is marked permanent. */
export async function sendSmsAt(cfg: AtConfig, to: string, message: string, fetchFn: Fetch): Promise<SendResult> {
  if (!/^\+254[0-9]{9}$/.test(to)) return { ok: false, permanent: true, error: "bad phone number" };
  const form = new URLSearchParams({ username: cfg.username, to, message });
  if (cfg.senderId) form.set("from", cfg.senderId);
  let res;
  try {
    res = await fetchFn(atUrl(cfg.sandbox), { method: "POST", body: form.toString(),
      headers: { apiKey: cfg.apiKey, Accept: "application/json", "Content-Type": "application/x-www-form-urlencoded" } });
  } catch { return { ok: false, permanent: false, error: "network error" }; }
  if (res.status === 401) return { ok: false, permanent: false, error: "sms provider rejected our credentials" }; // our config, not the recipient: keep retrying until fixed
  if (!res.ok) return { ok: false, permanent: res.status >= 400 && res.status < 500 && res.status !== 429, error: `sms provider ${res.status}` };
  const body = (await res.json().catch(() => null)) as { SMSMessageData?: { Recipients?: { statusCode: number; status: string }[] } } | null;
  const rec = body?.SMSMessageData?.Recipients?.[0];
  if (!rec) return { ok: false, permanent: false, error: "sms provider returned no recipient status" };
  if (SUCCESS.has(rec.statusCode)) return { ok: true };
  return { ok: false, permanent: PERMANENT.has(rec.statusCode), error: `sms ${rec.statusCode} ${rec.status}` };
}
