import Link from "next/link";
import { redirect } from "next/navigation";
import { z } from "zod";
import { getMe } from "@/lib/auth";
import { admin } from "@/lib/supabase/admin";
import { supabaseServer } from "@/lib/supabase/server";
import { normalisePhone } from "@/lib/payments/daraja";
import { safeNext } from "@/lib/terms";

const plus = (p: string) => { const n = normalisePhone(p); return n ? "+" + n : null; };
const Schema = z.object({ fullName: z.string().trim().min(2).max(120), email: z.string().trim().email(), password: z.string().min(10).max(72).optional(), phone: z.string().transform(plus) });

/** Parent account: name, email, phone. No admission number and no age questions: a parent is an adult. */
async function signUp(fd: FormData) {
  "use server";
  const next = safeNext(fd.get("next")), q = `next=${encodeURIComponent(next)}`;
  const f = Schema.safeParse(Object.fromEntries(fd));
  if (!f.success || !f.data.phone) redirect(`/guardian-sign-up?error=check&${q}`);
  const d = f.data; const me = await getMe();
  let userId = me?.id, hasSession = !!me;
  if (!me) {
    if (!d.password) redirect(`/guardian-sign-up?error=check&${q}`);
    const { data, error } = await (await supabaseServer()).auth.signUp({ email: d.email, password: d.password, options: { emailRedirectTo: `${process.env.APP_URL}/sign-in` } });
    if (error || !data.user) redirect(`/guardian-sign-up?error=account&${q}`);
    userId = data.user.id; hasSession = !!data.session;
  }
  const { error } = await admin().rpc("rpc_complete_profile", { p_user: userId, p_full_name: d.fullName, p_phone: d.phone, p_email: d.email,
    p_admission: null, p_upi: null, p_is_minor: false, p_guardian_name: null, p_guardian_phone: null });
  if (error) redirect(`/guardian-sign-up?error=profile&${q}`);
  redirect(hasSession ? `/verify-phone?${q}` : `/sign-in?check_email=1&${q}`);
}

const MSG: Record<string, string> = { check: "Check your details: the phone must be a Kenyan mobile number and the password at least 10 characters.",
  account: "We could not create that account. The email may already be registered: try signing in.", profile: "We could not save your details. Try again." };

export default async function GuardianSignUp({ searchParams }: { searchParams: Promise<{ error?: string; next?: string }> }) {
  const { error, next } = await searchParams; const me = await getMe();
  return (
    <form action={signUp} className="card" style={{ maxWidth: 520, margin: "2rem auto" }}>
      <h1>{me ? "Complete your details" : "Create a parent account"}</h1>
      {error && <p className="err" role="alert">{MSG[error] ?? MSG.profile}</p>}
      <input type="hidden" name="next" value={safeNext(next)} />
      <label htmlFor="fullName">Your full name</label><input id="fullName" name="fullName" autoComplete="name" required />
      <label htmlFor="email">Email</label><input id="email" name="email" type="email" autoComplete="email" defaultValue={me?.email} required />
      {!me && (<><label htmlFor="password">Password (10 or more characters)</label><input id="password" name="password" type="password" minLength={10} autoComplete="new-password" required /></>)}
      <label htmlFor="phone">Your mobile number</label><input id="phone" name="phone" inputMode="tel" autoComplete="tel" placeholder="07XX XXX XXX" required />
      <p className="muted">We will text you a code to confirm this number.</p>
      <p><button className="btn big" type="submit">{me ? "Save" : "Create account"}</button></p>
      {!me && <p className="muted">Already registered? <Link href={`/sign-in?next=${encodeURIComponent(safeNext(next))}`}>Sign in</Link></p>}
    </form>
  );
}
