import { redirect } from "next/navigation";
import { requireAdminMfa, hasRole } from "@/lib/auth";
import { admin } from "@/lib/supabase/admin";
import { addWord, removeWord } from "./actions";

const ERR: Record<string, string> = { denied: "You cannot change this school's list.", format: "Use letters, numbers and spaces only, 1 to 40 characters.", many: "The list is full (200 words).", failed: "That did not work. Try again." };

export default async function BlockedWords({ searchParams }: { searchParams: Promise<{ org?: string; error?: string }> }) {
  const me = await requireAdminMfa();
  if (!hasRole(me, "school_admin", "system_admin")) redirect("/dashboard");
  const { org, error } = await searchParams; const sb = admin();
  const mine = me.roles.filter((r) => r.role === "school_admin" && r.org_id).map((r) => r.org_id as string);
  const { data: orgs } = hasRole(me, "system_admin") ? await sb.from("organizations").select("id, name").order("name").limit(200) : { data: [] };
  const orgId = org && (mine.includes(org) || hasRole(me, "system_admin")) ? org : mine[0] ?? orgs?.[0]?.id;
  if (!orgId) return <p className="card muted">No school to show.</p>;
  const { data } = await sb.rpc("rpc_blocked_words", { p_actor: me.id, p_org: orgId });
  const words = (data ?? []) as string[];
  return (
    <>
      <h1>Blocked words in chat</h1>
      <p className="muted">A student message that contains one of these words, on its own, is not sent, in class chat and in private messages. Teachers are never blocked. The student is told the message was not sent but not which word. This is a basic safety net: spelling tricks get through, so teachers should still hide messages that cross the line.</p>
      {hasRole(me, "system_admin") && (orgs ?? []).length > 0 && <form method="get" className="row" style={{ justifyContent: "flex-start" }}><select name="org" defaultValue={orgId} aria-label="School">{(orgs ?? []).map((o) => <option key={o.id} value={o.id}>{o.name}</option>)}</select><button className="btn ghost" type="submit">Show</button></form>}
      {error && <p className="err card" role="alert">{ERR[error] ?? ERR.failed}</p>}
      <form action={addWord} className="row" style={{ justifyContent: "flex-start", gap: ".5rem" }}>
        <input type="hidden" name="org" value={orgId} /><input name="word" maxLength={40} required placeholder="Word or short phrase" aria-label="Word or short phrase to block" /><button className="btn" type="submit">Block</button>
      </form>
      {words.length === 0 && <p className="card muted">No words blocked.</p>}
      {words.map((w) => <div className="card row" key={w}><span>{w}</span><form action={removeWord}><input type="hidden" name="org" value={orgId} /><input type="hidden" name="word" value={w} /><button className="btn ghost" type="submit">Remove</button></form></div>)}
    </>
  );
}
