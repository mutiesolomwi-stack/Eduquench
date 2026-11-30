/** Paybill (C2B) helpers. Pure, so the matching rules are testable offline. */

export interface C2bConfirmation { receipt: string; amount: number; ref: string; shortcode: string }

/** Students type the account number by hand: tolerate case, spaces and hyphens, nothing else. */
export const normaliseRef = (s: string): string => String(s ?? "").toUpperCase().replace(/[\s-]/g, "").slice(0, 40);
export const isPaymentRef = (s: string): boolean => /^EQ[A-HJKMNP-Z2-9]{6}$/.test(s);

/** Reads Safaricom's confirmation / validation body. Returns null for anything that is not a plausible payment. */
export function parseC2b(body: unknown): C2bConfirmation | null {
  if (!body || typeof body !== "object") return null;
  const b = body as Record<string, unknown>;
  const receipt = String(b.TransID ?? "").toUpperCase();
  const amount = Number(b.TransAmount);
  if (!/^[A-Z0-9]{10}$/.test(receipt) || !Number.isFinite(amount) || amount <= 0 || amount > 1_000_000) return null;
  return { receipt, amount: Math.round(amount * 100) / 100, ref: normaliseRef(String(b.BillRefNumber ?? "")), shortcode: String(b.BusinessShortCode ?? "") };
}

/** Safaricom result codes for the validation step. */
export const validationResponse = (v: "ok" | "bad_account" | "bad_amount" | "error") =>
  v === "ok" ? { ResultCode: "0", ResultDesc: "Accepted" }
  : v === "bad_account" ? { ResultCode: "C2B00012", ResultDesc: "Rejected" }
  : v === "bad_amount" ? { ResultCode: "C2B00013", ResultDesc: "Rejected" }
  : { ResultCode: "C2B00016", ResultDesc: "Rejected" };
export const CONFIRM_ACK = { ResultCode: 0, ResultDesc: "Success" };

/** A payment is auto-granted only if it came from a listed address AND names our own shortcode. */
export const isTrustedSource = (ipListed: boolean, got: string, expected: string): boolean => ipListed && !!expected && got === expected;

/** Safaricom refuses registered URLs that contain certain words. Our secret is hex so it cannot, but check before registering. */
export const urlIsRegistrable = (url: string): boolean => !/(mpesa|safaricom|exe|exec|cmd|sql|query)/i.test(url.replace(/^https:\/\/[^/]+/, ""));

export function registerUrlBody(shortcode: string, appUrl: string, secret: string) {
  const base = `${appUrl.replace(/\/$/, "")}/api/daraja/${secret}/c2b`;
  return { ShortCode: shortcode, ResponseType: "Completed", ConfirmationURL: `${base}/confirmation`, ValidationURL: `${base}/validation` };
}
