import { redirect } from "next/navigation";
import { requireMe } from "@/lib/auth";
import { admin } from "@/lib/supabase/admin";
import { safeNext } from "@/lib/terms";
import { cleanOtp, START_MESSAGES, VERIFY_MESSAGES } from "@/lib/phone/otp";
import { checkPhoneCode, startPhoneVerification } from "@/lib/phone/server";

const back = (next: string, q: string) => `/verify-phone?${q}&next=${encodeURIComponent(next)}`;

async function send(fd: FormData) {
  "use server";
  const me = await requireMe(); const next = safeNext(fd.get("next"));
  const r = await startPhoneVerification(me.id);
  if (r === "already_verified") redirect(next);
  redirect(back(next, r === "sent" ? "sent=1" : `problem=${r}`));
}
async function verify(fd: FormData) {
  "use server";
  const me = await requireMe(); const next = safeNext(fd.get("next"));
  const code = cleanOtp(String(fd.get("code") ?? ""));
  if (!code) redirect(back(next, "wrong=wrong"));
  const r = await checkPhoneCode(me.id, code);
  redirect(r === "ok" ? next : back(next, `wrong=${r}`));
}

export default async function VerifyPhone({ searchParams }: { searchParams: Promise<{ next?: string; sent?: string; problem?: string; wrong?: string }> }) {
  const me = await requireMe(); const q = await searchParams; const next = safeNext(q.next);
  const { data: p } = await admin().from("profiles").select("phone, phone_verified_at").eq("id", me.id).maybeSingle();
  if (!p) redirect(`/sign-up?next=${encodeURIComponent(next)}`);
  if (p.phone_verified_at) redirect(next);
  const tail = p.phone ? `+254 ••• ••• ${p.phone.slice(-3)}` : "";
  const msg = q.problem ? (q.problem === "send_failed" ? "We could not send the message just now. Try again in a minute." : START_MESSAGES[q.problem]) : q.wrong ? VERIFY_MESSAGES[q.wrong] : null;
  return (
    <div className="card" style={{ maxWidth: 520, margin: "2rem auto" }}>
      <h1>Verify your phone</h1>
      <p>We send a 6-digit code to <strong>{tail}</strong>. This lets your school and parents reach the right number.</p>
      {msg && <p className="err" role="alert">{msg}</p>}
      {q.sent && <p className="badge ok" role="status">Code sent. It expires in 10 minutes.</p>}
      <form action={send}><input type="hidden" name="next" value={next} /><button className="btn" type="submit">{q.sent ? "Send a new code" : "Send me a code"}</button></form>
      <form action={verify}>
        <input type="hidden" name="next" value={next} />
        <label htmlFor="code">Code from the message</label>
        <input id="code" name="code" inputMode="numeric" autoComplete="one-time-code" pattern="[0-9 \-]{6,8}" maxLength={8} required />
        <p><button className="btn big" type="submit">Verify</button></p>
      </form>
      <p className="muted">Wrong number? <a href={`/sign-up?next=${encodeURIComponent(next)}`}>Change it</a>. A changed number needs a new code.</p>
    </div>
  );
}
