"use server";
import { requireAdminMfa } from "@/lib/auth";
import { admin } from "@/lib/supabase/admin";
import { supabaseServer } from "@/lib/supabase/server";
import { newLinkToken, sha256, toBytea } from "@/lib/crypto";
import { parseStudentCsv, MAX_IMPORT_BYTES, type ImportRow } from "@/lib/import/students-csv";

export interface ImportState {
  step: "form" | "preview" | "done"; csv?: string; rows?: Pick<ImportRow, "line" | "name" | "email" | "phone">[];
  errors?: { line: number; message: string }[]; duplicates?: number; queued?: number; skipped?: number; failed?: number; error?: string;
}

async function canManage(classId: string): Promise<{ id: string; name: string } | null> {
  const { data } = await (await supabaseServer()).from("classes").select("id, name").eq("id", classId).maybeSingle();   // row-level security: only classes this person staffs
  return data ?? null;
}

export async function previewImport(classId: string, _: ImportState, fd: FormData): Promise<ImportState> {
  await requireAdminMfa();
  if (!(await canManage(classId))) return { step: "form", error: "You cannot manage this class." };
  const file = fd.get("file");
  if (!(file instanceof File) || file.size === 0) return { step: "form", error: "Choose a CSV file first." };
  if (file.size > MAX_IMPORT_BYTES) return { step: "form", error: "That file is too large. Use files of up to 500 students." };
  const csv = await file.text();
  const r = parseStudentCsv(csv);
  if (r.rows.length === 0) return { step: "form", errors: r.errors, error: "No valid students found in that file." };
  return { step: "preview", csv, rows: r.rows.map(({ line, name, email, phone }) => ({ line, name, email, phone })), errors: r.errors, duplicates: r.duplicates };
}

/** One shared 14-day join link; each student gets it by email (or SMS if they have no email). Still needs teacher approval and payment. */
export async function sendImport(classId: string, prev: ImportState, fd: FormData): Promise<ImportState> {
  const me = await requireAdminMfa();
  const cls = await canManage(classId);
  if (!cls) return { step: "form", error: "You cannot manage this class." };
  const r = parseStudentCsv(String(fd.get("csv") ?? ""));
  if (r.rows.length === 0) return { step: "form", error: "Nothing to send." };
  const sb = admin(), token = newLinkToken();
  const inv = await sb.rpc("rpc_create_invitation", { p_actor: me.id, p_class: classId, p_token_hash: toBytea(sha256(token)), p_days: 14 });
  if (inv.error) return { step: "form", error: "Could not create the join link." };
  const url = `${process.env.APP_URL}/join/${token}`, day = new Date().toISOString().slice(0, 10);
  let queued = 0, skipped = 0, failed = 0;
  for (let i = 0; i < r.rows.length; i += 20) {
    await Promise.all(r.rows.slice(i, i + 20).map(async (row) => {
      const channel = row.email ? "email" : "sms", to = (row.email ?? row.phone)!;
      const { data, error } = await sb.rpc("rpc_queue_message", {
        p_actor: me.id, p_class: classId, p_channel: channel, p_recipient: to,
        p_title: channel === "email" ? `Join ${cls.name} on Eduquench` : "",
        p_body: channel === "email" ? `Hello ${row.name}, you are invited to join "${cls.name}" on Eduquench. Open this link, create your account and request to join: ${url}`
                                    : `Eduquench: join ${cls.name} - ${url}`,
        p_dedupe: `invite:${classId}:${to}:${day}` });    // the same person is not messaged twice in a day
      if (error) failed++; else if (data) queued++; else skipped++;
    }));
  }
  await sb.rpc("rpc_audit", { p_org: null, p_actor: me.id, p_action: "invitation.bulk_queued", p_entity: "class", p_entity_id: classId, p_old: null,
    p_new: { queued, skipped, failed, rows: r.rows.length }, p_reason: null, p_source: "teacher" });
  return { step: "done", queued, skipped, failed };
}
