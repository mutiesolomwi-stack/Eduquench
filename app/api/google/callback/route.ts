import { NextResponse, type NextRequest } from "next/server";
import { getMe, mfaBlocked } from "@/lib/auth";
import { verifyState } from "@/lib/google/meet";
import { googleConfigured, saveGoogle, stateSecret } from "@/lib/google/server";

export async function GET(req: NextRequest) {
  const to = (q: string) => NextResponse.redirect(new URL(`/sessions?google=${q}`, req.url));
  const me = await getMe(); const p = req.nextUrl.searchParams;
  if (!me || mfaBlocked(me) || !googleConfigured()) return to("unavailable");
  const code = p.get("code"), state = p.get("state");
  if (p.get("error") || !code || !state || !verifyState(state, me.id, stateSecret())) return to("failed");
  try { await saveGoogle(me.id, code); } catch { return to("failed"); }
  return to("connected");
}
