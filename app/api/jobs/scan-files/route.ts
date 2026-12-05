import { NextResponse, type NextRequest } from "next/server";
import { admin } from "@/lib/supabase/admin";
import { authorisedJob, denied } from "@/lib/jobs";
import { notifyMany } from "@/lib/notify/send";
import { scanEnabled, scanStep, processScans, type ScanFile } from "@/lib/files/scan";

/** Minute job: scan pending chat files. Files stay closed to everyone until a scan says clean. */
export async function GET(req: NextRequest) {
  if (!authorisedJob(req)) return denied();
  if (!scanEnabled(process.env)) return NextResponse.json({ enabled: false });
  const sb = admin(), key = process.env.VT_API_KEY!;
  const perRun = Math.min(5, Math.max(1, Number(process.env.FILE_SCAN_PER_RUN) || 2));   // the free VirusTotal plan allows 4 requests a minute
  const out = await processScans({
    list: async (n) => ((await sb.rpc("rpc_files_to_scan", { p_limit: n })).data ?? []) as ScanFile[],
    step: (f) => scanStep((u, i) => fetch(u, i as RequestInit), key, { ref: f.scan_ref, name: f.name,
      load: async () => { const { data } = await sb.storage.from("chat-files").download(f.path); return data ? new Uint8Array(await data.arrayBuffer()) : null; } }),
    setRef: async (id, ref) => { await sb.rpc("rpc_file_scan_ref", { p_id: id, p_ref: ref }); },
    report: async (id, verdict, detail) => { await sb.rpc("rpc_file_scan_result", { p_id: id, p_verdict: verdict, p_detail: detail }); },
    onInfected: async (f) => {
      await sb.storage.from("chat-files").remove([f.path]);                      // the bytes are gone; the row stays as the record
      const { data } = await sb.from("class_files").select("org_id, uploader_id").eq("id", f.id).maybeSingle();
      if (data) await notifyMany([data.uploader_id], { org: data.org_id, kind: "file.removed", title: "File removed", body: `"${f.name}" was removed because a virus scan flagged it.`, channels: ["push"], dedupe: () => `virus:${f.id}` });
    },
  }, perRun);
  return NextResponse.json({ enabled: true, ...out });
}
