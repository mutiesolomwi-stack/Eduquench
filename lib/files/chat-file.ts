import { randomUUID } from "node:crypto";

/** Chat attachments: pictures and PDFs only, 4 MB at most (Vercel Functions cap request and response bodies at 4.5 MB).
 *  The type is decided by the file's first bytes, never by its name or the type the browser claims. SVG and Office files are not allowed. */
export const MAX_BYTES = 4 * 1024 * 1024;
export type ChatMime = "image/png" | "image/jpeg" | "image/webp" | "application/pdf";

export function sniffType(b: Uint8Array): ChatMime | null {
  const at = (i: number, s: number[]) => s.every((v, k) => b[i + k] === v);
  if (b.length >= 8 && at(0, [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])) return "image/png";
  if (b.length >= 3 && at(0, [0xff, 0xd8, 0xff])) return "image/jpeg";
  if (b.length >= 12 && at(0, [0x52, 0x49, 0x46, 0x46]) && at(8, [0x57, 0x45, 0x42, 0x50])) return "image/webp";
  if (b.length >= 5 && at(0, [0x25, 0x50, 0x44, 0x46, 0x2d])) return "application/pdf";
  return null;
}
export const extFor = (m: ChatMime): string => ({ "image/png": "png", "image/jpeg": "jpg", "image/webp": "webp", "application/pdf": "pdf" })[m];
/** What people see and download as: no folders, no control characters, at most 120 characters, never empty. */
export function safeName(n: string): string {
  const base = n.replace(/\\/g, "/").split("/").pop() ?? "";
  const clean = base.replace(/[\u0000-\u001f\u007f"<>:|?*]+/g, " ").replace(/\s+/g, " ").trim().replace(/^\.+/, "");
  return (clean.length > 120 ? clean.slice(0, 120).trim() : clean) || "file";
}
/** org/class/random.ext: the database checks this exact shape. */
export const storagePath = (org: string, cls: string, m: ChatMime): string => `${org}/${cls}/${randomUUID()}.${extFor(m)}`;
export const prettySize = (n: number): string => (n < 1024 * 1024 ? `${Math.max(1, Math.round(n / 1024))} KB` : `${(n / 1024 / 1024).toFixed(1)} MB`);
