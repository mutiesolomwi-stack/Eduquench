import "server-only";
import { admin } from "../supabase/admin";
import { need } from "../env";
import { toBytea } from "../crypto";
import { hashOtp, otpMessage, pickOtp } from "./otp";
import { sendSmsNow } from "../sms/server";

export type StartStatus = "sent" | "cooldown" | "limit" | "no_phone" | "already_verified" | "send_failed";

/** Issues a code, stores only its hash, and texts it to the phone on the profile. */
export async function startPhoneVerification(userId: string): Promise<StartStatus> {
  const { code, sendSms } = pickOtp(process.env);
  const { data, error } = await admin().rpc("rpc_start_phone_otp", { p_user: userId, p_code_hash: toBytea(hashOtp(userId, code, need("OTP_PEPPER"))) });
  if (error || !data) return "send_failed";
  const r = data as { status: StartStatus; phone?: string };
  if (r.status !== "sent") return r.status;
  if (!sendSms) return "sent";
  const sent = await sendSmsNow(r.phone!, otpMessage(code));
  return sent.ok ? "sent" : "send_failed";
}

export async function checkPhoneCode(userId: string, code: string): Promise<"ok" | "wrong" | "expired" | "locked" | "none"> {
  const { data, error } = await admin().rpc("rpc_verify_phone_otp", { p_user: userId, p_code_hash: toBytea(hashOtp(userId, code, need("OTP_PEPPER"))) });
  return error ? "none" : (data as "ok" | "wrong" | "expired" | "locked" | "none");
}
