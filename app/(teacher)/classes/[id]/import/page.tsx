import { notFound } from "next/navigation";
import Link from "next/link";
import { requireAdminMfa } from "@/lib/auth";
import { supabaseServer } from "@/lib/supabase/server";
import { ImportForm } from "./import-form";

export default async function ImportStudents({ params }: { params: Promise<{ id: string }> }) {
  await requireAdminMfa(); const { id } = await params;
  const { data: cls } = await (await supabaseServer()).from("classes").select("id, name").eq("id", id).maybeSingle();
  if (!cls) notFound();
  return (
    <>
      <p><Link href={`/classes/${id}`}>← {cls.name}</Link></p>
      <h1>Invite students from a file</h1>
      <section className="card">
        <p>Everyone in the file gets the class join link by email, or by SMS if they have no email. They sign up, verify their phone and request to join; you approve each one.</p>
        <ImportForm classId={id} />
      </section>
    </>
  );
}
