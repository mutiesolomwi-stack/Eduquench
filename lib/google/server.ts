import "server-only";
import { createHash, randomUUID } from "node:crypto";
import { admin } from "../supabase/admin";
import { keyFromEnv, open, seal } from "../crypto-box";
import { accessToken, createMeet, exchangeCode, ReconnectRequired, type Fetch } from "./meet";
import { fetchMeetParticipants, lookupEmail, meetingCode, type ReportResult } from "./meet-reports";

const f: Fetch = (url, init) => fetch(url, init);
export const googleConfigured = () => !!(process.env.GOOGLE_CLIENT_ID && process.env.GOOGLE_CLIENT_SECRET && process.env.TOKEN_ENC_KEY);
export const googleRedirect = () => `${process.env.APP_URL}/api/google/callback`;
const creds = () => ({ clientId: process.env.GOOGLE_CLIENT_ID!, clientSecret: process.env.GOOGLE_CLIENT_SECRET! });
/** HMAC key for the OAuth state, derived so the same secret is not reused raw for two purposes. */
export const stateSecret = () => createHash("sha256").update("oauth-state:" + process.env.TOKEN_ENC_KEY).digest("base64");

export async function googleStatus(userId: string): Promise<{ connected: boolean; email: string | null }> {
  const { data } = await admin().rpc("rpc_get_integration", { p_user: userId, p_provider: "google" });
  const i = data as { email: string | null } | null;
  return { connected: !!i, email: i?.email ?? null };
}

export async function saveGoogle(userId: string, code: string) {
  const { refreshToken, email } = await exchangeCode(f, { ...creds(), redirectUri: googleRedirect() }, code);
  await admin().rpc("rpc_save_integration", { p_user: userId, p_provider: "google", p_token_enc: seal(refreshToken, keyFromEnv(process.env.TOKEN_ENC_KEY), userId), p_email: email });
}

export async function createMeetFor(userId: string, session: { id: string; title: string; starts_at: string; ends_at: string }) {
  const { data } = await admin().rpc("rpc_get_integration", { p_user: userId, p_provider: "google" });
  const i = data as { token: string } | null;
  if (!i) throw new Error("google_not_connected");
  const refresh = open(i.token, keyFromEnv(process.env.TOKEN_ENC_KEY), userId);
  const token = await accessToken(f, creds(), refresh);
  return createMeet(f, token, { title: session.title, startsAt: session.starts_at, endsAt: session.ends_at, requestId: randomUUID() });
}

/** Fetches the participant list of an ended Meet session with the organiser's own Google connection. */
export async function reportFor(userId: string, session: { meeting_url: string | null; starts_at: string; ends_at: string }): Promise<ReportResult> {
  const code = meetingCode(session.meeting_url);
  if (!code) return { kind: "no_data", detail: "not a Google Meet link" };
  const { data } = await admin().rpc("rpc_get_integration", { p_user: userId, p_provider: "google" });
  const i = data as { token: string } | null;
  if (!i) return { kind: "reconnect" };
  try {
    const token = await accessToken(f, creds(), open(i.token, keyFromEnv(process.env.TOKEN_ENC_KEY), userId));
    return await fetchMeetParticipants(f, token, { code, startsAt: session.starts_at, endsAt: session.ends_at, email: (u) => lookupEmail(f, token, u) });
  } catch (e) {
    if (e instanceof ReconnectRequired) return { kind: "reconnect" };
    return { kind: "retry", detail: e instanceof Error ? e.message.slice(0, 100) : "failed" };
  }
}
