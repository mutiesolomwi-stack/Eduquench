import { createHash } from "node:crypto";

/** Virus scanning through VirusTotal (API v3). Pure step function with an injected fetch, so every branch is testable without the network.
 *  Privacy: a file VirusTotal has never seen is UPLOADED to it, and VirusTotal shares uploads with security vendors. The hash is looked up
 *  first, so well-known files are never uploaded. Schools must accept this before switching scanning on. */

export const VT = "https://www.virustotal.com/api/v3";
export interface ScanEnv {
  [key: string]: string | undefined; FILE_SCAN_ENABLED?: string; VT_API_KEY?: string }
export const scanEnabled = (e: ScanEnv): boolean => e.FILE_SCAN_ENABLED === "1" && !!e.VT_API_KEY;
export const sha256Hex = (b: Uint8Array): string => createHash("sha256").update(b).digest("hex");

export type ScanStep = { kind: "clean" } | { kind: "infected"; detail: string } | { kind: "wait"; ref?: string } | { kind: "retry"; detail: string };
type Res = { ok: boolean; status: number; json: () => Promise<unknown> };
type Fetch = (url: string, init: { method: string; headers: Record<string, string>; body?: unknown }) => Promise<Res>;
interface Stats { malicious?: number; suspicious?: number; undetected?: number; harmless?: number }

/** One or more engines saying malicious, or three or more saying suspicious, blocks the file (fail closed). No engine answered: not a verdict. */
export function verdictFromStats(s: Stats | undefined | null): "clean" | "infected" | "none" {
  if (!s) return "none";
  const mal = Number(s.malicious ?? 0), sus = Number(s.suspicious ?? 0), ok = Number(s.undetected ?? 0) + Number(s.harmless ?? 0);
  if (mal >= 1 || sus >= 3) return "infected";
  return mal + sus + ok > 0 ? "clean" : "none";
}
const describe = (s: Stats) => `${s.malicious ?? 0} engines malicious, ${s.suspicious ?? 0} suspicious`;
const attrs = (j: unknown) => ((j as { data?: { attributes?: Record<string, unknown> } } | null)?.data?.attributes ?? {}) as Record<string, unknown>;

/** One step of a scan. With no `ref` it looks the hash up, and uploads only if VirusTotal does not know the file; with a `ref` it polls that analysis. */
export async function scanStep(f: Fetch, key: string, a: { ref: string | null; name: string; load: () => Promise<Uint8Array | null> }): Promise<ScanStep> {
  const headers = { "x-apikey": key };
  const call = async (url: string, init: { method: string; headers: Record<string, string>; body?: unknown }) => { try { return await f(url, init); } catch { return null; } };
  const bad = (r: Res | null): ScanStep | null => !r ? { kind: "retry", detail: "network error" } : r.status === 429 || r.status >= 500 ? { kind: "retry", detail: `scanner ${r.status}` } : null;

  if (a.ref) {
    const r = await call(`${VT}/analyses/${encodeURIComponent(a.ref)}`, { method: "GET", headers });
    const b = bad(r); if (b) return b;
    if (!r!.ok) return { kind: "retry", detail: `analysis ${r!.status}` };
    const at = attrs(await r!.json().catch(() => null));
    if (at.status !== "completed") return { kind: "wait" };
    const v = verdictFromStats(at.stats as Stats);
    return v === "clean" ? { kind: "clean" } : v === "infected" ? { kind: "infected", detail: describe(at.stats as Stats) } : { kind: "retry", detail: "no engine answered" };
  }

  const bytes = await a.load();
  if (!bytes) return { kind: "retry", detail: "file bytes not found" };
  const known = await call(`${VT}/files/${sha256Hex(bytes)}`, { method: "GET", headers });
  const b1 = bad(known); if (b1) return b1;
  if (known!.ok) {
    const at = attrs(await known!.json().catch(() => null)), v = verdictFromStats(at.last_analysis_stats as Stats);
    if (v === "clean") return { kind: "clean" };
    if (v === "infected") return { kind: "infected", detail: describe(at.last_analysis_stats as Stats) };
  } else if (known!.status !== 404) return { kind: "retry", detail: `lookup ${known!.status}` };

  const form = new FormData(); form.append("file", new Blob([bytes as BlobPart]), a.name.replace(/[^\w.\- ]/g, "_").slice(0, 100) || "file");
  const up = await call(`${VT}/files`, { method: "POST", headers, body: form });
  const b2 = bad(up); if (b2) return b2;
  if (!up!.ok) return { kind: "retry", detail: `upload ${up!.status}` };
  const id = (await up!.json().catch(() => null) as { data?: { id?: unknown } } | null)?.data?.id;
  return typeof id === "string" && id ? { kind: "wait", ref: id } : { kind: "retry", detail: "no analysis id" };
}

export interface ScanFile { id: string; path: string; name: string; scan_ref: string | null; scan_attempts: number }
export interface ScanDeps {
  list: (n: number) => Promise<ScanFile[]>;
  step: (f: ScanFile) => Promise<ScanStep>;
  setRef: (id: string, ref: string) => Promise<void>;
  report: (id: string, verdict: "clean" | "infected" | "wait" | "retry", detail: string | null) => Promise<void>;
  onInfected: (f: ScanFile) => Promise<void>;
}
/** One scan pass. One bad file never stops the others. */
export async function processScans(d: ScanDeps, limit = 2) {
  const out = { checked: 0, clean: 0, infected: 0, waiting: 0, retried: 0 };
  for (const f of await d.list(limit)) {
    let s: ScanStep; try { s = await d.step(f); } catch (e) { s = { kind: "retry", detail: e instanceof Error ? e.message : "scan threw" }; }
    out.checked++;
    if (s.kind === "wait" && s.ref) await d.setRef(f.id, s.ref);
    await d.report(f.id, s.kind, s.kind === "infected" || s.kind === "retry" ? s.detail : null);
    if (s.kind === "clean") out.clean++; else if (s.kind === "wait") out.waiting++; else if (s.kind === "retry") out.retried++;
    else { out.infected++; await d.onInfected(f).catch(() => null); }
  }
  return out;
}
