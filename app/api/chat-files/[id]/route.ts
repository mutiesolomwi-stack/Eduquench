import { NextResponse, type NextRequest } from "next/server";
import { getMe, mfaBlocked } from "@/lib/auth";
import { admin } from "@/lib/supabase/admin";

/** The bytes pass through here instead of a storage link, so the file bucket stays private, no link can leak, and the page CSP stays tight.
 *  The database decides who may open the file; everyone else, and hidden files, get the same 404. */
export async function GET(_req: NextRequest, ctx: { params: Promise<{ id: string }> }) {
  const { id } = await ctx.params; const me = await getMe();
  if (!me) return NextResponse.json({ error: "forbidden" }, { status: 403 });
  if (mfaBlocked(me)) return NextResponse.json({ error: "mfa_required" }, { status: 403 });
  if (!/^[0-9a-f-]{36}$/i.test(id)) return NextResponse.json({ error: "not_found" }, { status: 404 });
  const sb = admin();
  const { data } = await sb.rpc("rpc_file_for_download", { p_actor: me.id, p_file: id });
  const f = data as { path: string; name: string; mime: string } | null;
  if (!f) return NextResponse.json({ error: "not_found" }, { status: 404 });
  const { data: blob, error } = await sb.storage.from("chat-files").download(f.path);
  if (error || !blob) return NextResponse.json({ error: "not_found" }, { status: 404 });
  const ascii = f.name.replace(/[^\x20-\x7e]/g, "_").replace(/["\\]/g, "_");
  return new NextResponse(blob, { headers: {
    "Content-Type": f.mime, "Content-Disposition": `inline; filename="${ascii}"; filename*=UTF-8''${encodeURIComponent(f.name)}`,
    "X-Content-Type-Options": "nosniff", "Content-Security-Policy": "default-src 'none'; img-src 'self' data:; style-src 'unsafe-inline'; sandbox", "Cache-Control": "private, no-store" } });
}
