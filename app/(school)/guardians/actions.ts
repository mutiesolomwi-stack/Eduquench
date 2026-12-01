"use server";
import { redirect } from "next/navigation";
import { requireAdminMfa } from "@/lib/auth";
import { admin } from "@/lib/supabase/admin";
import { newLinkToken, sha256, toBytea } from "@/lib/crypto";

/** Makes a 7-day, single-use link. Shown once on the next page to this admin only; only its hash is stored. */
export async function makeLink(fd: FormData) {
  const me = await requireAdminMfa(); const token = newLinkToken();
  const { error } = await admin().rpc("rpc_create_guardian_invite", { p_actor: me.id, p_student: String(fd.get("student")), p_token_hash: toBytea(sha256(token)) });
  if (error) redirect(`/guardians?error=${error.code === "42501" ? "denied" : error.code === "22023" ? "rule" : "failed"}`);
  redirect(`/guardians?link=${encodeURIComponent(token)}&for=${encodeURIComponent(String(fd.get("student")))}`);
}

export async function removeLink(fd: FormData) {
  const me = await requireAdminMfa();
  const { error } = await admin().rpc("rpc_revoke_guardian", { p_actor: me.id, p_link: String(fd.get("link")) });
  redirect(error ? "/guardians?error=failed" : "/guardians?done=removed");
}
