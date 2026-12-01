import Link from "next/link";
import { requireMe } from "@/lib/auth";
import { admin } from "@/lib/supabase/admin";

export default async function ChatIndex() {
  const me = await requireMe();
  const { data } = await admin().rpc("rpc_my_chat_classes", { p_actor: me.id });
  const { data: un } = await admin().rpc("rpc_my_dm_unread", { p_actor: me.id });
  const unread = new Map(((un ?? []) as { class_id: string; unread: number }[]).map((u) => [u.class_id, u.unread]));
  const rows = (data ?? []) as { class_id: string; class_name: string; recent: number }[];
  return (
    <>
      <h1>Class chat</h1>
      {rows.length === 0 && <p className="card muted">You are not in any class yet. Chat opens once a teacher approves your request to join.</p>}
      {rows.map((r) => <div className="card row" key={r.class_id}><strong>{r.class_name}</strong><span><span className="muted">{r.recent} in the last 7 days · </span>{(unread.get(r.class_id) ?? 0) > 0 && <span className="badge">{unread.get(r.class_id)} private </span>}<Link className="btn" href={`/chat/${r.class_id}`}>Open</Link></span></div>)}
    </>
  );
}
