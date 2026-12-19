import { NextResponse, type NextRequest } from "next/server";
import { admin } from "@/lib/supabase/admin";
import { authorisedJob, denied } from "@/lib/jobs";
import { notifyMany } from "@/lib/notify/send";
import { googleConfigured, reportFor } from "@/lib/google/server";

interface Due { session_id: string; organizer: string; meeting_url: string; starts_at: string; ends_at: string }

/** Every 10 minutes: for ended Google Meet sessions, fetch who attended and compare with Eduquench's own evidence. */
export async function GET(req: NextRequest) {
  if (!authorisedJob(req)) return denied();
  if (!googleConfigured()) return NextResponse.json({ enabled: false });
  const sb = admin(), out = { checked: 0, done: 0, no_data: 0, reconnect: 0, retry: 0 };
  const { data } = await sb.rpc("rpc_sessions_to_reconcile", { p_limit: 3 });
  for (const s of (data ?? []) as Due[]) {
    out.checked++;
    const r = await reportFor(s.organizer, { meeting_url: s.meeting_url, starts_at: s.starts_at, ends_at: s.ends_at });
    if (r.kind === "ok") {
      const { error } = await sb.rpc("rpc_platform_store", { p_session: s.session_id, p_participants: r.participants.map((p) => ({ id: p.id, kind: p.kind, user: p.user, name: p.name, email: p.email, joined: p.joined, left: p.left, seconds: p.seconds })) });
      await sb.rpc("rpc_platform_sync_result", { p_session: s.session_id, p_state: error ? "retry" : "done", p_error: error ? error.message.slice(0, 150) : null });
      if (error) out.retry++; else out.done++;
    } else if (r.kind === "reconnect") {
      await sb.rpc("rpc_platform_sync_result", { p_session: s.session_id, p_state: "needs_reconnect", p_error: "Google must be reconnected" });
      const { data: org } = await sb.from("sessions").select("org_id").eq("id", s.session_id).maybeSingle();
      if (org) await notifyMany([s.organizer], { org: org.org_id, kind: "google.reconnect", title: "Reconnect Google", body: "Eduquench cannot read who attended your Meet lessons. Reconnect Google on the Sessions page to allow it.", channels: ["push"], dedupe: (id) => `greconnect:${id}:${new Date().toISOString().slice(0, 10)}` });
      out.reconnect++;
    } else {
      await sb.rpc("rpc_platform_sync_result", { p_session: s.session_id, p_state: r.kind === "no_data" ? "no_data" : "retry", p_error: r.detail.slice(0, 150) });
      if (r.kind === "no_data") out.no_data++; else out.retry++;
    }
  }
  return NextResponse.json({ enabled: true, ...out });
}
