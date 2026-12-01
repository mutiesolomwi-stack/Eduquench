import QRCode from "qrcode";
import { requireMe } from "@/lib/auth";
import { admin } from "@/lib/supabase/admin";

const day = new Intl.DateTimeFormat("en-KE", { timeZone: "Africa/Nairobi", day: "numeric", month: "long", year: "numeric" });

export default async function MyCertificates() {
  const me = await requireMe();
  const { data } = await admin().rpc("rpc_my_certificates", { p_student: me.id });
  const rows = (data ?? []) as { id: string; code: string; class_name: string; school: string; issued_at: string; attendance_pct: number }[];
  const items = await Promise.all(rows.map(async (r) => ({ r, svg: await QRCode.toString(`${process.env.APP_URL}/verify/${r.code}`, { type: "svg", margin: 1, width: 120, color: { dark: "#0B3D91", light: "#FFFFFF" } }) })));
  return (
    <>
      <h1>My certificates</h1>
      {rows.length === 0 && <p className="card muted">No certificates yet. Your teacher issues one when you finish a class with enough attendance.</p>}
      {items.map(({ r, svg }) => (
        <section className="card row" key={r.id}>
          <div><strong>{r.class_name}</strong><div className="muted">{r.school} · {day.format(new Date(r.issued_at))} · attendance {r.attendance_pct}%</div>
            <p><a className="btn" href={`/api/certificates/${r.id}/pdf`}>Download PDF</a> <a href={`/verify/${r.code}`}>Public check page</a></p><div className="muted">Code {r.code}</div></div>
          <div role="img" aria-label="QR code that opens the public check page" dangerouslySetInnerHTML={{ __html: svg }} />
        </section>))}
    </>
  );
}
