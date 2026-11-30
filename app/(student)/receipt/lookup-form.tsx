"use client";
import { useActionState } from "react";
import { lookupReceipt, type LookupState } from "./actions";

export function LookupForm() {
  const [s, act, pending] = useActionState<LookupState, FormData>(lookupReceipt, { kind: "none" });
  return (
    <form action={act} aria-live="polite">
      <label htmlFor="sms">Paste the M-Pesa confirmation message</label>
      <textarea id="sms" name="sms" rows={4} required placeholder="e.g. QWE1234ABC Confirmed. Ksh300.00 paid to ..." />
      <p><button className="btn big" type="submit" disabled={pending}>{pending ? "Checking…" : "Check my payment"}</button></p>
      {s.kind === "no_receipt" && <p className="err" role="alert">We could not find an M-Pesa code in that message. Paste the whole message, starting with the 10-character code.</p>}
      {s.kind === "limit" && <p className="err" role="alert">Too many checks. Try again in an hour.</p>}
      {s.kind === "not_found" && <p role="status"><strong>{s.receipt}</strong>: we have not received this payment yet. M-Pesa confirmations can take a few minutes. Check again shortly. If it still does not appear, show the message to your teacher.</p>}
      {s.kind === "found" && (
        <p className="badge ok" role="status">
          {s.receipt}: KES {Number(s.amount).toLocaleString("en-KE")}{s.className ? ` for ${s.className}` : ""} is confirmed.{" "}
          {s.entitlement === "active" ? (s.forSelf ? "Your access is active: open My classes." : "Access was given to the student it was paid for.") : `Access status: ${s.entitlement ?? "none"}. Ask your teacher if this looks wrong.`}
        </p>)}
    </form>
  );
}
