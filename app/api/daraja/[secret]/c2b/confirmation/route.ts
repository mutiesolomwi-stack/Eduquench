import { NextResponse, type NextRequest } from "next/server";
import { admin } from "@/lib/supabase/admin";
import { safeEqual, newLinkToken, newAccessCode, sha256, toBytea } from "@/lib/crypto";
import { SAFARICOM_IPS } from "@/lib/payments/daraja";
import { CONFIRM_ACK, isTrustedSource, parseC2b } from "@/lib/payments/c2b";
import { nudgeStudents } from "@/lib/realtime/server";

/** Paybill payment made from the M-Pesa menu. The callback is unsigned, so access is granted only when ALL hold: secret URL segment,
 *  listed source address, our own shortcode, known account reference of an approved student, amount equal to an active fee, new receipt.
 *  Anything else is held for an admin: never lost, never silently granted. */
export async function POST(req: NextRequest, ctx: { params: Promise<{ secret: string }> }) {
  const { secret } = await ctx.params;
  const expected = process.env.DARAJA_CALLBACK_SECRET ?? "";
  if (!expected || !safeEqual(secret, expected)) return new NextResponse(null, { status: 404 });
  const p = parseC2b(await req.json().catch(() => null));
  if (!p) return NextResponse.json(CONFIRM_ACK);

  const ip = (req.headers.get("x-forwarded-for") ?? "").split(",")[0]?.trim();
  const trusted = isTrustedSource(SAFARICOM_IPS.includes(ip), p.shortcode, process.env.DARAJA_SHORTCODE ?? "");
  const linkToken = newLinkToken(), code = newAccessCode(), sb = admin();
  const { data, error } = await sb.rpc("rpc_confirm_c2b", { p_receipt: p.receipt, p_amount: p.amount, p_ref: p.ref, p_shortcode: p.shortcode,
    p_trusted: trusted, p_link: toBytea(sha256(linkToken)), p_code: toBytea(sha256(code)) });
  if (error || !data) { console.error("c2b confirmation failed", p.receipt, error?.code); return NextResponse.json(CONFIRM_ACK); }

  const r = data as { status: "confirmed" | "held" | "replay"; org?: string; student?: string };
  if (r.status === "confirmed" && r.student) {
    await sb.rpc("rpc_notify", { p_user: r.student, p_org: r.org, p_kind: "payment.receipt", p_title: "Payment received",
      p_body: `M-Pesa receipt ${p.receipt}, KES ${p.amount}. Access code ${code}. Open ${process.env.APP_URL}/access/${linkToken} to see your QR code.`,
      p_critical: true, p_channels: ["email", "push", "whatsapp"], p_dedupe: `rcpt:${p.receipt}` });
    await nudgeStudents([r.student], "payment");
  } else if (r.status === "held" && r.student) {
    await sb.rpc("rpc_notify", { p_user: r.student, p_org: r.org, p_kind: "payment.held", p_title: "Payment received, waiting for your school",
      p_body: `We received KES ${p.amount} (M-Pesa ${p.receipt}) but could not match it automatically. Your school will check it. Keep the M-Pesa message.`,
      p_critical: true, p_channels: ["push"], p_dedupe: `held:${p.receipt}` });
  }
  return NextResponse.json(CONFIRM_ACK);
}
