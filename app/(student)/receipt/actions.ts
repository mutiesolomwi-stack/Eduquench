"use server";
import { requireMe } from "@/lib/auth";
import { admin } from "@/lib/supabase/admin";
import { extractReceipt } from "@/lib/payments/daraja";

export interface LookupState { kind: "none" | "no_receipt" | "limit" | "not_found" | "found"; receipt?: string; amount?: number; className?: string | null; entitlement?: string | null; state?: string; forSelf?: boolean }

/** A pasted M-Pesa message can only ASK what we already know. Money is confirmed by Safaricom's callback, never by this text. */
export async function lookupReceipt(_: LookupState, fd: FormData): Promise<LookupState> {
  const me = await requireMe();
  const text = String(fd.get("sms") ?? "").slice(0, 2000);
  const receipt = extractReceipt(text);
  if (!receipt) return { kind: "no_receipt" };
  const { data, error } = await admin().rpc("rpc_lookup_receipt", { p_user: me.id, p_receipt: receipt });
  if (error) return { kind: error.message === "too_many_lookups" ? "limit" : "no_receipt" };
  const r = data as { found: boolean; amount?: number; class_name?: string; entitlement?: string; state?: string; for_self?: boolean };
  return r.found ? { kind: "found", receipt, amount: Number(r.amount), className: r.class_name ?? null, entitlement: r.entitlement ?? null, state: r.state, forSelf: r.for_self }
                 : { kind: "not_found", receipt };
}
