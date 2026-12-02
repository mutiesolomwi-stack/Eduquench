import { NextResponse, type NextRequest } from "next/server";
import { admin } from "@/lib/supabase/admin";
import { safeEqual } from "@/lib/crypto";
import { B2C_ACK, parseB2cTimeout } from "@/lib/payments/b2c";

/** Daraja gave up waiting. The refund is held as "unknown": an admin checks the M-Pesa statement before anything is sent again. */
export async function POST(req: NextRequest, ctx: { params: Promise<{ secret: string }> }) {
  const { secret } = await ctx.params; const expected = process.env.DARAJA_CALLBACK_SECRET ?? "";
  if (!expected || !safeEqual(secret, expected)) return new NextResponse(null, { status: 404 });
  const id = parseB2cTimeout(await req.json().catch(() => null));
  if (id) { const { error } = await admin().rpc("rpc_refund_payout_timeout", { p_conversation: id }); if (error) console.error("b2c timeout failed", id, error.code); }
  return NextResponse.json(B2C_ACK);
}
