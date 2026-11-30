import { requireAdminMfa, hasRole } from "@/lib/auth";
import { admin } from "@/lib/supabase/admin";
import { REFUND_HELP, REFUND_LABEL, type RefundStatus } from "@/lib/refunds";
import { requestRefund, teacherDecide, finalDecide, markPaid } from "./actions";

const eat = new Intl.DateTimeFormat("en-KE", { timeZone: "Africa/Nairobi", day: "numeric", month: "short", year: "numeric" });
const ERR: Record<string, string> = { check: "Enter the M-Pesa code, an amount and a reason.", denied: "That payment was not found, or you cannot request a refund for it.", invalid: "That amount or reference is not valid, or the payment cannot be refunded.",
  open: "A refund is already open for that payment.", note: "Add a short note when rejecting.", slow: "Too many requests. Try again later.", failed: "Something went wrong. Try again." };
const DONE: Record<string, string> = { requested: "Refund requested. A teacher will look at it first.", decided: "Decision recorded.", paid: "Payout recorded and the student was told." };
type Row = { id: string; receipt: string; amount: number; payment_amount: number; reason: string; status: RefundStatus; note: string | null; class_name: string | null; student_name: string | null; created_at: string; paid_reference: string | null; payout_phone: string | null; can_teacher_decide: boolean; can_final_decide: boolean; can_mark_paid: boolean };

export default async function Refunds({ searchParams }: { searchParams: Promise<{ error?: string; done?: string }> }) {
  const me = await requireAdminMfa(); const { error, done } = await searchParams;
  const { data } = await admin().rpc("rpc_refunds_for", { p_actor: me.id });
  const rows = (data ?? []) as Row[]; const staff = hasRole(me, "teacher", "school_admin", "system_admin");
  return (
    <>
      <h1>Refunds</h1>
      <p className="muted">Refunds need two approvals: a teacher of the class, then a system admin. The money is sent back by M-Pesa and recorded here.</p>
      {done && <p className="badge ok" role="status">{DONE[done]}</p>}
      {error && <p className="err card" role="alert">{ERR[error] ?? ERR.failed}</p>}
      <section className="card">
        <h2>Request a refund</h2>
        <form action={requestRefund}>
          <label htmlFor="receipt">M-Pesa code of the payment</label><input id="receipt" name="receipt" maxLength={12} required />
          <label htmlFor="amount">Amount to refund (KES)</label><input id="amount" name="amount" inputMode="decimal" required />
          <label htmlFor="reason">Why</label><textarea id="reason" name="reason" rows={3} required />
          <p><button className="btn" type="submit">Request refund</button></p>
        </form>
      </section>
      {rows.length === 0 && <p className="card muted">No refunds yet.</p>}
      {rows.map((r) => (
        <section className="card" key={r.id}>
          <div className="row"><div><strong>KES {Number(r.amount).toLocaleString("en-KE")}</strong> of {Number(r.payment_amount).toLocaleString("en-KE")} · {r.receipt}
            <div className="muted">{[r.class_name, staff ? r.student_name : null, eat.format(new Date(r.created_at))].filter(Boolean).join(" · ")}</div></div>
            <span className={r.status === "paid" ? "badge ok" : "badge"}>{REFUND_LABEL[r.status]}</span></div>
          <p>{r.reason}</p>{r.note && <p className="muted">Note: {r.note}</p>}
          <p className="muted">{REFUND_HELP[r.status]}</p>
          {r.paid_reference && <p className="muted">M-Pesa reference {r.paid_reference}</p>}
          {r.can_teacher_decide && <form action={teacherDecide} className="row" style={{ justifyContent: "flex-start" }}><input type="hidden" name="id" value={r.id} /><input name="note" placeholder="Note (needed to reject)" aria-label="Note" />
            <button className="btn" name="approve" value="1">Approve</button><button className="btn ghost" name="approve" value="0">Reject</button></form>}
          {r.can_final_decide && <form action={finalDecide} className="row" style={{ justifyContent: "flex-start" }}><input type="hidden" name="id" value={r.id} /><input name="note" placeholder="Note (needed to reject)" aria-label="Note" />
            <button className="btn" name="approve" value="1">Give final approval</button><button className="btn ghost" name="approve" value="0">Reject</button></form>}
          {r.can_mark_paid && <form action={markPaid} className="row" style={{ justifyContent: "flex-start" }}><input type="hidden" name="id" value={r.id} />
            <span className="muted">Send KES {Number(r.amount).toLocaleString("en-KE")}{r.payout_phone ? ` to ${r.payout_phone}` : ""} by M-Pesa, then record it:</span>
            <input name="reference" placeholder="M-Pesa reference" aria-label="M-Pesa reference" required minLength={8} maxLength={20} /><button className="btn" type="submit">Mark paid</button></form>}
        </section>))}
    </>
  );
}
