import { notFound } from "next/navigation";
import Link from "next/link";
import { requireMe } from "@/lib/auth";
import { admin } from "@/lib/supabase/admin";
import { ChatRefresh } from "@/components/chat-refresh";
import { post, hide, mute, unmute, retryScan } from "./actions";
import { prettySize } from "@/lib/files/chat-file";

const eat = new Intl.DateTimeFormat("en-KE", { timeZone: "Africa/Nairobi", day: "numeric", month: "short", hour: "2-digit", minute: "2-digit" });
const ERR: Record<string, string> = { blocked: "That message was not sent because it contains a word this school does not allow.", slow: "You are sending messages too fast. Wait a minute.", muted: "You cannot post in this class right now. Ask your teacher.", denied: "You cannot post here.",
  length: "A message must be 1 to 2000 characters.", toobig: "That file is too big. The limit is 4 MB.", filetype: "Only pictures (PNG, JPEG, WebP) and PDF files can be attached.", reason: "Give a reason.", failed: "That did not work. Try again." };
interface Msg { id: string; author_id: string; author_name: string; author_is_staff: boolean; kind: string; body: string | null; created_at: string; hidden: boolean; hidden_reason: string | null; can_hide: boolean }

export default async function Chat({ params, searchParams }: { params: Promise<{ classId: string }>; searchParams: Promise<{ error?: string }> }) {
  const me = await requireMe(); const { classId } = await params; const { error } = await searchParams;
  if (!/^[0-9a-f-]{36}$/i.test(classId)) notFound();
  const sb = admin();
  const { data } = await sb.rpc("rpc_class_messages", { p_actor: me.id, p_class: classId, p_before: null, p_limit: 60 });
  const { data: mine } = await sb.rpc("rpc_my_chat_classes", { p_actor: me.id });
  const cls = ((mine ?? []) as { class_id: string; class_name: string; can_moderate: boolean }[]).find((c) => c.class_id === classId);
  if (!cls) notFound();
  const msgs = (data ?? []) as Msg[];
  const { data: fl } = msgs.length ? await sb.rpc("rpc_class_message_files", { p_actor: me.id, p_class: classId, p_ids: msgs.map((m) => m.id) }) : { data: [] };
  const files = new Map(((fl ?? []) as { message_id: string; file_id: string; name: string; mime: string; size_bytes: number; scan_state: string }[]).map((f) => [f.message_id, f]));
  const mod = cls.can_moderate;
  const { data: mutesData } = mod ? await sb.rpc("rpc_class_mutes", { p_actor: me.id, p_class: classId }) : { data: [] };
  const mutes = (mutesData ?? []) as { student_id: string; student_name: string; reason: string }[];
  return (
    <>
      <ChatRefresh userId={me.id} />
      <p><Link href="/chat">← All chats</Link></p>
      <h1>{cls.class_name}</h1>
      <p><Link href={`/chat/${classId}/messages`}>{mod ? "Private messages from students" : "Message your teachers privately"}</Link></p>
      {error && <p className="err card" role="alert">{ERR[error] ?? ERR.failed}</p>}
      <form action={post} className="card">
        <input type="hidden" name="class" value={classId} />
        <label htmlFor="body">Message</label><textarea id="body" name="body" rows={3} maxLength={2000} />
        <label htmlFor="file">Attach a picture or PDF (up to 4 MB)</label><input id="file" name="file" type="file" accept="image/png,image/jpeg,image/webp,application/pdf" />
        <div className="row" style={{ justifyContent: "flex-start" }}>
          {mod && <label style={{ fontWeight: 400 }}><select name="kind" defaultValue="discussion" aria-label="Kind of message"><option value="discussion">Discussion</option><option value="announcement">Announcement to the class</option></select></label>}
          <button className="btn" type="submit">Send</button></div>
      </form>
      {msgs.length === 0 && <p className="card muted">No messages yet.</p>}
      {msgs.map((m) => (
        <section className="card" key={m.id} style={m.kind === "announcement" ? { borderLeft: "4px solid #0B3D91" } : undefined}>
          <div className="row"><span><strong>{m.author_name}</strong>{m.author_is_staff && <span className="badge"> Teacher</span>}{m.kind === "announcement" && <span className="badge"> Announcement</span>}</span><span className="muted">{eat.format(new Date(m.created_at))}</span></div>
          {m.hidden && m.body === null ? <p className="muted">This message was removed by a teacher.</p> : <p style={{ whiteSpace: "pre-wrap", overflowWrap: "anywhere" }}>{m.body}{m.hidden && <em className="muted"> (hidden from students: {m.hidden_reason})</em>}</p>}
          {files.get(m.id) && (() => { const f = files.get(m.id)!; if (f.scan_state === "pending") return <p className="muted">Checking “{f.name}” for viruses. It will open when the check is done.</p>; if (f.scan_state === "infected") return <p className="muted">A file was removed because a virus scan flagged it.</p>; if (f.scan_state === "error") return <p className="muted">“{f.name}” could not be checked, so it is not available.{mod && <form action={retryScan} style={{ display: "inline", marginLeft: ".5rem" }}><input type="hidden" name="class" value={classId} /><input type="hidden" name="file" value={f.file_id} /><button className="btn ghost" type="submit">Check again</button></form>}</p>; return (<p>{f.mime.startsWith("image/") && <a href={`/api/chat-files/${f.file_id}`}><img src={`/api/chat-files/${f.file_id}`} alt={f.name} loading="lazy" style={{ maxWidth: "100%", maxHeight: 240, display: "block" }} /></a>}<a href={`/api/chat-files/${f.file_id}`}>{f.name}</a> <span className="muted">({prettySize(f.size_bytes)})</span></p>); })()}
          {m.can_hide && !m.hidden && (
            <div className="row" style={{ justifyContent: "flex-start", gap: ".5rem" }}>
              <form action={hide} style={{ display: "flex", gap: ".25rem" }}><input type="hidden" name="class" value={classId} /><input type="hidden" name="id" value={m.id} /><input name="reason" placeholder="Reason to hide" aria-label="Reason to hide this message" required /><button className="btn ghost" type="submit">Hide</button></form>
              {!m.author_is_staff && <form action={mute} style={{ display: "flex", gap: ".25rem" }}><input type="hidden" name="class" value={classId} /><input type="hidden" name="student" value={m.author_id} /><input name="reason" placeholder="Reason to mute" aria-label="Reason to mute this student" required /><button className="btn ghost" type="submit">Mute student</button></form>}
            </div>)}
        </section>))}
      {mod && mutes.length > 0 && <section className="card"><h2>Muted students</h2>{mutes.map((x) => (
        <form key={x.student_id} action={unmute} className="row"><input type="hidden" name="class" value={classId} /><input type="hidden" name="student" value={x.student_id} /><span>{x.student_name} <span className="muted">· {x.reason}</span></span><button className="btn ghost" type="submit">Unmute</button></form>))}</section>}
    </>
  );
}
