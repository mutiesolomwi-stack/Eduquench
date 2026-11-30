"use client";
import { useCallback, useEffect, useState } from "react";
import { useLiveChannel } from "@/components/use-live-channel";
import { sessionTopic } from "@/lib/realtime/topics";

export interface Row { enrollment_id: string; full_name: string; status: string; joined: boolean; last_seen_at: string | null; checks_sent: number; checks_passed: number; pending_claim: boolean }
const eat = new Intl.DateTimeFormat("en-KE", { timeZone: "Africa/Nairobi", hour: "2-digit", minute: "2-digit", second: "2-digit" });

export function Roster({ sessionId, initial }: { sessionId: string; initial: Row[] }) {
  const [rows, setRows] = useState(initial); const [stale, setStale] = useState(false);
  const load = useCallback(async () => {
    const r = await fetch(`/api/sessions/${sessionId}/roster`, { cache: "no-store" }).catch(() => null);
    if (r?.ok) { setRows((await r.json()).rows); setStale(false); } else setStale(true);
  }, [sessionId]);
  const on = useLiveChannel(sessionTopic(sessionId), () => { void load(); });
  useEffect(() => { const t = setInterval(load, on ? 60_000 : 10_000); return () => clearInterval(t); }, [on, load]);
  const here = rows.filter((r) => r.joined).length;
  return (
    <section className="card" aria-live="polite">
      <div className="row"><strong>{here} of {rows.length} have joined</strong><span className={on ? "badge ok" : "badge"}>{on ? "Live" : "Updating every 10 s"}</span></div>
      {stale && <p className="err" role="alert">Could not refresh. Showing the last list.</p>}
      <table><thead><tr><th>Student</th><th>Joined</th><th>Checks</th><th>Last seen</th><th>Status</th></tr></thead>
        <tbody>{rows.map((r) => (
          <tr key={r.enrollment_id}><td>{r.full_name}</td><td>{r.joined ? "Yes" : "No"}</td><td>{r.checks_passed}/{r.checks_sent}</td>
            <td>{r.last_seen_at ? eat.format(new Date(r.last_seen_at)) : "-"}</td><td>{r.pending_claim ? "Connection problem: review" : r.status.replace("_", " ")}</td></tr>))}</tbody></table>
    </section>
  );
}
