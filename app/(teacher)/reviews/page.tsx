import { redirect } from "next/navigation";
import { requireAdminMfa, hasRole } from "@/lib/auth";
import { admin } from "@/lib/supabase/admin";
import { ClaimRow, DeviceRow } from "./rows";
import { resolveFlag } from "./actions";

const KIND: Record<string, string> = { not_in_meeting: "Eduquench saw this student, but no one in the meeting matched them", short_stay: "Eduquench says present, but the meeting shows only a short stay", platform_only: "The meeting shows this student there, but Eduquench saw nothing" };

export default async function Reviews() {
  const me = await requireAdminMfa();
  if (!hasRole(me, "teacher", "school_admin", "system_admin")) redirect("/dashboard");
  const sb = admin();
  const [{ data: claims }, { data: devices }, { data: flagData }] = await Promise.all([sb.rpc("rpc_pending_claims", { p_actor: me.id }), sb.rpc("rpc_pending_devices", { p_actor: me.id }), sb.rpc("rpc_reconciliation_flags", { p_actor: me.id })]);
  const flags = (flagData ?? []) as { flag_id: string; kind: string; session_id: string; session_title: string; class_name: string; student_name: string; platform_seconds: number; eduquench_seconds: number }[];
  const dev = (devices ?? []) as { device_id: string; student_id: string; label: string | null; requested_at: string }[];
  const { data: names } = dev.length ? await sb.from("profiles").select("id, full_name").in("id", dev.map((d) => d.student_id)) : { data: [] };
  const nm = new Map((names ?? []).map((n) => [n.id, n.full_name]));
  const cl = (claims ?? []) as { claim_id: string; session_title: string; class_name: string; student_name: string; note: string; current_status: string | null }[];
  return (
    <>
      <h1>Reviews</h1>
      <section><h2>Connection-problem requests</h2>
        {cl.length === 0 && <p className="card muted">Nothing waiting.</p>}
        {cl.map((c) => <ClaimRow key={c.claim_id} id={c.claim_id} student={c.student_name} session={`${c.class_name}: ${c.session_title}`} note={c.note} current={c.current_status} />)}</section>
      <section><h2>New-device requests</h2>
        {dev.length === 0 && <p className="card muted">Nothing waiting.</p>}
        {dev.map((d) => <DeviceRow key={d.device_id} id={d.device_id} student={nm.get(d.student_id) ?? "Student"} label={d.label ?? "browser"} when={d.requested_at} />)}</section>
      <section><h2>Differences with the meeting platform</h2>
        <p className="muted">These records wait as "pending review" until you decide. Look at the evidence, then add a note. To change the status itself, use the override on the class report.</p>
        {flags.length === 0 && <p className="card muted">Nothing waiting.</p>}
        {flags.map((f) => <form className="card" action={resolveFlag} key={f.flag_id}>
          <input type="hidden" name="flag" value={f.flag_id} />
          <strong>{f.student_name}</strong> · {f.class_name}: {f.session_title}
          <div>{KIND[f.kind] ?? f.kind}. Meeting: {Math.round(f.platform_seconds / 60)} min. Eduquench: {Math.round(f.eduquench_seconds / 60)} min.</div>
          <div className="row" style={{ justifyContent: "flex-start", gap: ".5rem", flexWrap: "wrap" }}>
            <input name="note" required minLength={3} maxLength={500} placeholder="What you checked" aria-label="What you checked" /><button className="btn" type="submit">Mark as checked</button>
            <a href={`/sessions/${f.session_id}/attendees`}>Who was in the meeting</a></div></form>)}</section>
    </>
  );
}
