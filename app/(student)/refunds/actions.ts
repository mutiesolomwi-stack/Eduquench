"use server";
import { redirect } from "next/navigation";
import { requireAdminMfa } from "@/lib/auth";
import { admin } from "@/lib/supabase/admin";
import { tooMany } from "@/lib/access";
import { cleanReceipt, parseKes } from "@/lib/refunds";
import { b2cConfigured, newConversationId } from "@/lib/payments/b2c";
import { sendB2c } from "@/lib/payments/daraja-client";

type Row = { id: string; org_id: string; payment_id: string; receipt: string; amount: number; requested_by: string };
const sb = () => admin();

async function notify(users: (string | null | undefined)[], org: string | null, kind: string, title: string, body: string, dedupe: string) {
  for (const u of [...new Set(users.filter(Boolean) as string[])])
    await sb().rpc("rpc_notify", { p_user: u, p_org: org, p_kind: kind, p_title: title, p_body: body, p_critical: true, p_channels: ["email", "push", "whatsapp"], p_dedupe: `${dedupe}:${u}` });
}
async function sysAdmins(): Promise<string[]> {
  const { data } = await sb().from("memberships").select("user_id").eq("role", "system_admin").eq("status", "active");
  return (data ?? []).map((m) => m.user_id);
}
async function classTeachers(paymentId: string): Promise<string[]> {
  const { data: p } = await sb().from("payments").select("fee_plan_id").eq("id", paymentId).maybeSingle();
  const { data: f } = p?.fee_plan_id ? await sb().from("fee_plans").select("class_id").eq("id", p.fee_plan_id).maybeSingle() : { data: null };
  if (!f) return [];
  const { data } = await sb().from("class_staff").select("user_id").eq("class_id", f.class_id).eq("role", "teacher");
  return (data ?? []).map((s) => s.user_id);
}
async function parties(paymentId: string): Promise<string[]> {
  const { data } = await sb().from("payments").select("payer_id, beneficiary_id").eq("id", paymentId).maybeSingle();
  return data ? [data.payer_id, data.beneficiary_id] : [];
}
async function rowFor(actor: string, id: string): Promise<Row | null> {
  const { data } = await sb().rpc("rpc_refunds_for", { p_actor: actor });
  return ((data ?? []) as Row[]).find((r) => r.id === id) ?? null;
}
const fail = (e: { code?: string } | null) => (e?.code === "42501" ? "denied" : e?.code === "22023" ? "invalid" : e?.code === "23505" ? "open" : "failed");

export async function requestRefund(fd: FormData) {
  const me = await requireAdminMfa();
  const receipt = cleanReceipt(String(fd.get("receipt") ?? "")), amount = parseKes(String(fd.get("amount") ?? "")), reason = String(fd.get("reason") ?? "").trim();
  if (!receipt || !amount || reason.length < 3) redirect("/refunds?error=check");
  if (tooMany(`refund:${me.id}`, 10, 60 * 60_000)) redirect("/refunds?error=slow");
  const { data: pay } = await sb().from("payments").select("id, org_id").eq("mpesa_receipt", receipt).maybeSingle();
  if (!pay) redirect("/refunds?error=denied");                  // same answer as "not yours": receipts cannot be probed
  const { data, error } = await sb().rpc("rpc_request_refund", { p_actor: me.id, p_payment: pay.id, p_amount: amount, p_reason: reason });
  if (error) redirect(`/refunds?error=${fail(error)}`);
  await notify(await classTeachers(pay.id), pay.org_id, "refund.requested", "Refund request waiting", `A refund of KES ${amount} was requested for M-Pesa ${receipt}. Open Refunds to decide.`, `rf-req:${data}`);
  redirect("/refunds?done=requested");
}

