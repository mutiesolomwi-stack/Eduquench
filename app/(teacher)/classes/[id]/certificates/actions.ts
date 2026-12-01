"use server";
import { redirect } from "next/navigation";
import { requireAdminMfa } from "@/lib/auth";
import { admin } from "@/lib/supabase/admin";
import { newCertCode } from "@/lib/certificates/code";

export async function issue(fd: FormData) {
  const me = await requireAdminMfa(); const cls = String(fd.get("class")), back = `/classes/${cls}/certificates`;
  const min = Number(fd.get("min"));
  const { error } = await admin().rpc("rpc_issue_certificate", { p_actor: me.id, p_class: cls, p_student: String(fd.get("student")), p_min_pct: Number.isInteger(min) ? min : 0, p_code: newCertCode() });
  const why = !error ? null : error.code === "42501" ? "denied" : error.code === "23505" ? "exists" : error.message.includes("not_eligible") ? "eligible" : "failed";
  redirect(why ? `${back}?error=${why}` : `${back}?done=issued`);
}

export async function revoke(fd: FormData) {
  const me = await requireAdminMfa(); const cls = String(fd.get("class")), back = `/classes/${cls}/certificates`;
  const { error } = await admin().rpc("rpc_revoke_certificate", { p_actor: me.id, p_id: String(fd.get("id")), p_reason: String(fd.get("reason") ?? "") });
  redirect(error ? `${back}?error=${error.code === "22023" ? "reason" : "failed"}` : `${back}?done=revoked`);
}
