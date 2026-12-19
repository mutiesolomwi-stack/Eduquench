"use server";
import { redirect } from "next/navigation";
import { requireMe } from "@/lib/auth";
import { admin } from "@/lib/supabase/admin";
import { nudgeStudents } from "@/lib/realtime/server";

export async function sendDm(fd: FormData) {
  const me = await requireMe(); const cls = String(fd.get("class")), student = String(fd.get("student")), sb = admin();
  const back = `/chat/${encodeURIComponent(cls)}/messages/${encodeURIComponent(student)}`;
  const { error } = await sb.rpc("rpc_dm_send", { p_actor: me.id, p_class: cls, p_student: student, p_body: String(fd.get("body") ?? "") });
  if (error) redirect(`${back}?error=${error.code === "EQ001" ? "blocked" : error.code === "53400" ? "slow" : error.code === "42501" ? "denied" : error.code === "22023" ? "length" : "failed"}`);
  const { data } = await sb.rpc("rpc_dm_audience", { p_actor: me.id, p_class: cls, p_student: student });
  await nudgeStudents((data ?? []) as string[], "dm");
  redirect(back);
}
