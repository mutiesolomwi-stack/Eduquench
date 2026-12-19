import { notFound, redirect } from "next/navigation";
import { requireAdminMfa, hasRole } from "@/lib/auth";
import { admin } from "@/lib/supabase/admin";
import { isSessionStaff, loadSession } from "@/lib/access";
import { matchParticipant } from "./actions";

const ERR: Record<string, string> = { pick: "Choose a student first.", denied: "You cannot change this class.", rule: "That participant is already matched, or the student is not approved in this class.", failed: "That did not work. Try again." };
const mins = (s: number) => `${Math.round(s / 60)} min`;

export default async function Attendees({ params, searchParams }: { params: Promise<{ id: string }>; searchParams: Promise<{ error?: string; done?: string }> }) {
  const me = await requireAdminMfa(); const { id } = await params; const { error, done } = await searchParams;
  if (!hasRole(me, "teacher", "school_admin", "system_admin")) redirect("/dashboard");
  const s = await loadSession(id); if (!s) return notFound();
  if (!(await isSessionStaff(me, s))) redirect("/sessions");
  const sb = admin();
  const [{ data: un }, { data: enr }, { data: sync }] = await Promise.all([
    sb.rpc("rpc_platform_unmatched", { p_actor: me.id, p_session: id }),
    sb.from("enrollments").select("student_id").eq("class_id", s.class_id).eq("status", "approved"),
    sb.from("platform_syncs").select("state, last_error").eq("session_id", id).maybeSingle()]);
  const ids = (enr ?? []).map((e) => e.student_id);
  const { data: names } = ids.length ? await sb.from("profiles").select("id, full_name").in("id", ids).order("full_name") : { data: [] };
  const rows = (un ?? []) as { id: string; kind: string; display_name: string; platform_user: string | null; seconds_present: number }[];
  return (
    <>
      <h1>Who was in the meeting</h1>
      <p className="muted">{s.title}. Google tells us who joined the Meet. A participant is matched to a student only by their Google account, never by name, because anyone can type any name. Pick the student for each one below; tick "Remember" so the same Google account matches by itself next time.</p>
      {sync && <p className="muted">Google report: {sync.state === "done" ? "received" : sync.state === "needs_reconnect" ? "the organiser must reconnect Google" : sync.state === "error" ? `could not be fetched (${sync.last_error ?? "error"})` : "not ready yet, we keep trying"}.</p>}
      {!sync && <p className="muted">The Google report is fetched automatically after the lesson ends, for Meet links made through Eduquench.</p>}
      {done && <p className="badge ok" role="status">Matched.</p>}
      {error && <p className="err card" role="alert">{ERR[error] ?? ERR.failed}</p>}
      {rows.length === 0 && <p className="card muted">Nobody is waiting to be matched.</p>}
      {rows.map((r) => (
        <form className="card row" action={matchParticipant} key={r.id} style={{ gap: ".5rem", flexWrap: "wrap" }}>
          <input type="hidden" name="session" value={id} /><input type="hidden" name="participant" value={r.id} />
          <span><strong>{r.display_name || "(no name)"}</strong> <span className="badge neutral">{r.kind === "signed_in" ? "Google account" : r.kind === "anonymous" ? "not signed in" : "phone"}</span> <span className="muted">{mins(r.seconds_present)}</span></span>
          <select name="student" defaultValue="" aria-label={`Student for ${r.display_name || "this participant"}`}><option value="">Choose student</option>{(names ?? []).map((n) => <option key={n.id} value={n.id}>{n.full_name}</option>)}</select>
          {r.kind === "signed_in" && r.platform_user && <label style={{ fontWeight: 400 }}><input type="checkbox" name="remember" value="1" /> Remember this Google account</label>}
          <button className="btn" type="submit">Match</button>
        </form>))}
    </>
  );
}
