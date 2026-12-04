import { requireMe } from "@/lib/auth";
import { supabaseServer } from "@/lib/supabase/server";
import { revalidatePath } from "next/cache";
import Link from "next/link";
import { admin } from "@/lib/supabase/admin";

async function markRead() {
  "use server";
  const me = await requireMe(); const sb = await supabaseServer();
  await sb.from("notifications").update({ read_at: new Date().toISOString() }).eq("user_id", me.id).is("read_at", null);
  revalidatePath("/notifications");
}

async function setWhatsApp(fd: FormData) {
  "use server";
  const me = await requireMe();
  await admin().rpc("rpc_whatsapp_set", { p_user: me.id, p_on: fd.get("on") === "1" });
  revalidatePath("/notifications");
}

export default async function Notifications() {
  const me = await requireMe(); const sb = await supabaseServer();
  const { data } = await sb.from("notifications").select("id, title, body, critical, read_at, created_at").eq("user_id", me.id).order("created_at", { ascending: false }).limit(50);
  const { data: wa } = await admin().rpc("rpc_whatsapp_status", { p_user: me.id });
  const w = (wa ?? {}) as { phone?: string | null; verified?: boolean; opted_in?: boolean };
  return (
    <>
      <div className="card">
        <strong>WhatsApp messages</strong>
        {w.opted_in ? <>
          <p>On for {w.phone}. We send payment receipts and refund updates only, at most 10 a day. Reply STOP to any message to switch off.</p>
          <form action={setWhatsApp}><input type="hidden" name="on" value="0" /><button className="btn ghost">Turn off</button></form></>
        : w.verified ? <>
          <p>Get payment receipts and refund updates on WhatsApp at {w.phone}. Only these, at most 10 a day, never links or codes. Reply STOP any time to switch off. By turning this on you agree to be messaged on this number.</p>
          <form action={setWhatsApp}><input type="hidden" name="on" value="1" /><button className="btn">Turn on WhatsApp</button></form></>
        : <p className="muted">To get WhatsApp messages, first <Link href="/verify-phone">verify your phone number</Link>.</p>}
      </div>
      <div className="row"><h1>Notifications</h1><form action={markRead}><button className="btn ghost">Mark all read</button></form></div>
      {(data ?? []).length === 0 && <p className="card muted">Nothing yet.</p>}
      {(data ?? []).map((n) => <div className="card" key={n.id} style={{ borderLeft: n.read_at ? undefined : "4px solid var(--color-accent)" }}>
        <strong>{n.title}</strong>{n.critical && <span className="badge neutral" style={{ marginLeft: ".5rem" }}>Important</span>}<div>{n.body}</div>
        <div className="muted">{new Date(n.created_at).toLocaleString("en-KE", { timeZone: "Africa/Nairobi" })}</div></div>)}
    </>
  );
}
