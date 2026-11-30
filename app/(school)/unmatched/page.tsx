import { redirect } from "next/navigation";
import { requireAdminMfa, hasRole } from "@/lib/auth";
import { admin } from "@/lib/supabase/admin";
import { linkPayment, flagRefund, markHeldRefunded } from "./actions";

const eat = new Intl.DateTimeFormat("en-KE", { timeZone: "Africa/Nairobi", day: "numeric", month: "short", hour: "2-digit", minute: "2-digit" });
const WHY: Record<string, string> = { unknown_reference: "Account number not recognised", amount_mismatch: "Amount does not match any fee of the class",
  not_enrolled: "Student is no longer approved in the class", untrusted_source: "Came from an unlisted address: check with Safaricom before trusting" };
const ERR: Record<string, string> = { choose: "Choose a fee and a student.", denied: "You cannot resolve this payment.", mismatch: "The fee amount must equal the money received and the student must be approved in that class.", failed: "Could not link the payment.", note: "Add a short note." };

export default async function Unmatched({ searchParams }: { searchParams: Promise<{ error?: string; done?: string }> }) {
  const me = await requireAdminMfa();
  if (!hasRole(me, "school_admin", "system_admin")) redirect("/dashboard");
  const { error, done } = await searchParams; const sb = admin();
  const { data } = await sb.rpc("rpc_open_unmatched", { p_actor: me.id });
  const { data: owedData } = await sb.rpc("rpc_refund_owed", { p_actor: me.id });
  const owed = (owedData ?? []) as { id: string; receipt: string; amount: number; note: string | null }[];
  const rows = (data ?? []) as { id: string; org_id: string | null; receipt: string; amount: number; reason: string; bill_ref: string | null; class_name: string | null; student_name: string | null; received_at: string }[];
  const orgs = [...new Set(rows.map((r) => r.org_id).filter(Boolean))] as string[];
  const [{ data: plans }, { data: enr }] = orgs.length || hasRole(me, "system_admin") ? await Promise.all([
    sb.from("fee_plans").select("id, org_id, name, amount, class_id, classes(name)").eq("active", true).limit(500),
    sb.from("enrollments").select("student_id, class_id").eq("status", "approved").limit(2000)]) : [{ data: [] }, { data: [] }];
  const ids = [...new Set((enr ?? []).map((e) => e.student_id))];
  const { data: profs } = ids.length ? await sb.from("profiles").select("id, full_name, admission_no").in("id", ids) : { data: [] };
  const prof = new Map((profs ?? []).map((p) => [p.id, p]));
  const studs = (enr ?? []).map((e) => ({ student_id: e.student_id, class_id: e.class_id, profiles: prof.get(e.student_id) ?? null }));
  return (
    <>
      <h1>Payments to match</h1>
      <p className="muted">Money that arrived through the Paybill but could not be matched automatically. Nobody gets access until you match it.</p>
      {done && <p className="badge ok" role="status">{done === "linked" ? "Payment matched and the student was told." : "Marked as needing a refund."}</p>}
      {error && <p className="err card" role="alert">{ERR[error] ?? ERR.failed}</p>}
      {owed.length > 0 && (<section className="card"><h2>Money to send back</h2>
        {owed.map((o) => <form key={o.id} action={markHeldRefunded} className="row"><input type="hidden" name="id" value={o.id} /><span>KES {Number(o.amount).toLocaleString("en-KE")} · {o.receipt}{o.note ? ` · ${o.note}` : ""}</span>
          <span style={{ display: "flex", gap: ".5rem" }}><input name="reference" placeholder="M-Pesa reference" aria-label="M-Pesa reference" required minLength={8} maxLength={20} /><button className="btn" type="submit">Mark sent</button></span></form>)}</section>)}
      {rows.length === 0 && <p className="card muted">Nothing waiting.</p>}
      {rows.map((r) => {
        const myPlans = ((plans ?? []) as unknown as { id: string; org_id: string; name: string; amount: number; class_id: string; classes: { name: string } | null }[]).filter((p) => Number(p.amount) === Number(r.amount) && (!r.org_id || p.org_id === r.org_id));
        const classIds = new Set(myPlans.map((p) => p.class_id));
        const myStuds = ((studs ?? []) as unknown as { student_id: string; class_id: string; profiles: { full_name: string; admission_no: string | null } | null }[]).filter((s) => classIds.has(s.class_id));
        return (
          <section className="card" key={r.id}>
            <div className="row"><div><strong>KES {Number(r.amount).toLocaleString("en-KE")}</strong> · {r.receipt}<div className="muted">{eat.format(new Date(r.received_at))} · account “{r.bill_ref ?? ""}”{r.student_name ? ` · ${r.student_name}` : ""}{r.class_name ? ` · ${r.class_name}` : ""}</div></div>
              <span className="badge">{WHY[r.reason] ?? r.reason}</span></div>
            <form action={linkPayment}><input type="hidden" name="id" value={r.id} /><div className="row" style={{ alignItems: "end" }}>
              <div><label htmlFor={`plan-${r.id}`}>Fee</label><select id={`plan-${r.id}`} name="plan" defaultValue=""><option value="" disabled>Fees of this amount</option>{myPlans.map((p) => <option key={p.id} value={p.id}>{p.classes?.name} · {p.name}</option>)}</select></div>
              <div><label htmlFor={`stu-${r.id}`}>Student</label><select id={`stu-${r.id}`} name="student" defaultValue=""><option value="" disabled>Choose student</option>{myStuds.map((s) => <option key={s.student_id + s.class_id} value={s.student_id}>{s.profiles?.full_name}{s.profiles?.admission_no ? ` (${s.profiles.admission_no})` : ""}</option>)}</select></div>
              <button className="btn" type="submit">Match and give access</button></div></form>
            <form action={flagRefund} className="row" style={{ justifyContent: "flex-start" }}><input type="hidden" name="id" value={r.id} />
              <input name="note" placeholder="Note (why a refund is needed)" aria-label="Refund note" /><button className="btn ghost" type="submit">Needs refund</button></form>
          </section>);
      })}
    </>
  );
}
