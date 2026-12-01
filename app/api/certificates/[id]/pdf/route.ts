import { NextResponse, type NextRequest } from "next/server";
import { getMe, mfaBlocked } from "@/lib/auth";
import { admin } from "@/lib/supabase/admin";
import { certificatePdf, type CertData } from "@/lib/certificates/pdf";

/** The owner, a teacher of the class, the school admin or a system admin. The database decides; anyone else gets 404. */
export async function GET(_req: NextRequest, ctx: { params: Promise<{ id: string }> }) {
  const { id } = await ctx.params; const me = await getMe();
  if (!me) return NextResponse.json({ error: "forbidden" }, { status: 403 });
  if (mfaBlocked(me)) return NextResponse.json({ error: "mfa_required" }, { status: 403 });
  if (!/^[0-9a-f-]{36}$/i.test(id)) return NextResponse.json({ error: "not_found" }, { status: 404 });
  const { data } = await admin().rpc("rpc_certificate_for_pdf", { p_actor: me.id, p_id: id });
  const d = data as CertData | null;
  if (!d) return NextResponse.json({ error: "not_found" }, { status: 404 });
  const pdf = await certificatePdf(d, `${process.env.APP_URL}/verify/${d.code}`);
  return new NextResponse(Buffer.from(pdf), { headers: { "content-type": "application/pdf", "content-disposition": `attachment; filename="certificate-${d.code}.pdf"`, "cache-control": "private, no-store" } });
}
