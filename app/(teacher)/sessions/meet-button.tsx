"use client";
import { useState } from "react";

export function MeetButton({ sessionId, hasLink }: { sessionId: string; hasLink: boolean }) {
  const [has, setHas] = useState(hasLink); const [busy, setBusy] = useState(false); const [msg, setMsg] = useState("");
  async function make() {
    setBusy(true); setMsg("");
    const r = await fetch(`/api/sessions/${sessionId}/meet`, { method: "POST" }); const j = await r.json().catch(() => ({}));
    setBusy(false);
    if (r.ok) { setHas(true); setMsg("Meet link created. Students get it only after attendance checks pass."); return; }
    setMsg(j.error === "reconnect" || j.error === "not_connected" ? "Connect your Google account first (button above)." : j.error === "session_over" ? "This session is over." : "Google could not create the link. Try again, or paste a link.");
  }
  return (<div><button className="btn ghost" type="button" onClick={make} disabled={busy}>{busy ? "Creating…" : has ? "Replace Meet link" : "Create Google Meet link"}</button>{" "}<span className="muted">{has ? "Link ready" : "No link yet"}</span>{msg && <p role="status">{msg}</p>}</div>);
}