export async function teacherDecide(fd: FormData) {
  const me = await requireAdminMfa(); const id = String(fd.get("id")), approve = fd.get("approve") === "1", note = String(fd.get("note") ?? "");
  const { error } = await sb().rpc("rpc_refund_teacher_decide", { p_actor: me.id, p_refund: id, p_approve: approve, p_note: note });
  if (error) redirect(`/refunds?error=${error.message.includes("note") ? "note" : fail(error)}`);
  const r = await rowFor(me.id, id);
  if (r) {
    if (approve) await notify(await sysAdmins(), r.org_id, "refund.final_needed", "Refund waiting for final approval", `M-Pesa ${r.receipt}, KES ${r.amount}. Open Refunds.`, `rf-fin:${id}`);
    else await notify([r.requested_by, ...(await parties(r.payment_id))], r.org_id, "refund.rejected", "Refund request rejected", `Your refund request for M-Pesa ${r.receipt} was not approved. ${note}`, `rf-rej:${id}`);
  }
  redirect("/refunds?done=decided");
}

export async function finalDecide(fd: FormData) {
  const me = await requireAdminMfa(); const id = String(fd.get("id")), approve = fd.get("approve") === "1", note = String(fd.get("note") ?? "");
  const { error } = await sb().rpc("rpc_refund_final_decide", { p_actor: me.id, p_refund: id, p_approve: approve, p_note: note });
  if (error) redirect(`/refunds?error=${error.message.includes("note") ? "note" : fail(error)}`);
  const r = await rowFor(me.id, id);
  if (r) await notify([r.requested_by, ...(await parties(r.payment_id))], r.org_id, approve ? "refund.approved" : "refund.rejected",
    approve ? "Refund approved" : "Refund request rejected", approve ? `Your refund for M-Pesa ${r.receipt} was approved. The money will be sent back soon.` : `Your refund request for M-Pesa ${r.receipt} was not approved. ${note}`, `rf-final:${id}`);
  redirect("/refunds?done=decided");
}

export async function markPaid(fd: FormData) {
  const me = await requireAdminMfa(); const id = String(fd.get("id"));
  const { error } = await sb().rpc("rpc_refund_mark_paid", { p_actor: me.id, p_refund: id, p_reference: String(fd.get("reference") ?? "").trim() });
  if (error) redirect(`/refunds?error=${fail(error)}`);
  const r = await rowFor(me.id, id);
  if (r) await notify([r.requested_by, ...(await parties(r.payment_id))], r.org_id, "refund.paid", "Refund sent", `KES ${r.amount} for M-Pesa ${r.receipt} was sent back to you.`, `rf-paid:${id}`);
  redirect("/refunds?done=paid");
}

/** Sends the refund by M-Pesa (Daraja B2C). The database claims the refund for one attempt first; the outcome is recorded either way.
 *  A clear refusal can be retried. A network or server error is held as "unknown": it is never re-sent without an admin checking the statement. */
export async function payOut(fd: FormData) {
  const me = await requireAdminMfa(); const id = String(fd.get("id"));
  if (!b2cConfigured((process.env as Record<string, string | undefined>))) redirect("/refunds?error=nopayout");
  const conv = newConversationId();
  const { data, error } = await sb().rpc("rpc_refund_payout_begin", { p_actor: me.id, p_refund: id, p_conversation: conv });
  if (error) redirect(`/refunds?error=${error.code === "55000" ? "inflight" : fail(error)}`);
  const job = data as { amount: number; phone: string };
  let out; try { out = await sendB2c({ conversationId: conv, phone: job.phone, amount: job.amount }); } catch { out = { kind: "uncertain" as const, description: "error" }; }
  if (out.kind === "refused") { await sb().rpc("rpc_refund_payout_rejected", { p_actor: me.id, p_refund: id, p_reason: out.description }); redirect("/refunds?error=refused"); }
  if (out.kind === "uncertain") { await sb().rpc("rpc_refund_payout_uncertain", { p_actor: me.id, p_refund: id }); redirect("/refunds?error=uncertain"); }
  redirect("/refunds?done=sending");
}

/** After checking the M-Pesa statement and finding nothing was sent, allow the refund to be sent again. */
export async function resetPayout(fd: FormData) {
  const me = await requireAdminMfa();
  const { error } = await sb().rpc("rpc_refund_payout_reset", { p_actor: me.id, p_refund: String(fd.get("id")), p_reason: String(fd.get("reason") ?? "") });
  redirect(error ? `/refunds?error=${error.code === "22023" ? "invalid" : fail(error)}` : "/refunds?done=reset");
}
