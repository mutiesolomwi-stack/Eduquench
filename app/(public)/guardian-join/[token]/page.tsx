import { redirect } from "next/navigation";
import Link from "next/link";
import { getMe } from "@/lib/auth";
import { admin } from "@/lib/supabase/admin";
import { sha256, toBytea } from "@/lib/crypto";

async function accept(fd: FormData) {
  "use server";
  const me = await getMe(); const token = String(fd.get("token") ?? "");
  const here = `/guardian-join/${encodeURIComponent(token)}`;
  if (!me) redirect(`/sign-in?next=${encodeURIComponent(here)}`);
  const { data, error } = await admin().rpc("rpc_redeem_guardian_invite", { p_user: me.id, p_token_hash: toBytea(sha256(token)) });
  if (error?.message?.includes("profile_required")) redirect(`/guardian-sign-up?next=${encodeURIComponent(here)}`);
  if (error?.message?.includes("phone_unverified")) redirect(`/verify-phone?next=${encodeURIComponent(here)}`);
  if (error) redirect(`${here}?invalid=1`);
  redirect(data ? "/parent?linked=1" : `${here}?invalid=1`);
}

export default async function GuardianJoin({ params, searchParams }: { params: Promise<{ token: string }>; searchParams: Promise<{ invalid?: string }> }) {
  const { token } = await params; const { invalid } = await searchParams;
  const me = await getMe(); const here = `/guardian-join/${token}`;
  const { data } = await admin().rpc("rpc_guardian_invite_info", { p_token_hash: toBytea(sha256(token)) });
  const i = data as { child: string; school: string } | null;
  return (
    <form action={accept} className="card" style={{ maxWidth: 520, margin: "2rem auto" }}>
      <h1>See your child's progress</h1>
      {invalid || !i ? <p className="err" role="alert">This link is not valid or has expired. Ask the school office for a new one.</p>
        : <p>{i.school} invites you to follow <strong>{i.child}</strong>'s attendance, lessons and payments. You will see them but cannot change anything.</p>}
      <input type="hidden" name="token" value={token} />
      {!me ? <p><Link className="btn big" href={`/guardian-sign-up?next=${encodeURIComponent(here)}`}>Create a parent account</Link></p>
        : <p><button className="btn big" type="submit" disabled={!i}>Accept</button></p>}
      {!me && <p className="muted">Already have an account? <Link href={`/sign-in?next=${encodeURIComponent(here)}`}>Sign in</Link></p>}
      <p className="muted">You will be asked to confirm your phone number with a text-message code first.</p>
    </form>
  );
}
