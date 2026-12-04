import { constants, publicEncrypt, randomUUID } from "node:crypto";

/** Daraja B2C (business to customer) payout, used for automatic refunds. Pure helpers plus a request function with an injected fetch,
 *  so every branch can be tested without Safaricom. The database decides whether a payout may start and whether a result is believed. */

export const newConversationId = (): string => randomUUID();   // 36 characters, matches the database check

/** The initiator password is encrypted with Safaricom's public certificate (RSA, PKCS#1 v1.5), as Daraja requires. */
export const securityCredential = (password: string, certPem: string): string =>
  publicEncrypt({ key: certPem, padding: constants.RSA_PKCS1_PADDING }, Buffer.from(password, "utf8")).toString("base64");

export interface B2cEnv {
  [key: string]: string | undefined; DARAJA_B2C_ENABLED?: string; DARAJA_B2C_INITIATOR?: string; DARAJA_B2C_PASSWORD?: string; DARAJA_B2C_CERT?: string; DARAJA_B2C_SHORTCODE?: string; DARAJA_CALLBACK_SECRET?: string; APP_URL?: string }
/** Automatic payout is off unless everything it needs is set. The manual "record the reference" button always works. */
export const b2cConfigured = (e: B2cEnv): boolean =>
  e.DARAJA_B2C_ENABLED === "1" && !!(e.DARAJA_B2C_INITIATOR && e.DARAJA_B2C_PASSWORD && e.DARAJA_B2C_CERT && e.DARAJA_B2C_SHORTCODE && e.DARAJA_CALLBACK_SECRET && e.APP_URL);

export function buildB2cBody(a: { conversationId: string; initiator: string; credential: string; shortcode: string; phone: string; amount: number; appUrl: string; secret: string }) {
  const hook = (p: string) => `${a.appUrl.replace(/\/$/, "")}/api/daraja/${a.secret}/b2c/${p}`;
  return {
    OriginatorConversationID: a.conversationId, InitiatorName: a.initiator, SecurityCredential: a.credential, CommandID: "BusinessPayment",
    Amount: Math.round(a.amount), PartyA: a.shortcode, PartyB: a.phone, Remarks: "Eduquench refund", QueueTimeOutURL: hook("timeout"), ResultURL: hook("result"), Occasion: "Refund",
  };
}

export type B2cRequestOutcome = { kind: "accepted" } | { kind: "refused"; description: string } | { kind: "uncertain"; description: string };
type Fetch = (url: string, init: { method: string; headers: Record<string, string>; body: string }) => Promise<{ ok: boolean; status: number; json: () => Promise<unknown> }>;

/** accepted: Daraja queued it (the result arrives by callback). refused: a clear rejection, no money moved.
 *  uncertain: network error, a server error or an unreadable answer: money may have moved, so the caller must hold, never retry. */
export async function requestB2c(f: Fetch, base: string, bearer: string, body: object): Promise<B2cRequestOutcome> {
  let r; try { r = await f(`${base}/mpesa/b2c/v1/paymentrequest`, { method: "POST", headers: { Authorization: `Bearer ${bearer}`, "Content-Type": "application/json" }, body: JSON.stringify(body) }); }
  catch { return { kind: "uncertain", description: "network error" }; }
  const j = (await r.json().catch(() => null)) as Record<string, unknown> | null;
  if (r.status >= 500 || !j) return { kind: "uncertain", description: `status ${r.status}` };
  if (r.ok && String(j.ResponseCode) === "0") return { kind: "accepted" };
  return { kind: "refused", description: String(j.errorMessage ?? j.ResponseDescription ?? `status ${r.status}`).slice(0, 200) };
}

export interface B2cResult { conversationId: string; ok: boolean; code: string; desc: string; receipt: string | null; amount: number | null }
const param = (rp: unknown, key: string): unknown => {
  const arr = Array.isArray((rp as { ResultParameter?: unknown })?.ResultParameter) ? (rp as { ResultParameter: { Key?: string; Value?: unknown }[] }).ResultParameter
    : (rp as { ResultParameter?: { Key?: string; Value?: unknown } })?.ResultParameter ? [(rp as { ResultParameter: { Key?: string; Value?: unknown } }).ResultParameter] : [];
  return arr.find((p) => p?.Key === key)?.Value;
};
/** Reads Daraja's result callback. Anything that does not look like one gives null. */
export function parseB2cResult(body: unknown): B2cResult | null {
  const r = (body as { Result?: Record<string, unknown> } | null)?.Result;
  if (!r || typeof r.OriginatorConversationID !== "string") return null;
  const code = String(r.ResultCode ?? ""), amt = Number(param(r.ResultParameters, "TransactionAmount"));
  const receipt = param(r.ResultParameters, "TransactionReceipt") ?? r.TransactionID;
  return { conversationId: r.OriginatorConversationID, ok: code === "0", code, desc: String(r.ResultDesc ?? "").slice(0, 200),
    receipt: typeof receipt === "string" ? receipt.toUpperCase() : null, amount: Number.isFinite(amt) && param(r.ResultParameters, "TransactionAmount") !== undefined ? amt : null };
}
export const parseB2cTimeout = (body: unknown): string | null => parseB2cResult(body)?.conversationId ?? null;
export const B2C_ACK = { ResultCode: 0, ResultDesc: "Accepted" };
