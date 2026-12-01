import { redirect } from "next/navigation";
import { requireAdminMfa, hasRole } from "@/lib/auth";
import { admin } from "@/lib/supabase/admin";
import { makeLink, removeLink } from "./actions";

const ERR: Record<string, string> = { denied: "You cannot link parents for this learner.", rule: "Only learners under 18 can be linked, and a learner can have at most four parents or guardians.", failed: "That did not work. Try again." };
interface Row { student_id: string; student_name: string; admission_no: string | null; is_minor: boolean; link_id: string | null; guardian_name: string | null; guardian_phone: string | null }

export default async function Guardians({ searchParams }: { searchParams: Promise<{ error?: string; link?: string; for?: string; done?: string; q?: string }> }) {
  const me = await requireAdminMfa();
  if (!hasRole(me, "school_admin", "system_admin")) redirect("/dashboard");
  const { error, link, for: forId, done, q } = await searchParams;
  const { data } = await admin().rpc("rpc_guardians_for_admin", { p_actor: me.id });
  const needle = (q ?? "").trim().toLowerCase();
  const kids = new Map<string, { row: Row; parents: Row[] }>();
  for (const r of (data ?? []) as Row[]) {
    if (!r.is_minor) continue;
    if (needle && !`${r.student_name} ${r.admission_no ?? ""}`.toLowerCase().includes(needle)) continue;
    const e = kids.get(r.student_id) ?? { row: r, parents: [] }; if (r.link_id) e.parents.push(r); kids.set(r.student_id, e);
  }
  const url = link ? `${process.env.APP_URL}/guardian-join/${link}` : null;
  return (
    <>
      <h1>Parents and guardians</h1>
      <p className="muted">A parent sees a child only after you give them a link. Links work once and expire after 7 days. Learners aged 18 or over are not listed: their records are their own.</p>
      {done && <p className="badge ok" role="status">Parent removed.</p>}
      {error && <p className="err card" role="alert">{ERR[error] ?? ERR.failed}</p>}
      {url && <p className="card" role="status"><strong>Link for {kids.get(forId ?? "")?.row.student_name ?? "the learner"}</strong> (shown once, copy it now):<br /><code style={{ wordBreak: "break-all" }}>{url}</code><br /><span className="muted">Give it to the parent in person or by message. Anyone holding it can claim it, so share it only with the parent.</span></p>}
      <form method="get" className="row" style={{ justifyContent: "flex-start" }}><input name="q" defaultValue={q ?? ""} placeholder="Find a learner" aria-label="Find a learner" /><button className="btn ghost" type="submit">Search</button></form>
      {kids.size === 0 && <p className="card muted">No learners under 18 found.</p>}
      {[...kids.values()].map(({ row, parents }) => (
        <section className="card" key={row.student_id}>
          <div className="row"><div><strong>{row.student_name}</strong>{row.admission_no ? ` · ${row.admission_no}` : ""}</div>
            {parents.length < 4 && <form action={makeLink}><input type="hidden" name="student" value={row.student_id} /><button className="btn" type="submit">New parent link</button></form>}</div>
          {parents.length === 0 ? <p className="muted">No parent linked yet.</p> : parents.map((p) => (
            <form key={p.link_id!} action={removeLink} className="row"><input type="hidden" name="link" value={p.link_id!} /><span>{p.guardian_name} · {p.guardian_phone}</span><button className="btn ghost" type="submit">Remove</button></form>))}
        </section>))}
    </>
  );
}
