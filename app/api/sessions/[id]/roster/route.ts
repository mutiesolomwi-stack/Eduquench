import { NextResponse, type NextRequest } from "next/server";
import { getMe, mfaBlocked } from "@/lib/auth";
import { admin } from "@/lib/supabase/admin";

export async function GET(_: NextRequest, ctx: { params: Promise<{ id: string }> }) {
  const { id } = await ctx.params; const me = await getMe();
  if (!me) return NextResponse.json({ error: "signin" }, { status: 401 });
  if (mfaBlocked(me)) return NextResponse.json({ error: "mfa_required" }, { status: 403 });
  const { data, error } = await admin().rpc("rpc_live_roster", { p_actor: me.id, p_session: id });
  if (error) return NextResponse.json({ error: error.code === "42501" ? "forbidden" : "failed" }, { status: error.code === "42501" ? 403 : 400 });
  return NextResponse.json({ rows: data }, { headers: { "Cache-Control": "no-store" } });
}
