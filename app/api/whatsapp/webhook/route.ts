import { admin } from "@/lib/supabase/admin";
import { verifyChallenge, verifySignature, parseStops, sendWaText } from "@/lib/whatsapp/cloud";

export const dynamic = "force-dynamic";

// Meta's one-time handshake when the webhook URL is saved.
export function GET(req: Request) {
  const c = verifyChallenge(new URL(req.url).searchParams, process.env.WHATSAPP_VERIFY_TOKEN);
  return c ? new Response(c, { status: 200, headers: { "Content-Type": "text/plain" } }) : new Response("forbidden", { status: 403 });
}

// Incoming messages. Only a signed request is believed; the only thing we act on is a STOP.
export async function POST(req: Request) {
  const raw = await req.text();
  if (!verifySignature(raw, req.headers.get("x-hub-signature-256"), process.env.WHATSAPP_APP_SECRET)) return new Response("bad signature", { status: 401 });
  let body: unknown; try { body = JSON.parse(raw); } catch { return new Response("ok"); }
  for (const digits of parseStops(body)) {
    const { data } = await admin().rpc("rpc_whatsapp_stop", { p_digits: digits });
    if (Number(data) > 0) await sendWaText((u, i) => fetch(u, i), (process.env as never), digits, "You will no longer get Eduquench messages on WhatsApp. You can turn them back on in Notifications.").catch(() => null);
  }
  return new Response("ok");   // always 200 once signed, so Meta does not keep retrying
}
