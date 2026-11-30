import { NextResponse, type NextRequest } from "next/server";
import { getMe, mfaBlocked } from "@/lib/auth";
import { admin } from "@/lib/supabase/admin";
import { isSessionStaff, loadSession } from "@/lib/access";
import { createMeetFor, googleConfigured } from "@/lib/google/server";
import { ReconnectRequired } from "@/lib/google/meet";

/** Creates a Google Meet link for this session on the signed-in teacher's own calendar and stores it. */
export async function POST(_: NextRequest, ctx: { params: Promise<{ id: string }> }) {
  const { id } = await ctx.params;
  const me = await getMe(); const s = await loadSession(id);
  if (me && mfaBlocked(me)) return NextResponse.json({ error: "mfa_required" }, { status: 403 });
  if (!me || !s) return NextResponse.json({ error: "bad_request" }, { status: 400 });
  if (!(await isSessionStaff(me, s))) return NextResponse.json({ error: "forbidden" }, { status: 403 });
  if (!googleConfigured()) return NextResponse.json({ error: "not_configured" }, { status: 501 });
  if (!["scheduled", "live"].includes(s.status)) return NextResponse.json({ error: "session_over" }, { status: 409 });
  try {
    const m = await createMeetFor(me.id, s);
    const { error } = await admin().rpc("rpc_set_meeting", { p_actor: me.id, p_session: id, p_url: m.url, p_external: m.eventId });
    if (error) return NextResponse.json({ error: error.code === "42501" ? "forbidden" : "failed" }, { status: error.code === "42501" ? 403 : 400 });
    return NextResponse.json({ ok: true });
  } catch (e) {
    if (e instanceof ReconnectRequired) return NextResponse.json({ error: "reconnect" }, { status: 409 });
    const m = e instanceof Error ? e.message : "";
    return NextResponse.json({ error: m === "google_not_connected" ? "not_connected" : "google_failed" }, { status: m === "google_not_connected" ? 409 : 502 });
  }
}
