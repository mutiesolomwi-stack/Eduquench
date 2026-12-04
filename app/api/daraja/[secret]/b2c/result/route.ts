import { NextResponse, type NextRequest } from "next/server";
import { admin } from "@/lib/supabase/admin";
import { safeEqual } from "@/lib/crypto";
import { SAFARICOM_IPS } from "@/lib/payments/daraja";
import { B2C_ACK, parseB2cResult } from "@/lib/payments/b2c";

/** Daraja's answer to an automatic refund payout. Secret URL segment first; then the database decides: a refund is marked paid only when the
 *  call came from a listed Safaricom address, the conversation is ours and the amount matches. Anything else holds the refund for an admin. */
export async function POST(req: NextRequest, ctx: { params: Promise<{ secret: string }> }) {
  const { secret } = await ctx.params; const expected = process.env.DARAJA_CALLBACK_SECRET ?? "";
  if (!expected || !safeEqual(secret, expected)) return new NextResponse(null, { status: 404 });
  const p = parseB2cResult(await req.json().catch(() => null));
  if (!p) return NextResponse.json(B2C_ACK);
  const ip = (req.headers.get("x-forwarded-for") ?? "").split(",")[0]?.trim(), sb = admin();
  const { data, error } = await sb.rpc("rpc_refund_payout_result", { p_conversation: p.conversationId, p_ok: p.ok, p_receipt: p.receipt, p_amount: p.amount, p_code: p.code, p_desc: p.desc, p_trusted: SAFARICOM_IPS.includes(ip) });
  if (error) console.error("b2c result failed", p.conversationId, error.code);
  if (data === "paid") {
    const { data: parties } = await sb.rpc("rpc_refund_parties", { p_conversation: p.conversationId });
    for (const x of (parties ?? []) as { org_id: string; user_id: string; receipt: string; amount: number }[])
      await sb.rpc("rpc_notify", { p_user: x.user_id, p_org: x.org_id, p_kind: "refund.paid", p_title: "Refund sent", p_body: `KES ${x.amount} for M-Pesa ${x.receipt} was sent back by M-Pesa.`,
        p_critical: true, p_channels: ["email", "push", "whatsapp"], p_dedupe: `rf-paid:${p.conversationId}:${x.user_id}` });
  }
  return NextResponse.json(B2C_ACK);
}
