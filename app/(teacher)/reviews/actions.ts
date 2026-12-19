"use server";
import { redirect } from "next/navigation";
import { requireAdminMfa } from "@/lib/auth";
import { admin } from "@/lib/supabase/admin";

export async function resolveFlag(fd: FormData) {
  const me = await requireAdminMfa();
  await admin().rpc("rpc_reconciliation_resolve", { p_actor: me.id, p_flag: String(fd.get("flag")), p_note: String(fd.get("note") ?? "") });
  redirect("/reviews");
}
