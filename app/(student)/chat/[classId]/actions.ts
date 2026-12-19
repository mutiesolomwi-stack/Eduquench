"use server";
import { redirect } from "next/navigation";
import { requireMe } from "@/lib/auth";
import { admin } from "@/lib/supabase/admin";
import { nudgeStudents } from "@/lib/realtime/server";
import { scanEnabled } from "@/lib/files/scan";
import { MAX_BYTES, sniffType, safeName, storagePath } from "@/lib/files/chat-file";

const back = (c: string, q = "") => `/chat/${encodeURIComponent(c)}${q}`;

export async function post(fd: FormData) {
  const me = await requireMe(); const cls = String(fd.get("class")), sb = admin();
  const kind = fd.get("kind") === "announcement" ? "announcement" : "discussion";
  const file = fd.get("file");
  let fileId: string | null = null, stored: string | null = null;
  if (file instanceof File && file.size > 0) {
    if (file.size > MAX_BYTES) return redirect(back(cls, "?error=toobig"));
    const bytes = new Uint8Array(await file.arrayBuffer()); const mime = sniffType(bytes);
    if (!mime) return redirect(back(cls, "?error=filetype"));                         // decided by the bytes, not the name or the browser's claim
    const { data: org } = await sb.from("classes").select("org_id").eq("id", cls).maybeSingle();
    if (!org) return redirect(back(cls, "?error=denied"));
    const path = storagePath(org.org_id, cls, mime);
    const { data: reg, error: regErr } = await sb.rpc("rpc_register_file", { p_actor: me.id, p_class: cls, p_name: safeName(file.name), p_mime: mime, p_size: bytes.length, p_path: path, p_scan: scanEnabled(process.env) });
    if (regErr) redirect(back(cls, `?error=${regErr.code === "53400" ? "slow" : regErr.message === "muted" ? "muted" : regErr.code === "42501" ? "denied" : "failed"}`));
    const up = await sb.storage.from("chat-files").upload(path, bytes, { contentType: mime, upsert: false });
    if (up.error) { await sb.rpc("rpc_forget_file", { p_id: reg as string }); redirect(back(cls, "?error=failed")); }
    fileId = reg as string; stored = path;
  }
  const { error } = await sb.rpc("rpc_post_message", { p_actor: me.id, p_class: cls, p_kind: kind, p_body: String(fd.get("body") ?? ""), p_file: fileId });
  if (error) {
    if (stored && fileId) { await sb.storage.from("chat-files").remove([stored]); await sb.rpc("rpc_forget_file", { p_id: fileId }); }
    redirect(back(cls, `?error=${error.code === "EQ001" ? "blocked" : error.code === "53400" ? "slow" : error.message === "muted" ? "muted" : error.code === "42501" ? "denied" : error.code === "22023" ? "length" : "failed"}`));
  }
  const { data } = await sb.rpc("rpc_class_audience", { p_actor: me.id, p_class: cls });
  await nudgeStudents((data ?? []) as string[], "chat");
  redirect(back(cls));
}

export async function hide(fd: FormData) {
  const me = await requireMe(); const cls = String(fd.get("class"));
  const { error } = await admin().rpc("rpc_hide_message", { p_actor: me.id, p_message: String(fd.get("id")), p_reason: String(fd.get("reason") ?? "") });
  redirect(back(cls, error ? `?error=${error.code === "22023" ? "reason" : "failed"}` : ""));
}

export async function mute(fd: FormData) {
  const me = await requireMe(); const cls = String(fd.get("class"));
  const { error } = await admin().rpc("rpc_mute_student", { p_actor: me.id, p_class: cls, p_student: String(fd.get("student")), p_reason: String(fd.get("reason") ?? "") });
  redirect(back(cls, error ? `?error=${error.code === "22023" ? "reason" : "failed"}` : ""));
}

export async function unmute(fd: FormData) {
  const me = await requireMe(); const cls = String(fd.get("class"));
  const { error } = await admin().rpc("rpc_unmute_student", { p_actor: me.id, p_class: cls, p_student: String(fd.get("student")) });
  redirect(back(cls, error ? "?error=failed" : ""));
}

export async function retryScan(fd: FormData) {
  const me = await requireMe(); const cls = String(fd.get("class"));
  const { error } = await admin().rpc("rpc_file_scan_retry", { p_actor: me.id, p_file: String(fd.get("file")) });
  redirect(back(cls, error ? "?error=failed" : ""));
}
