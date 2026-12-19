import { notFound } from "next/navigation";
import Link from "next/link";
import { requireMe } from "@/lib/auth";
import { admin } from "@/lib/supabase/admin";
import { ChatRefresh } from "@/components/chat-refresh";
import { sendDm } from "../actions";

const eat = new Intl.DateTimeFormat("en-KE", { timeZone: "Africa/Nairobi", day: "numeric", month: "short", hour: "2-digit", minute: "2-digit" });
const ERR: Record<string, string> = { blocked: "That message was not sent because it contains a word this school does not allow.", slow: "You are sending messages too fast. Wait a minute.", denied: "You cannot write here.", length: "A message must be 1 to 2000 characters.", failed: "That did not work. Try again." };
const UUID = /^[0-9a-f-]{36}$/i;

export default async function Thread({ params, searchParams }: { params: Promise<{ classId: string; studentId: string }>; searchParams: Promise<{ error?: string }> }) {
  const me = await requireMe(); const { classId, studentId } = await params; const { error } = await searchParams;
  if (!UUID.test(classId) || !UUID.test(studentId)) notFound();
  const sb = admin();
  const { data: mine } = await sb.rpc("rpc_my_chat_classes", { p_actor: me.id });
  const cls = ((mine ?? []) as { class_id: string; class_name: string; can_moderate: boolean }[]).find((c) => c.class_id === classId);
  if (!cls || (!cls.can_moderate && studentId !== me.id)) notFound();
  const { data } = await sb.rpc("rpc_dm_thread", { p_actor: me.id, p_class: classId, p_student: studentId });
  const msgs = (data ?? []) as { id: string; author_name: string; from_staff: boolean; body: string; created_at: string; author_id: string }[];
  await sb.rpc("rpc_dm_mark_read", { p_actor: me.id, p_class: classId, p_student: studentId });
  let who = "Your teachers";
  if (cls.can_moderate) { const { data: t } = await sb.rpc("rpc_dm_threads", { p_actor: me.id, p_class: classId }); who = ((t ?? []) as { student_id: string; student_name: string }[]).find((x) => x.student_id === studentId)?.student_name ?? "Student"; }
  return (
    <>
      <ChatRefresh userId={me.id} />
      <p><Link href={cls.can_moderate ? `/chat/${classId}/messages` : `/chat/${classId}`}>← Back</Link></p>
      <h1>{who}</h1>
      <p className="muted">{cls.class_name} · Private. The teachers of this class and the school's administrators can read these messages, and an administrator opening a thread is recorded. Other students cannot.</p>
      {error && <p className="err card" role="alert">{ERR[error] ?? ERR.failed}</p>}
      {msgs.length === 0 && <p className="card muted">No messages yet.</p>}
      {msgs.map((m) => (
        <section className="card" key={m.id} style={m.author_id === me.id ? { marginLeft: "2rem" } : { marginRight: "2rem", borderLeft: "4px solid #0B3D91" }}>
          <div className="row"><strong>{m.author_id === me.id ? "You" : m.author_name}{m.from_staff && m.author_id !== me.id && <span className="badge"> Teacher</span>}</strong><span className="muted">{eat.format(new Date(m.created_at))}</span></div>
          <p style={{ whiteSpace: "pre-wrap", overflowWrap: "anywhere" }}>{m.body}</p>
        </section>))}
      <form action={sendDm} className="card">
        <input type="hidden" name="class" value={classId} /><input type="hidden" name="student" value={studentId} />
        <label htmlFor="body">Message</label><textarea id="body" name="body" rows={3} maxLength={2000} required />
        <p><button className="btn" type="submit">Send</button></p>
      </form>
    </>
  );
}
