"use server";
import { redirect } from "next/navigation";
import { requireAdminMfa } from "@/lib/auth";
import { admin } from "@/lib/supabase/admin";

const go = (org: string, q: string) => `/blocked-words?org=${encodeURIComponent(org)}${q}`;

export async function addWord(fd: FormData) {
  const me = await requireAdminMfa(); const org = String(fd.get("org"));
  const { error } = await admin().rpc("rpc_blocked_word_add", { p_actor: me.id, p_org: org, p_word: String(fd.get("word") ?? "") });
  redirect(go(org, error ? `&error=${error.code === "42501" ? "denied" : error.code === "22023" ? "format" : error.code === "53400" ? "many" : "failed"}` : ""));
}

export async function removeWord(fd: FormData) {
  const me = await requireAdminMfa(); const org = String(fd.get("org"));
  const { error } = await admin().rpc("rpc_blocked_word_remove", { p_actor: me.id, p_org: org, p_word: String(fd.get("word") ?? "") });
  redirect(go(org, error ? "&error=failed" : ""));
}
