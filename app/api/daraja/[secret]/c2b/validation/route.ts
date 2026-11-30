import { NextResponse, type NextRequest } from "next/server";
import { admin } from "@/lib/supabase/admin";
import { safeEqual } from "@/lib/crypto";
import { parseC2b, validationResponse } from "@/lib/payments/c2b";

/** Optional Safaricom step (needs enabling on the shortcode): reject payments we could never match, so the customer's money never leaves. */
export async function POST(req: NextRequest, ctx: { params: Promise<{ secret: string }> }) {
  const { secret } = await ctx.params;
  const expected = process.env.DARAJA_CALLBACK_SECRET ?? "";
  if (!expected || !safeEqual(secret, expected)) return new NextResponse(null, { status: 404 });
  const p = parseC2b(await req.json().catch(() => null));
  if (!p) return NextResponse.json(validationResponse("error"));
  const { data, error } = await admin().rpc("rpc_c2b_validate", { p_ref: p.ref, p_amount: p.amount });
  return NextResponse.json(validationResponse(error ? "error" : (data as "ok" | "bad_account" | "bad_amount")));
}
