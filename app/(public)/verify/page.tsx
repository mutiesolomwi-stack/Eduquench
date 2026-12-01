import { redirect } from "next/navigation";
import { cleanCertCode, isCertCode } from "@/lib/certificates/code";

async function go(fd: FormData) {
  "use server";
  const c = cleanCertCode(String(fd.get("code") ?? ""));
  redirect(isCertCode(c) ? `/verify/${c}` : "/verify?bad=1");
}

export const metadata = { title: "Check a certificate", robots: { index: false } };

export default async function Verify({ searchParams }: { searchParams: Promise<{ bad?: string }> }) {
  const { bad } = await searchParams;
  return (
    <form action={go} className="card" style={{ maxWidth: 520, margin: "2rem auto" }}>
      <h1>Check a certificate</h1>
      <p>Scan the QR code on the certificate, or type the 12-character code printed on it.</p>
      {bad && <p className="err" role="alert">That is not a valid code. It has 12 letters and numbers.</p>}
      <label htmlFor="code">Certificate code</label><input id="code" name="code" autoComplete="off" autoCapitalize="characters" required />
      <p><button className="btn big" type="submit">Check</button></p>
    </form>
  );
}
