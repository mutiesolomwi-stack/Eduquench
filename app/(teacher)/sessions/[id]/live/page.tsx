import { notFound, redirect } from "next/navigation";
import Link from "next/link";
import { requireAdminMfa } from "@/lib/auth";
import { admin } from "@/lib/supabase/admin";
import { supabaseServer } from "@/lib/supabase/server";
import { Roster, type Row } from "./roster";

export default async function LiveMonitor({ params }: { params: Promise<{ id: string }> }) {
  const me = await requireAdminMfa(); const { id } = await params;
  const { data: s } = await (await supabaseServer()).from("sessions").select("id, title, status").eq("id", id).maybeSingle();
  if (!s) notFound();
  const { data, error } = await admin().rpc("rpc_live_roster", { p_actor: me.id, p_session: id });
  if (error) redirect("/sessions");
  return (<><p><Link href="/sessions">← Sessions</Link></p><h1>{s.title}</h1><Roster sessionId={id} initial={(data ?? []) as Row[]} /></>);
}
