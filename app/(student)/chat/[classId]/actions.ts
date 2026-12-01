"use server";
import { redirect } from "next/navigation";
import { requireMe } from "@/lib/auth";
import { admin } from "@/lib/supabase/admin";
import { nudgeStudents } from "@/lib/realtime/server";

const back = (c: string, q = "") => `/chat/${encodeURIComponent(c)}${q}`;

export async function post(fd: FormData) {
  const me = await requireMe(); const cls = String(fd.get("class")), sb = admin();
  const kind = fd.get("kind") === "announcement" ? "announcement" : "discussion";
  const { error } = await sb.rpc("rpc_post_message", { p_actor: me.id, p_class: cls, p_kind: kind, p_body: String(fd.get("body") ?? "") });
  if (error) redirect(back(cls, `?error=${error.code === "53400" ? "slow" : error.message === "muted" ? "muted" : error.code === "42501" ? "denied" : error.code === "22023" ? "length" : "failed"}`));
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
