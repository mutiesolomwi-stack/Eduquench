import { notFound, redirect } from "next/navigation";
import Link from "next/link";
import { requireMe } from "@/lib/auth";
import { admin } from "@/lib/supabase/admin";
import { ChatRefresh } from "@/components/chat-refresh";

const eat = new Intl.DateTimeFormat("en-KE", { timeZone: "Africa/Nairobi", day: "numeric", month: "short", hour: "2-digit", minute: "2-digit" });

/** Students go straight to their own thread. Staff get the list of students with unread counts. */
export default async function Messages({ params }: { params: Promise<{ classId: string }> }) {
  const me = await requireMe(); const { classId } = await params;
  if (!/^[0-9a-f-]{36}$/i.test(classId)) notFound();
  const sb = admin();
  const { data: mine } = await sb.rpc("rpc_my_chat_classes", { p_actor: me.id });
  const cls = ((mine ?? []) as { class_id: string; class_name: string; can_moderate: boolean }[]).find((c) => c.class_id === classId);
  if (!cls) notFound();
  if (!cls.can_moderate) redirect(`/chat/${classId}/messages/${me.id}`);
  const { data } = await sb.rpc("rpc_dm_threads", { p_actor: me.id, p_class: classId });
  const rows = (data ?? []) as { student_id: string; student_name: string; last_at: string | null; last_body: string | null; unread: number }[];
  return (
    <>
      <ChatRefresh userId={me.id} />
      <p><Link href={`/chat/${classId}`}>← {cls.class_name}</Link></p>
      <h1>Private messages</h1>
      <p className="muted">One thread per student. Any teacher of the class can reply, and the school admin can read them (each time is recorded).</p>
      {rows.length === 0 && <p className="card muted">No approved students yet.</p>}
      {rows.map((r) => (
        <div className="card row" key={r.student_id}>
          <div><strong>{r.student_name}</strong>{r.unread > 0 && <span className="badge"> {r.unread} new</span>}
            <div className="muted">{r.last_body ? `${eat.format(new Date(r.last_at!))} · ${r.last_body}` : "No messages yet"}</div></div>
          <Link className="btn" href={`/chat/${classId}/messages/${r.student_id}`}>Open</Link>
        </div>))}
    </>
  );
}
