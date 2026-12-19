/** Google OAuth + Calendar "create a Meet link". Network access is injected; nothing here reads the environment. */
import { createHmac, timingSafeEqual } from "node:crypto";

import { REPORT_SCOPE } from "./meet-reports.ts";

/** calendar.events creates the Meet link; meetings.space.readonly reads who attended afterwards (teachers who connected before must reconnect once). */
export const SCOPES = `openid email https://www.googleapis.com/auth/calendar.events ${REPORT_SCOPE}`;
type Res = { status: number; ok: boolean; json: () => Promise<unknown> };
export type Fetch = (url: string, init?: { method?: string; headers?: Record<string, string>; body?: string }) => Promise<Res>;

// ---- signed state: ties the OAuth round trip to the signed-in teacher and stops forged callbacks ----
export function signState(userId: string, secret: string, now = Date.now()): string {
  const body = Buffer.from(JSON.stringify({ u: userId, t: now })).toString("base64url");
  return body + "." + createHmac("sha256", secret).update(body).digest("base64url");
}
export function verifyState(state: string, userId: string, secret: string, now = Date.now(), maxAgeMs = 10 * 60_000): boolean {
  const [body, mac] = state.split(".");
  if (!body || !mac) return false;
  const want = createHmac("sha256", secret).update(body).digest("base64url");
  if (want.length !== mac.length || !timingSafeEqual(Buffer.from(want), Buffer.from(mac))) return false;
  try { const s = JSON.parse(Buffer.from(body, "base64url").toString()) as { u: string; t: number }; return s.u === userId && now - s.t >= 0 && now - s.t <= maxAgeMs; }
  catch { return false; }
}

export function authUrl(clientId: string, redirectUri: string, state: string): string {
  const q = new URLSearchParams({ client_id: clientId, redirect_uri: redirectUri, response_type: "code", scope: SCOPES,
    access_type: "offline", prompt: "consent", include_granted_scopes: "true", state });
  return "https://accounts.google.com/o/oauth2/v2/auth?" + q;
}

const form = (o: Record<string, string>) => ({ method: "POST", headers: { "Content-Type": "application/x-www-form-urlencoded" }, body: new URLSearchParams(o).toString() });

export async function exchangeCode(f: Fetch, c: { clientId: string; clientSecret: string; redirectUri: string }, code: string):
  Promise<{ refreshToken: string; email: string | null }> {
  const r = await f("https://oauth2.googleapis.com/token", form({ code, client_id: c.clientId, client_secret: c.clientSecret, redirect_uri: c.redirectUri, grant_type: "authorization_code" }));
  const j = (await r.json().catch(() => ({}))) as { refresh_token?: string; id_token?: string };
  if (!r.ok || !j.refresh_token) throw new Error("google_no_refresh_token");
  let email: string | null = null;
  try { email = (JSON.parse(Buffer.from(String(j.id_token).split(".")[1], "base64url").toString()) as { email?: string }).email ?? null; } catch { /* optional */ }
  return { refreshToken: j.refresh_token, email };
}

export class ReconnectRequired extends Error { constructor() { super("google_reconnect_required"); } }

export async function accessToken(f: Fetch, c: { clientId: string; clientSecret: string }, refreshToken: string): Promise<string> {
  const r = await f("https://oauth2.googleapis.com/token", form({ client_id: c.clientId, client_secret: c.clientSecret, refresh_token: refreshToken, grant_type: "refresh_token" }));
  const j = (await r.json().catch(() => ({}))) as { access_token?: string; error?: string };
  if (j.error === "invalid_grant") throw new ReconnectRequired();       // revoked or expired: the teacher must reconnect
  if (!r.ok || !j.access_token) throw new Error("google_token_failed");
  return j.access_token;
}

interface Ev { id?: string; hangoutLink?: string; conferenceData?: { entryPoints?: { entryPointType: string; uri: string }[]; createRequest?: { status?: { statusCode?: string } } } }
const linkOf = (e: Ev): string | null => e.hangoutLink ?? e.conferenceData?.entryPoints?.find((p) => p.entryPointType === "video")?.uri ?? null;

/** Creates a calendar event on the teacher's own calendar with a Meet link. No attendees are added, so no student is emailed an invite
 *  and no student contact reaches Google. Returns https link + event id. */
export async function createMeet(f: Fetch, token: string, ev: { title: string; startsAt: string; endsAt: string; requestId: string },
  sleep: (ms: number) => Promise<void> = (ms) => new Promise((r) => setTimeout(r, ms))): Promise<{ url: string; eventId: string }> {
  const auth = { Authorization: `Bearer ${token}`, "Content-Type": "application/json" };
  const r = await f("https://www.googleapis.com/calendar/v3/calendars/primary/events?conferenceDataVersion=1", { method: "POST", headers: auth,
    body: JSON.stringify({ summary: ev.title, start: { dateTime: ev.startsAt, timeZone: "Africa/Nairobi" }, end: { dateTime: ev.endsAt, timeZone: "Africa/Nairobi" },
      conferenceData: { createRequest: { requestId: ev.requestId, conferenceSolutionKey: { type: "hangoutsMeet" } } } }) });
  if (r.status === 401) throw new ReconnectRequired();
  if (r.status === 403) throw new Error("google_calendar_forbidden");
  if (!r.ok) throw new Error(`google_calendar_${r.status}`);
  let e = (await r.json()) as Ev;
  for (let i = 0; i < 3 && !linkOf(e) && e.id; i++) {                          // Meet creation can finish a moment after the event
    await sleep(800);
    const g = await f(`https://www.googleapis.com/calendar/v3/calendars/primary/events/${encodeURIComponent(e.id)}`, { headers: auth });
    if (g.ok) e = (await g.json()) as Ev;
  }
  const url = linkOf(e);
  if (!url || !/^https:\/\//.test(url) || !e.id) throw new Error("google_no_meet_link");
  return { url, eventId: e.id };
}
