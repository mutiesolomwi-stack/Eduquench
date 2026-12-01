import Link from "next/link";
import { admin } from "@/lib/supabase/admin";
import { cleanCertCode, isCertCode } from "@/lib/certificates/code";

export const metadata = { title: "Certificate check", robots: { index: false } };
export const dynamic = "force-dynamic";

/** Public. Shows only the name (shortened for under-18s), class, school and date. Revoked certificates say so. */
export default async function VerifyCode({ params }: { params: Promise<{ code: string }> }) {
  const code = cleanCertCode((await params).code);
  const { data } = isCertCode(code) ? await admin().rpc("rpc_verify_certificate", { p_code: code }) : { data: null };
  const c = data as { valid: boolean; name: string; class: string; school: string; issued_on: string; attendance_pct: number } | null;
  return (
    <section className="card" style={{ maxWidth: 520, margin: "2rem auto" }}>
      <h1>Certificate check</h1>
      {!c ? <p className="err" role="alert">No certificate was found for this code. Check the code and try again.</p>
        : c.valid ? (<>
          <p className="badge ok" role="status">Valid certificate</p>
          <p><strong>{c.name}</strong> completed <strong>{c.class}</strong> at {c.school}.</p>
          <p className="muted">Issued {c.issued_on} · attendance {c.attendance_pct}%</p></>)
        : <p className="err" role="alert">This certificate has been withdrawn by the school and is no longer valid.</p>}
      <p><Link href="/verify">Check another</Link></p>
    </section>
  );
}
