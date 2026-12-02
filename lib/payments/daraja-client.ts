import "server-only";
import { need } from "../env";
import { darajaTimestamp, stkPassword } from "./daraja";
import { buildB2cBody, requestB2c, securityCredential, type B2cRequestOutcome } from "./b2c";

const base = () => (process.env.DARAJA_ENV === "live" ? "https://api.safaricom.co.ke" : "https://sandbox.safaricom.co.ke");

async function token(): Promise<string> {
  const auth = Buffer.from(`${need("DARAJA_CONSUMER_KEY")}:${need("DARAJA_CONSUMER_SECRET")}`).toString("base64");
  const r = await fetch(`${base()}/oauth/v1/generate?grant_type=client_credentials`, { headers: { Authorization: `Basic ${auth}` }, cache: "no-store" });
  if (!r.ok) throw new Error(`Daraja auth failed (${r.status})`);
  return (await r.json()).access_token;
}

export async function stkPush(a: { phone: string; amount: number; reference: string; description: string }) {
  const ts = darajaTimestamp(), shortcode = need("DARAJA_SHORTCODE");
  const body = {
    BusinessShortCode: shortcode, Password: stkPassword(shortcode, need("DARAJA_PASSKEY"), ts), Timestamp: ts,
    TransactionType: "CustomerPayBillOnline", Amount: Math.round(a.amount), PartyA: a.phone, PartyB: shortcode,
    PhoneNumber: a.phone, CallBackURL: `${need("APP_URL")}/api/daraja/${need("DARAJA_CALLBACK_SECRET")}/stk`,
    AccountReference: a.reference.slice(0, 12), TransactionDesc: a.description.slice(0, 13),
  };
  const r = await fetch(`${base()}/mpesa/stkpush/v1/processrequest`, {
    method: "POST", headers: { Authorization: `Bearer ${await token()}`, "Content-Type": "application/json" },
    body: JSON.stringify(body), cache: "no-store",
  });
  const j = await r.json();
  if (!r.ok || j.ResponseCode !== "0") throw new Error(j.errorMessage ?? j.ResponseDescription ?? "STK push failed");
  return { checkoutRequestId: j.CheckoutRequestID as string, merchantRequestId: j.MerchantRequestID as string };
}

/** Asks Safaricom whether an STK request succeeded: used when no callback arrived or before trusting a large payment. */
export async function stkQuery(checkoutRequestId: string): Promise<{ resultCode: number; desc: string }> {
  const ts = darajaTimestamp(), shortcode = need("DARAJA_SHORTCODE");
  const r = await fetch(`${base()}/mpesa/stkpushquery/v1/query`, {
    method: "POST", headers: { Authorization: `Bearer ${await token()}`, "Content-Type": "application/json" },
    body: JSON.stringify({ BusinessShortCode: shortcode, Password: stkPassword(shortcode, need("DARAJA_PASSKEY"), ts), Timestamp: ts, CheckoutRequestID: checkoutRequestId }),
    cache: "no-store",
  });
  const j = await r.json();
  return { resultCode: Number(j.ResultCode ?? -1), desc: String(j.ResultDesc ?? j.errorMessage ?? "") };
}

/** One-off: tells Safaricom where to send Paybill payments (run after deploy, and whenever APP_URL or the secret changes). */
export async function registerC2bUrls(body: { ShortCode: string; ResponseType: string; ConfirmationURL: string; ValidationURL: string }) {
  const r = await fetch(`${base()}/mpesa/c2b/v2/registerurl`, { method: "POST", headers: { Authorization: `Bearer ${await token()}`, "Content-Type": "application/json" }, body: JSON.stringify(body), cache: "no-store" });
  const j = await r.json().catch(() => ({}));
  return { ok: r.ok && String(j.ResponseCode ?? "0") === "0", description: String(j.ResponseDescription ?? j.errorMessage ?? "") };
}

/** Starts an automatic refund payout. Returns the outcome class; the caller records it in the database. */
export async function sendB2c(a: { conversationId: string; phone: string; amount: number }): Promise<B2cRequestOutcome> {
  const credential = securityCredential(need("DARAJA_B2C_PASSWORD"), need("DARAJA_B2C_CERT").replace(/\\n/g, "\n"));
  const bearer = await token().catch(() => null);
  if (!bearer) return { kind: "refused", description: "could not sign in to Daraja" };   // nothing was sent
  const body = buildB2cBody({ conversationId: a.conversationId, initiator: need("DARAJA_B2C_INITIATOR"), credential, shortcode: need("DARAJA_B2C_SHORTCODE"),
    phone: a.phone, amount: a.amount, appUrl: need("APP_URL"), secret: need("DARAJA_CALLBACK_SECRET") });
  return requestB2c((u, init) => fetch(u, { ...init, cache: "no-store" }) as never, base(), bearer, body);
}
