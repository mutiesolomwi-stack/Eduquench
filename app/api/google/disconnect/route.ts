import { NextResponse, type NextRequest } from "next/server";
import { getMe, mfaBlocked } from "@/lib/auth";
import { admin } from "@/lib/supabase/admin";

export async function POST(req: NextRequest) {
  const me = await getMe();
  if (!me || mfaBlocked(me)) return NextResponse.json({ error: "forbidden" }, { status: 403 });
  await admin().rpc("rpc_delete_integration", { p_user: me.id, p_provider: "google" });
  return NextResponse.redirect(new URL("/sessions", req.url), 303);
}
