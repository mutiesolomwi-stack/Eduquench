import "server-only";
import { sendSmsAt } from "./africastalking";
import type { SendResult } from "../notify/outbox";

export const smsConfigured = () => !!(process.env.AT_USERNAME && process.env.AT_API_KEY);

/** Sends one SMS through Africa's Talking (sandbox when AT_SANDBOX=1). */
export function sendSmsNow(to: string, message: string): Promise<SendResult> {
  if (!smsConfigured()) return Promise.resolve({ ok: false, permanent: false, error: "sms provider not configured" });
  return sendSmsAt({ username: process.env.AT_USERNAME!, apiKey: process.env.AT_API_KEY!, sandbox: process.env.AT_SANDBOX === "1", senderId: process.env.AT_SENDER_ID || undefined },
    to, message.slice(0, 320), (url, init) => fetch(url, init));
}
