import { notFound } from "next/navigation";
import Link from "next/link";
import { requireAdminMfa } from "@/lib/auth";
import { admin } from "@/lib/supabase/admin";
import { supabaseServer } from "@/lib/supabase/server";
import { issue, revoke } from "./actions";

const ERR: Record<string, string> = { denied: "You cannot issue certificates for this class.", exists: "This student already has a certificate.", eligible: "This student has not reached the required attendance rate.",
  reason: "Give a reason for withdrawing the certificate.", failed: "That did not work. Try again." };
interface Row { student_id: string; student_name: string; attended: number; total: number; pct: number; cert_id: string | null; code: string | null }

export default async function Certificates({ params, searchParams }: { params: Promise<{ id: string }>; searchParams: Promise<{ error?: string; done?: string; min?: string }> }) {
  const me = await requireAdminMfa(); const { id } = await params; const { error, done, min } = await searchParams;
  const { data: cls } = await (await supabaseServer()).from("classes").select("id, name").eq("id", id).maybeSingle();
  if (!cls) notFound();
  const { data } = await admin().rpc("rpc_class_certificates", { p_actor: me.id, p_class: id });
  const rows = (data ?? []) as Row[];
  const need = Math.min(100, Math.max(50, Number(min) || 75));
  return (
    <>
      <p><Link href={`/classes/${id}`}>← {cls.name}</Link></p>
      <h1>Certificates</h1>
      <p className="muted">A certificate can be issued to an approved student whose attendance rate in this class meets the rate below. Anyone can check it with the QR code or the printed code; they see only the name, class, school and date.</p>
      <form method="get" className="row" style={{ justifyContent: "flex-start" }}><label htmlFor="min">Required attendance rate (50 to 100%)</label><input id="min" name="min" type="number" min={50} max={100} defaultValue={need} style={{ width: 90 }} /><button className="btn ghost" type="submit">Apply</button></form>
      {done && <p className="badge ok" role="status">{done === "issued" ? "Certificate issued." : "Certificate withdrawn."}</p>}
      {error && <p className="err card" role="alert">{ERR[error] ?? ERR.failed}</p>}
      {rows.length === 0 && <p className="card muted">No approved students yet.</p>}
      <table><thead><tr><th>Student</th><th>Attended</th><th>Rate</th><th></th></tr></thead><tbody>
        {rows.map((r) => (
          <tr key={r.student_id}><td>{r.student_name}</td><td>{r.attended} of {r.total}</td><td>{r.pct}%</td>
            <td>{r.cert_id ? (<span style={{ display: "flex", gap: ".5rem", flexWrap: "wrap" }}><a className="btn ghost" href={`/api/certificates/${r.cert_id}/pdf`}>PDF</a><span className="muted">Code {r.code}</span>
                <form action={revoke} style={{ display: "flex", gap: ".25rem" }}><input type="hidden" name="class" value={id} /><input type="hidden" name="id" value={r.cert_id} /><input name="reason" placeholder="Reason to withdraw" aria-label={`Reason to withdraw ${r.student_name}'s certificate`} /><button className="btn ghost" type="submit">Withdraw</button></form></span>)
              : r.pct >= need && r.total > 0 ? <form action={issue}><input type="hidden" name="class" value={id} /><input type="hidden" name="student" value={r.student_id} /><input type="hidden" name="min" value={need} /><button className="btn" type="submit">Issue</button></form>
              : <span className="muted">Below {need}%</span>}</td></tr>))}
      </tbody></table>
    </>
  );
}
