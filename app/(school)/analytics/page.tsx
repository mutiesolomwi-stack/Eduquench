import { redirect } from "next/navigation";
import { requireAdminMfa, hasRole } from "@/lib/auth";
import { admin } from "@/lib/supabase/admin";

interface A { students: number; classes: number; sessions_held: number; attendance_pct: number | null;
  by_class: { name: string; students: number; records: number; pct: number | null }[]; weekly: { week: string; records: number; pct: number }[];
  monthly_money: { month: string; collected: number; refunded: number; net: number }[]; at_risk: { student: string; class: string; attended: number; total: number; pct: number }[] }
const kes = (n: number) => `KES ${Number(n).toLocaleString("en-KE")}`;
const Bar = ({ pct, label }: { pct: number | null; label: string }) => (
  <div role="img" aria-label={`${label}: ${pct ?? "no data"}${pct === null ? "" : "%"}`} style={{ background: "#E8F6FF", borderRadius: 4, height: 14, minWidth: 120 }}>
    <div style={{ width: `${pct ?? 0}%`, background: "#0B3D91", height: 14, borderRadius: 4 }} /></div>);

export default async function Analytics({ searchParams }: { searchParams: Promise<{ org?: string }> }) {
  const me = await requireAdminMfa();
  if (!hasRole(me, "school_admin", "system_admin")) redirect("/dashboard");
  const { org } = await searchParams; const sb = admin();
  const mine = me.roles.filter((r) => r.role === "school_admin" && r.org_id).map((r) => r.org_id as string);
  const { data: orgs } = hasRole(me, "system_admin") ? await sb.from("organizations").select("id, name").order("name").limit(200) : { data: [] };
  const orgId = org && (mine.includes(org) || hasRole(me, "system_admin")) ? org : mine[0] ?? orgs?.[0]?.id;
  if (!orgId) return <p className="card muted">No school to show.</p>;
  const { data } = await sb.rpc("rpc_school_analytics", { p_actor: me.id, p_org: orgId });
  const a = data as A | null;
  if (!a) redirect("/overview");
  return (
    <>
      <h1>School analytics</h1>
      {(orgs?.length ?? 0) > 1 && <form method="get" className="row" style={{ justifyContent: "flex-start" }}><label htmlFor="org">School</label>
        <select id="org" name="org" defaultValue={orgId}>{orgs!.map((o) => <option key={o.id} value={o.id}>{o.name}</option>)}</select><button className="btn ghost" type="submit">Show</button></form>}
      <div className="card row"><div><div className="muted">Students</div><strong>{a.students}</strong></div><div><div className="muted">Classes</div><strong>{a.classes}</strong></div>
        <div><div className="muted">Sessions held</div><strong>{a.sessions_held}</strong></div><div><div className="muted">Attendance</div><strong>{a.attendance_pct ?? "–"}{a.attendance_pct === null ? "" : "%"}</strong></div></div>
      <section className="card"><h2>Attendance by class</h2>
        {a.by_class.length === 0 ? <p className="muted">No classes yet.</p> : <table><thead><tr><th>Class</th><th>Students</th><th>Rate</th><th></th></tr></thead><tbody>
          {a.by_class.map((c) => <tr key={c.name}><td>{c.name}</td><td>{c.students}</td><td>{c.pct === null ? "–" : `${c.pct}%`}</td><td><Bar pct={c.pct} label={c.name} /></td></tr>)}</tbody></table>}</section>
      <section className="card"><h2>Weekly attendance, last 8 weeks</h2>
        {a.weekly.length === 0 ? <p className="muted">No lessons recorded yet.</p> : <table><thead><tr><th>Week of</th><th>Records</th><th>Rate</th><th></th></tr></thead><tbody>
          {a.weekly.map((w) => <tr key={w.week}><td>{w.week}</td><td>{w.records}</td><td>{w.pct}%</td><td><Bar pct={w.pct} label={`Week of ${w.week}`} /></td></tr>)}</tbody></table>}</section>
      <section className="card"><h2>Money, last 6 months</h2>
        {a.monthly_money.length === 0 ? <p className="muted">No payments yet.</p> : <table><thead><tr><th>Month</th><th>Collected</th><th>Refunded</th><th>Net</th></tr></thead><tbody>
          {a.monthly_money.map((m) => <tr key={m.month}><td>{m.month}</td><td>{kes(m.collected)}</td><td>{kes(m.refunded)}</td><td><strong>{kes(m.net)}</strong></td></tr>)}</tbody></table>}</section>
      <section className="card"><h2>Learners to follow up</h2><p className="muted">Below 60% attendance after at least 3 lessons in a class.</p>
        {a.at_risk.length === 0 ? <p className="muted">Nobody is below 60%.</p> : <table><thead><tr><th>Student</th><th>Class</th><th>Attended</th><th>Rate</th></tr></thead><tbody>
          {a.at_risk.map((r, n) => <tr key={n}><td>{r.student}</td><td>{r.class}</td><td>{r.attended} of {r.total}</td><td>{r.pct}%</td></tr>)}</tbody></table>}</section>
    </>
  );
}
