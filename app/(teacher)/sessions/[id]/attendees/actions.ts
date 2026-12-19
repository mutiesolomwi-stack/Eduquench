"use server";
import { redirect } from "next/navigation";
import { requireAdminMfa } from "@/lib/auth";
import { admin } from "@/lib/supabase/admin";

export async function matchParticipant(fd: FormData) {
  const me = await requireAdminMfa(); const session = String(fd.get("session"));
  const student = String(fd.get("student") ?? "");
  if (!student) redirect(`/sessions/${session}/attendees?error=pick`);
  const { error } = await admin().rpc("rpc_platform_match", { p_actor: me.id, p_participant: String(fd.get("participant")), p_student: student, p_remember: fd.get("remember") === "1" });
  redirect(`/sessions/${session}/attendees${error ? `?error=${error.code === "42501" ? "denied" : error.code === "22023" ? "rule" : "failed"}` : "?done=1"}`);
}
