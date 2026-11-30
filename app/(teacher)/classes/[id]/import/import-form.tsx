"use client";
import { useActionState } from "react";
import { previewImport, sendImport, type ImportState } from "./actions";

export function ImportForm({ classId }: { classId: string }) {
  const [p, doPreview, previewing] = useActionState<ImportState, FormData>(previewImport.bind(null, classId), { step: "form" });
  const [d, doSend, sending] = useActionState<ImportState, FormData>(sendImport.bind(null, classId), p);
  const s = d.step === "done" || d.error ? d : p;
  if (s.step === "done") return <p className="badge ok" role="status">{s.queued} invitation{s.queued === 1 ? "" : "s"} queued{s.skipped ? `, ${s.skipped} already sent today` : ""}{s.failed ? `, ${s.failed} could not be queued` : ""}. They go out within a minute or two. Students still need your approval and payment.</p>;
  return (
    <div aria-live="polite">
      {s.step === "form" && (
        <form action={doPreview}>
          {s.error && <p className="err" role="alert">{s.error}</p>}
          <label htmlFor="file">CSV file (columns: name, email, phone)</label>
          <input id="file" name="file" type="file" accept=".csv,text/csv" required />
          <p className="muted">Up to 500 students. Each needs an email or a Kenyan mobile number. Save from Excel or Google Sheets as "CSV".</p>
          <button className="btn" type="submit" disabled={previewing}>{previewing ? "Reading…" : "Check the file"}</button>
        </form>)}
      {s.step === "form" && s.errors && s.errors.length > 0 && <ul className="err">{s.errors.map((e) => <li key={e.line}>{e.line ? `Line ${e.line}: ` : ""}{e.message}</li>)}</ul>}
      {s.step === "preview" && (
        <form action={doSend}>
          <input type="hidden" name="csv" value={s.csv} />
          <p><strong>{s.rows!.length}</strong> students ready{s.duplicates ? `, ${s.duplicates} duplicate${s.duplicates === 1 ? "" : "s"} skipped` : ""}{s.errors!.length ? `, ${s.errors!.length} line${s.errors!.length === 1 ? "" : "s"} need fixing` : ""}.</p>
          {s.errors!.length > 0 && <ul className="err">{s.errors!.map((e) => <li key={e.line}>Line {e.line}: {e.message}</li>)}</ul>}
          <table><thead><tr><th>Name</th><th>Sent to</th></tr></thead><tbody>
            {s.rows!.slice(0, 50).map((r) => <tr key={r.line}><td>{r.name}</td><td>{r.email ?? r.phone} <span className="muted">({r.email ? "email" : "SMS"})</span></td></tr>)}</tbody></table>
          {s.rows!.length > 50 && <p className="muted">…and {s.rows!.length - 50} more.</p>}
          <p><button className="btn big" type="submit" disabled={sending}>{sending ? "Queuing…" : `Send ${s.rows!.length} invitation${s.rows!.length === 1 ? "" : "s"}`}</button>{" "}
            <a className="btn ghost" href="">Choose another file</a></p>
        </form>)}
    </div>
  );
}
