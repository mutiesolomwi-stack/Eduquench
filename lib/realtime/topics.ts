/** Private Realtime Broadcast channels. The database policy (private.can_listen) decides who may subscribe. */
export const studentTopic = (userId: string) => `student:${userId}`;
export const sessionTopic = (sessionId: string) => `session:${sessionId}`;

export interface BroadcastMessage { topic: string; event: string; payload: Record<string, unknown> }

/** Body for POST {supabase}/realtime/v1/api/broadcast. Payloads carry only "something changed" hints, never personal data;
 *  clients re-read the real data through normal, row-secured queries. */
export const broadcastBody = (msgs: BroadcastMessage[]) => ({ messages: msgs.map((m) => ({ topic: m.topic, event: m.event, payload: m.payload, private: true })) });

export async function sendBroadcast(
  f: (url: string, init: { method: string; headers: Record<string, string>; body: string }) => Promise<{ ok: boolean; status: number }>,
  supabaseUrl: string, serviceKey: string, msgs: BroadcastMessage[]): Promise<boolean> {
  if (msgs.length === 0) return true;
  try {
    const r = await f(`${supabaseUrl.replace(/\/$/, "")}/realtime/v1/api/broadcast`, { method: "POST",
      headers: { apikey: serviceKey, Authorization: `Bearer ${serviceKey}`, "Content-Type": "application/json" }, body: JSON.stringify(broadcastBody(msgs)) });
    return r.ok;
  } catch { return false; }   // live updates are a speed-up; the polling fallback keeps the screen correct
}
