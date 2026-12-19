/** Google Meet REST API (v2): who was in a meeting and for how long. Network access is injected; nothing here reads the environment.
 *  Participants are never matched here: this only reads. The database matches by Google account, never by name. */

export const REPORT_SCOPE = "https://www.googleapis.com/auth/meetings.space.readonly";
type Res = { status: number; ok: boolean; json: () => Promise<unknown> };
export type Fetch = (url: string, init?: { method?: string; headers?: Record<string, string> }) => Promise<Res>;

export interface MeetParticipant { id: string; kind: "signed_in" | "anonymous" | "phone"; user: string | null; name: string; email: string | null; joined: string; left: string; seconds: number }
export type ReportResult = { kind: "ok"; participants: MeetParticipant[] } | { kind: "no_data"; detail: string } | { kind: "reconnect" } | { kind: "retry"; detail: string };

/** abc-defg-hij from https://meet.google.com/abc-defg-hij (query strings and trailing paths allowed). */
export const meetingCode = (url: string | null | undefined): string | null => /^https:\/\/meet\.google\.com\/([a-z]{3}-[a-z]{4}-[a-z]{3})(?:[/?#]|$)/.exec(url ?? "")?.[1] ?? null;

/** Seconds covered by the union of intervals (a student on two devices at once is counted once). Bad intervals are ignored. */
export function mergedSeconds(iv: { start: string; end: string }[]): number {
  const a = iv.map((i) => [Date.parse(i.start), Date.parse(i.end)] as const).filter(([s, e]) => Number.isFinite(s) && Number.isFinite(e) && e > s).sort((x, y) => x[0] - y[0]);
  let total = 0, cs = 0, ce = 0;
  for (const [s, e] of a) { if (ce === 0 || s > ce) { total += ce - cs; cs = s; ce = e; } else if (e > ce) ce = e; }
  return Math.round((total + (ce - cs)) / 1000);
}

const API = "https://meet.googleapis.com/v2";
const get = async (f: Fetch, token: string, url: string): Promise<Res | null> => { try { return await f(url, { headers: { Authorization: `Bearer ${token}` } }); } catch { return null; } };
const fail = (r: Res | null): ReportResult | null => !r ? { kind: "retry", detail: "network error" } : r.status === 401 || r.status === 403 ? { kind: "reconnect" }
  : r.status === 429 || r.status >= 500 ? { kind: "retry", detail: `meet ${r.status}` } : r.ok ? null : { kind: "retry", detail: `meet ${r.status}` };
interface Page { nextPageToken?: string }

async function pages<T>(f: Fetch, token: string, url: string, key: string, maxPages = 20): Promise<{ items: T[] } | ReportResult> {
  const items: T[] = []; let tok = "";
  for (let i = 0; i < maxPages; i++) {
    const r = await get(f, token, url + (tok ? `${url.includes("?") ? "&" : "?"}pageToken=${encodeURIComponent(tok)}` : ""));
    const bad = fail(r); if (bad) return bad;
    const j = (await r!.json().catch(() => null)) as (Page & Record<string, unknown>) | null;
    if (!j) return { kind: "retry", detail: "unreadable answer" };
    items.push(...((j[key] as T[] | undefined) ?? []));
    if (!j.nextPageToken) return { items };
    tok = j.nextPageToken;
  }
  return { kind: "retry", detail: "too many pages" };
}
const isResult = (x: unknown): x is ReportResult => !!x && typeof (x as { kind?: unknown }).kind === "string";

interface Rec { name: string; startTime?: string; endTime?: string }
interface Part { name: string; earliestStartTime?: string; latestEndTime?: string; signedinUser?: { user?: string; displayName?: string }; anonymousUser?: { displayName?: string }; phoneUser?: { displayName?: string } }
interface PSess { startTime?: string; endTime?: string }

/** Reads every conference record of this meeting code that overlaps the session (a code can be reused), and every participant's sessions.
 *  email: optional best-effort lookup of a signed-in account's email; it may return null (privacy settings, account type). */
export async function fetchMeetParticipants(f: Fetch, token: string, a: { code: string; startsAt: string; endsAt: string; now?: number; budgetMs?: number;
  email?: (user: string) => Promise<string | null> }): Promise<ReportResult> {
  const t0 = a.now ?? Date.now(), budget = a.budgetMs ?? 200_000, clock = () => (a.now !== undefined ? a.now : Date.now());
  const recs = await pages<Rec>(f, token, `${API}/conferenceRecords?pageSize=50&filter=${encodeURIComponent(`space.meeting_code = "${a.code}"`)}`, "conferenceRecords", 3);
  if (isResult(recs)) return recs;
  const lo = Date.parse(a.startsAt) - 3600_000, hi = Date.parse(a.endsAt) + 3600_000;
  const mine = recs.items.filter((r) => Date.parse(r.startTime ?? "") < hi && (r.endTime ? Date.parse(r.endTime) : Infinity) > lo);
  if (mine.length === 0) return { kind: "no_data", detail: "no conference record for this meeting yet" };
  if (mine.some((r) => !r.endTime)) return { kind: "retry", detail: "the meeting is still running" };

  const out = new Map<string, MeetParticipant>();
  let emailFails = 0;
  for (const rec of mine) {
    const ps = await pages<Part>(f, token, `${API}/${rec.name}/participants?pageSize=250`, "participants");
    if (isResult(ps)) return ps;
    if (out.size + ps.items.length > 1500) return { kind: "retry", detail: "too many participants" };
    for (const p of ps.items) {
      if (clock() - t0 > budget) return { kind: "retry", detail: "ran out of time" };
      const ss = await pages<PSess>(f, token, `${API}/${p.name}/participantSessions?pageSize=250`, "participantSessions", 5);
      if (isResult(ss)) return ss;
      const iv = ss.items.map((s) => ({ start: s.startTime ?? "", end: s.endTime ?? rec.endTime ?? "" }));
      const seconds = mergedSeconds(iv);
      const starts = iv.map((i) => Date.parse(i.start)).filter(Number.isFinite), ends = iv.map((i) => Date.parse(i.end)).filter(Number.isFinite);
      if (starts.length === 0 || ends.length === 0) continue;
      const user = p.signedinUser?.user ?? null, kind = p.signedinUser ? "signed_in" : p.phoneUser ? "phone" : "anonymous";
      let email: string | null = null;
      if (kind === "signed_in" && user && a.email && emailFails < 5) { email = await a.email(user).catch(() => null); if (!email) emailFails++; else emailFails = 0; }
      out.set(p.name, { id: p.name, kind, user, name: (p.signedinUser?.displayName ?? p.anonymousUser?.displayName ?? p.phoneUser?.displayName ?? "").slice(0, 200), email,
        joined: new Date(Math.min(...starts)).toISOString(), left: new Date(Math.max(...ends)).toISOString(), seconds: Math.min(seconds, 86400) });
    }
  }
  return out.size === 0 ? { kind: "no_data", detail: "the meeting had no participants" } : { kind: "ok", participants: [...out.values()] };
}

/** People API lookup of a Meet user id ("users/123") to an email. Best effort: returns null when Google does not share it. */
export async function lookupEmail(f: Fetch, token: string, user: string): Promise<string | null> {
  const id = /^users\/([0-9A-Za-z_-]{1,64})$/.exec(user)?.[1];
  if (!id) return null;
  const r = await get(f, token, `https://people.googleapis.com/v1/people/${id}?personFields=emailAddresses`);
  if (!r || !r.ok) return null;
  const j = (await r.json().catch(() => null)) as { emailAddresses?: { value?: string; metadata?: { primary?: boolean } }[] } | null;
  const list = j?.emailAddresses ?? [];
  const e = (list.find((x) => x.metadata?.primary) ?? list[0])?.value;
  return typeof e === "string" && /^[^@\s]+@[^@\s]+$/.test(e) ? e.toLowerCase() : null;
}
