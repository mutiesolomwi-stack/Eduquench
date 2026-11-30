import { normalisePhone } from "../payments/daraja.ts";

export const MAX_IMPORT_ROWS = 500;
export const MAX_IMPORT_BYTES = 200_000;

export interface ImportRow { line: number; name: string; email: string | null; phone: string | null }  // phone as +254...
export interface ImportResult { rows: ImportRow[]; errors: { line: number; message: string }[]; duplicates: number }

/** Minimal RFC 4180 reader: quoted fields, doubled quotes, commas or semicolons, CRLF or LF, optional BOM. */
export function parseCsv(text: string): string[][] {
  const t = text.replace(/^﻿/, "");
  const delim = (t.split(/\r?\n/, 1)[0].match(/;/g)?.length ?? 0) > (t.split(/\r?\n/, 1)[0].match(/,/g)?.length ?? 0) ? ";" : ",";
  const out: string[][] = []; let row: string[] = [], f = "", q = false;
  for (let i = 0; i < t.length; i++) {
    const c = t[i];
    if (q) { if (c === '"') { if (t[i + 1] === '"') { f += '"'; i++; } else q = false; } else f += c; continue; }
    if (c === '"') q = true;
    else if (c === delim) { row.push(f); f = ""; }
    else if (c === "\n" || c === "\r") { if (c === "\r" && t[i + 1] === "\n") i++; row.push(f); out.push(row); row = []; f = ""; }
    else f += c;
  }
  if (f !== "" || row.length) { row.push(f); out.push(row); }
  return out.filter((r) => r.some((x) => x.trim() !== ""));
}

const HEADS: Record<string, "name" | "email" | "phone"> = {
  name: "name", fullname: "name", full_name: "name", "full name": "name", student: "name", studentname: "name", "student name": "name",
  email: "email", "e-mail": "email", emailaddress: "email", "email address": "email",
  phone: "phone", mobile: "phone", phonenumber: "phone", "phone number": "phone", telephone: "phone", tel: "phone",
};
const EMAIL = /^[^@\s,;]+@[^@\s,;]+\.[^@\s,;]+$/;

/** Turns an uploaded CSV into valid rows, plus a plain-language error per bad line. Never throws on bad data. */
export function parseStudentCsv(text: string, max = MAX_IMPORT_ROWS): ImportResult {
  const res: ImportResult = { rows: [], errors: [], duplicates: 0 };
  if (text.length > MAX_IMPORT_BYTES) { res.errors.push({ line: 0, message: "File is too large. Split it into files of up to 500 students." }); return res; }
  const table = parseCsv(text);
  if (table.length < 2) { res.errors.push({ line: 0, message: "The file needs a header row and at least one student." }); return res; }
  const idx: Partial<Record<"name" | "email" | "phone", number>> = {};
  table[0].forEach((h, i) => { const k = HEADS[h.trim().toLowerCase()]; if (k && idx[k] === undefined) idx[k] = i; });
  if (idx.name === undefined || (idx.email === undefined && idx.phone === undefined)) {
    res.errors.push({ line: 1, message: "The header row must have a name column and an email or phone column (name, email, phone)." }); return res;
  }
  if (table.length - 1 > max) { res.errors.push({ line: 0, message: `Too many students (${table.length - 1}). The limit is ${max} per file.` }); return res; }
  const seen = new Set<string>();
  for (let r = 1; r < table.length; r++) {
    const line = r + 1, cells = table[r];
    const name = (cells[idx.name] ?? "").trim().replace(/\s+/g, " ");
    const emailRaw = idx.email === undefined ? "" : (cells[idx.email] ?? "").trim();
    const phoneRaw = idx.phone === undefined ? "" : (cells[idx.phone] ?? "").trim();
    if (name.length < 2 || name.length > 200) { res.errors.push({ line, message: "Name is missing or too long." }); continue; }
    if (!emailRaw && !phoneRaw) { res.errors.push({ line, message: `${name}: needs an email or a phone number.` }); continue; }
    const email = emailRaw ? emailRaw.toLowerCase() : null;
    if (email && !EMAIL.test(email)) { res.errors.push({ line, message: `${name}: "${emailRaw}" is not a valid email.` }); continue; }
    let phone: string | null = null;
    if (phoneRaw) {
      const n = normalisePhone(phoneRaw);
      if (!n) { res.errors.push({ line, message: `${name}: "${phoneRaw}" is not a Kenyan mobile number.` }); continue; }
      phone = "+" + n;
    }
    const key = email ?? phone!;
    if (seen.has(key) || (phone && seen.has(phone)) || (email && seen.has(email))) { res.duplicates++; continue; }
    if (email) seen.add(email); if (phone) seen.add(phone);
    res.rows.push({ line, name, email, phone });
  }
  return res;
}
