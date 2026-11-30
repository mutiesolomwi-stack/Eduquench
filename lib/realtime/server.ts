import "server-only";
import { sendBroadcast, studentTopic, sessionTopic, type BroadcastMessage } from "./topics";

/** Best-effort live nudges. A failure never breaks the request: screens still refresh by polling. */
async function send(msgs: BroadcastMessage[]): Promise<void> {
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL, key = process.env.SUPABASE_SERVICE_ROLE_KEY;
  if (!url || !key) return;
  for (let i = 0; i < msgs.length; i += 100) await sendBroadcast((u, init) => fetch(u, init), url, key, msgs.slice(i, i + 100));
}
export const nudgeStudents = (userIds: string[], event: string) => send(userIds.map((u) => ({ topic: studentTopic(u), event, payload: {} })));
export const nudgeSession = (sessionId: string, event = "roster") => send([{ topic: sessionTopic(sessionId), event, payload: {} }]);
