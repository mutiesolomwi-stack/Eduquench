"use server";
import { redirect } from "next/navigation";
import { requireAdminMfa } from "@/lib/auth";
import { admin } from "@/lib/supabase/admin";
import { newLinkToken, newAccessCode, sha256, toBytea } from "@/lib/crypto";
import { nudgeStudents } from "@/lib/realtime/server";

export async function linkPayment(fd: FormData) {
  const me = await requireAdminMfa(); const sb = admin();
  const id = String(fd.get("id")), plan = String(fd.get("plan")), student = String(fd.get("student"));
  if (!plan || !student) redirect("/unmatched?error=choose");
  const linkToken = newLinkToken(), code = newAccessCode();
  const { error } = await sb.rpc("rpc_link_unmatched", { p_actor: me.id, p_id: id, p_plan: plan, p_student: student, p_link: toBytea(sha256(linkToken)), p_code: toBytea(sha256(code)) });
  if (error) redirect(`/unmatched?error=${error.code === "42501" ? "denied" : error.code === "22023" ? "mismatch" : "failed"}`);
  await sb.rpc("rpc_notify", { p_user: student, p_org: null, p_kind: "payment.receipt", p_title: "Your payment was matched",
    p_body: `Your school matched your M-Pesa payment. Access code ${code}. Open ${process.env.APP_URL}/access/${linkToken} to see your QR code.`,
    p_critical: true, p_channels: ["email", "push"], p_dedupe: `link:${id}` });
  await nudgeStudents([student], "payment");
  redirect("/unmatched?done=linked");
}

export async function markHeldRefunded(fd: FormData) {
  const me = await requireAdminMfa();
  const { error } = await admin().rpc("rpc_unmatched_mark_refunded", { p_actor: me.id, p_id: String(fd.get("id")), p_reference: String(fd.get("reference") ?? "").trim() });
  redirect(error ? "/unmatched?error=failed" : "/unmatched?done=refund");
}

export async function flagRefund(fd: FormData) {
  const me = await requireAdminMfa();
  const { error } = await admin().rpc("rpc_mark_unmatched_refund", { p_actor: me.id, p_id: String(fd.get("id")), p_note: String(fd.get("note") ?? "") });
  redirect(error ? `/unmatched?error=${error.code === "22023" ? "note" : "denied"}` : "/unmatched?done=refund");
}
