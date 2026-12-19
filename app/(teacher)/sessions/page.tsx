import { requireAdminMfa, hasRole } from "@/lib/auth";
import { redirect } from "next/navigation";
import { supabaseServer } from "@/lib/supabase/server";
import { SessionControls } from "./controls";
import { MeetButton } from "./meet-button";
import { admin } from "@/lib/supabase/admin";
import { googleConfigured, googleStatus } from "@/lib/google/server";
import Link from "next/link";

const eat = new Intl.DateTimeFormat("en-KE", { timeZone: "Africa/Nairobi", weekday: "short", day: "numeric", month: "short", hour: "2-digit", minute: "2-digit" });

export default async function TeacherSessions({ searchParams }: { searchParams: Promise<{ google?: string }> }) {
  const { google } = await searchParams;
  const me = await requireAdminMfa();
  if (!hasRole(me, "teacher", "assistant", "school_admin", "system_admin")) redirect("/dashboard");
  const sb = await supabaseServer();
  const from = new Date(Date.now() - 6 * 3600_000).toISOString(), to = new Date(Date.now() + 7 * 86400_000).toISOString();
  const { data: sessions } = await sb.from("sessions").select("id, title, starts_at, ends_at, status").gte("ends_at", from).lte("starts_at", to).order("starts_at");
  const ids = (sessions ?? []).map((s) => s.id);
  const { data: links } = ids.length ? await admin().from("sessions").select("id, meeting_url").in("id", ids) : { data: [] };
  const hasLink = new Set((links ?? []).filter((l) => l.meeting_url).map((l) => l.id));
  const g = googleConfigured() ? await googleStatus(me.id) : null;
  const GMSG: Record<string, string> = { connected: "Google account connected.", failed: "Google connection failed. Try again.", unavailable: "Google Meet is not set up on this server." };
  return (
    <>
      {google && <p className="card" role="status">{GMSG[google] ?? ""}</p>}
      {g && <section className="card row"><span>{g.connected ? `Google connected${g.email ? ` as ${g.email}` : ""}. Meet links are created on your calendar.` : "Connect Google to create Meet links automatically."}</span>
        {g.connected ? <form action="/api/google/disconnect" method="post"><button className="btn ghost">Disconnect</button></form> : <a className="btn" href="/api/google/connect">Connect Google</a>}</section>}
      <div className="row"><h1>Sessions</h1><a className="btn" href="/sessions/new">New session</a></div>
      {(sessions ?? []).length === 0 && <p className="card muted">No sessions in the next week.</p>}
      {(sessions ?? []).map((s) => (
        <section className="card" key={s.id}>
          <div className="row"><div><strong>{s.title}</strong><div className="muted">{eat.format(new Date(s.starts_at))} · {s.status}</div></div></div>
          {g?.connected && ["scheduled", "live"].includes(s.status) && <MeetButton sessionId={s.id} hasLink={hasLink.has(s.id)} />}
          <SessionControls sessionId={s.id} status={s.status} />
          <p><Link href={`/sessions/${s.id}/live`}>Open live monitor</Link>{s.status === "ended" && <> · <Link href={`/sessions/${s.id}/attendees`}>Who was in the meeting</Link></>}</p>
        </section>
      ))}
    </>
  );
}
