import { createHmac, randomInt } from "node:crypto";

export const OTP_LENGTH = 6;
/** Six digits from a cryptographic source, leading zeros kept. */
export const newOtp = (): string => String(randomInt(0, 10 ** OTP_LENGTH)).padStart(OTP_LENGTH, "0");

/** What the database stores. Bound to the user so one person's code hash is useless for another. */
export const hashOtp = (userId: string, code: string, pepper: string): Buffer =>
  createHmac("sha256", pepper).update(`${userId}:${code}`).digest();

export const otpMessage = (code: string) => `Eduquench: your verification code is ${code}. It expires in 10 minutes. Do not share it.`;

/** Accepts "123 456", "123-456" and surrounding spaces. Returns null when it cannot be six digits. */
export function cleanOtp(input: string): string | null {
  const d = input.replace(/[\s-]/g, "");
  return new RegExp(`^[0-9]{${OTP_LENGTH}}$`).test(d) ? d : null;
}

export const START_MESSAGES: Record<string, string> = {
  cooldown: "A code was just sent. Wait a minute before asking for another.",
  limit: "Too many codes requested. Try again in an hour.",
  no_phone: "Add your phone number to your profile first.",
  already_verified: "This phone number is already verified.",
};
export const VERIFY_MESSAGES: Record<string, string> = {
  wrong: "That code is not right. Check the message and try again.",
  expired: "That code has expired. Ask for a new one.",
  locked: "Too many wrong tries. Ask for a new code.",
  none: "No active code. Ask for a new one.",
};

/** The code to issue. In local/e2e runs (OTP_TEST_MODE=1) it is fixed and no SMS is sent. Ignored in production, always. */
export function pickOtp(env: Record<string, string | undefined>, gen: () => string = newOtp): { code: string; sendSms: boolean } {
  if (env.OTP_TEST_MODE === "1" && env.NODE_ENV !== "production") return { code: "123456", sendSms: false };
  return { code: gen(), sendSms: true };
}
