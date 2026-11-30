import { NextResponse, type NextRequest } from "next/server";
import { getMe, hasRole, mfaBlocked } from "@/lib/auth";
import { authUrl, signState } from "@/lib/google/meet";
import { googleConfigured, googleRedirect, stateSecret } from "@/lib/google/server";

/** Teacher starts connecting their Google account (only the calendar-events permission is requested). */
export async function GET(req: NextRequest) {
  const me = await getMe();
  if (!me) return NextResponse.redirect(new URL("/sign-in?next=/sessions", req.url));
  if (mfaBlocked(me) || !hasRole(me, "teacher", "assistant", "school_admin", "system_admin") || !googleConfigured()) return NextResponse.redirect(new URL("/sessions?google=unavailable", req.url));
  return NextResponse.redirect(authUrl(process.env.GOOGLE_CLIENT_ID!, googleRedirect(), signState(me.id, stateSecret())));
}
