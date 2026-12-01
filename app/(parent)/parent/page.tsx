import { redirect } from "next/navigation";
import { requireMe, hasRole } from "@/lib/auth";
import { admin } from "@/lib/supabase/admin";

const eat = new Intl.DateTimeFormat("en-KE", { timeZone: "Africa/Nairobi", weekday: "short", day: "numeric", month: "short", hour: "2-digit", minute: "2-digit" });
const LABEL: Record<string, string> = { verified_present: "Present", late: "Late", left_early: "Left early", partial: "Partly present", pending_review: "Being checked", excused: "Excused", absent: "Absent", overridden: "Adjusted by teacher" };
interface Overview { name: string; classes: { name: string; total: number; attended: number; pct: number }[]; recent: { title: string; class: string; starts_at: string; status: string }[];
  upcoming: { title: string; class: string; starts_at: string }[]; payments: { receipt: string; amount: number; paid_at: string; state: string; class: string | null }[] }

/** Read-only. Everything here comes from rpc_child_overview, which returns nothing unless the school linked this parent to a child under 18. */
export default async function Parent({ searchParams }: { searchParams: Promise<{ linked?: string }> }) {
  const me = await requireMe();
  if (!hasRole(me, "parent")) redirect("/dashboard");
  const { linked } = await searchParams; const sb = admin();
  const { data } = await sb.rpc("rpc_my_children", { p_guardian: me.id });
  const kids = (data ?? []) as { student_id: string; full_name: string; school: string }[];
  const views = await Promise.all(kids.map(async (k) => ({ k, o: ((await sb.rpc("rpc_child_overview", { p_guardian: me.id, p_student: k.student_id })).data ?? null) as Overview | null })));
  return (
    <>
      <h1>My children</h1>
      {linked && <p className="badge ok" role="status">You are now linked. You can see attendance, lessons and payments below.</p>}
      {kids.length === 0 && <p className="card muted">No children linked yet. Ask the school office for a parent link. Learners who turn 18 manage their own records.</p>}
      {views.map(({ k, o }) => o && (
        <section className="card" key={k.student_id}>
          <h2>{o.name} <span className="muted">· {k.school}</span></h2>
          <h3>Attendance by class</h3>
          {o.classes.length === 0 ? <p className="muted">No lessons recorded yet.</p> :
            <table><thead><tr><th>Class</th><th>Attended</th><th>Rate</th></tr></thead><tbody>{o.classes.map((c) => <tr key={c.name}><td>{c.name}</td><td>{c.attended} of {c.total}</td><td>{c.pct}%</td></tr>)}</tbody></table>}
          <h3>Recent lessons</h3>
          {o.recent.length === 0 ? <p className="muted">Nothing yet.</p> :
            <table><tbody>{o.recent.map((r, n) => <tr key={n}><td>{eat.format(new Date(r.starts_at))}</td><td>{r.class}: {r.title}</td><td>{LABEL[r.status] ?? r.status}</td></tr>)}</tbody></table>}
          <h3>Coming up</h3>
          {o.upcoming.length === 0 ? <p className="muted">No lessons scheduled.</p> :
            <ul>{o.upcoming.map((u, n) => <li key={n}>{eat.format(new Date(u.starts_at))} · {u.class}: {u.title}</li>)}</ul>}
          <h3>Payments</h3>
          {o.payments.length === 0 ? <p className="muted">No payments yet.</p> :
            <table><tbody>{o.payments.map((p) => <tr key={p.receipt}><td>{eat.format(new Date(p.paid_at))}</td><td>{p.class ?? ""}</td><td>KES {Number(p.amount).toLocaleString("en-KE")}</td><td>{p.receipt}{p.state === "refunded" ? " (refunded)" : ""}</td></tr>)}</tbody></table>}
        </section>))}
    </>
  );
}
