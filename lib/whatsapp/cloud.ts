import { createHmac, timingSafeEqual } from "node:crypto";

/** WhatsApp Cloud API (Meta). Pure helpers plus senders with an injected fetch, so every branch is testable without Meta.
 *  Business-started messages must use an approved template; the template has two body parameters: {{1}} title, {{2}} body. */

export const GRAPH = "https://graph.facebook.com/v21.0";
export interface WaEnv {
  [key: string]: string | undefined; WHATSAPP_TOKEN?: string; WHATSAPP_PHONE_NUMBER_ID?: string; WHATSAPP_APP_SECRET?: string; WHATSAPP_VERIFY_TOKEN?: string; WHATSAPP_TEMPLATE?: string; WHATSAPP_TEMPLATE_LANG?: string }
export const waConfigured = (e: WaEnv): boolean => !!(e.WHATSAPP_TOKEN && e.WHATSAPP_PHONE_NUMBER_ID && e.WHATSAPP_APP_SECRET && e.WHATSAPP_VERIFY_TOKEN);

/** Template parameters may not hold newlines, tabs or runs of more than four spaces, and have a length limit. */
export const cleanParam = (s: string, max = 1024): string => s.replace(/[\r\n\t]+/g, " ").replace(/ {5,}/g, "    ").trim().slice(0, max) || "-";

export function buildTemplateBody(to: string, title: string, body: string, template = "eduquench_notice", lang = "en") {
  return { messaging_product: "whatsapp", to, type: "template",
    template: { name: template, language: { code: lang }, components: [{ type: "body", parameters: [{ type: "text", text: cleanParam(title, 60) }, { type: "text", text: cleanParam(body) }] }] } };
}
export const buildTextBody = (to: string, text: string) => ({ messaging_product: "whatsapp", to, type: "text", text: { body: text.slice(0, 1000), preview_url: false } });

export type WaResult = { ok: true } | { ok: false; permanent: boolean; error: string };
type Fetch = (url: string, init: { method: string; headers: Record<string, string>; body: string }) => Promise<{ ok: boolean; status: number; json: () => Promise<unknown> }>;

// 131026: number is not on WhatsApp / cannot receive. 131047/131049: outside the allowed window or not delivered for engagement reasons.
// 132000-132016: template problems (they will not fix themselves). 190: token expired (an operator must fix it, so keep retrying).
const PERMANENT_CODES = new Set([131026, 131047, 131049, 131051, 131052, 131053, 132000, 132001, 132005, 132007, 132012, 132015, 132016, 100]);

export async function postWa(f: Fetch, phoneNumberId: string, token: string, body: object): Promise<WaResult> {
  let r; try { r = await f(`${GRAPH}/${phoneNumberId}/messages`, { method: "POST", headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" }, body: JSON.stringify(body) }); }
  catch { return { ok: false, permanent: false, error: "whatsapp network error" }; }
  if (r.ok) return { ok: true };
  const j = (await r.json().catch(() => null)) as { error?: { code?: number; message?: string } } | null;
  const code = Number(j?.error?.code ?? 0);
  const retry = r.status === 429 || r.status >= 500 || code === 190 || code === 4 || code === 80007 || code === 130429;
  return { ok: false, permanent: !retry && (PERMANENT_CODES.has(code) || (r.status >= 400 && r.status < 500)), error: `whatsapp ${r.status}${code ? ` code ${code}` : ""}` };
}
export const sendWaTemplate = (f: Fetch, e: WaEnv, to: string, title: string, body: string): Promise<WaResult> =>
  !e.WHATSAPP_TOKEN || !e.WHATSAPP_PHONE_NUMBER_ID ? Promise.resolve({ ok: false, permanent: false, error: "whatsapp not configured" })
  : postWa(f, e.WHATSAPP_PHONE_NUMBER_ID, e.WHATSAPP_TOKEN, buildTemplateBody(to, title, body, e.WHATSAPP_TEMPLATE || "eduquench_notice", e.WHATSAPP_TEMPLATE_LANG || "en"));
export const sendWaText = (f: Fetch, e: WaEnv, to: string, text: string): Promise<WaResult> =>
  !e.WHATSAPP_TOKEN || !e.WHATSAPP_PHONE_NUMBER_ID ? Promise.resolve({ ok: false, permanent: false, error: "whatsapp not configured" })
  : postWa(f, e.WHATSAPP_PHONE_NUMBER_ID, e.WHATSAPP_TOKEN, buildTextBody(to, text));

/** Meta signs the raw body: X-Hub-Signature-256 = "sha256=" + HMAC-SHA256(app secret, body). */
export function verifySignature(raw: string, header: string | null, secret: string | undefined): boolean {
  if (!secret || !header?.startsWith("sha256=")) return false;
  const want = createHmac("sha256", secret).update(raw).digest(), got = Buffer.from(header.slice(7), "hex");
  return got.length === want.length && timingSafeEqual(got, want);
}
export const signBody = (raw: string, secret: string): string => "sha256=" + createHmac("sha256", secret).update(raw).digest("hex");

/** Webhook verification handshake (GET). Returns the challenge to echo, or null. */
export function verifyChallenge(q: URLSearchParams, token: string | undefined): string | null {
  const c = q.get("hub.challenge");
  return token && q.get("hub.mode") === "subscribe" && q.get("hub.verify_token") === token && c ? c : null;
}

const STOP_WORDS = new Set(["stop", "unsubscribe", "opt out", "optout", "cancel", "acha", "sitisha"]);
export const isStop = (text: string): boolean => STOP_WORDS.has(text.trim().toLowerCase().replace(/[.!]+$/, ""));

/** Digits of every sender (country code first) who sent a STOP-type text. Anything else is ignored. */
export function parseStops(body: unknown): string[] {
  const out = new Set<string>();
  const entries = (body as { entry?: unknown[] } | null)?.entry;
  if (!Array.isArray(entries)) return [];
  for (const en of entries) for (const ch of ((en as { changes?: unknown[] })?.changes ?? []) as { value?: { messages?: { from?: unknown; type?: unknown; text?: { body?: unknown } }[] } }[])
    for (const m of ch?.value?.messages ?? []) if (m?.type === "text" && typeof m.from === "string" && typeof m.text?.body === "string" && isStop(m.text.body)) out.add(m.from.replace(/\D/g, ""));
  return [...out];
}
