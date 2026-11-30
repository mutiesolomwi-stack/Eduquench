import { requireMe } from "@/lib/auth";
import { LookupForm } from "./lookup-form";

export default async function Receipt() {
  await requireMe();
  return (
    <>
      <h1>Paid already?</h1>
      <section className="card">
        <p>If M-Pesa took your money but you do not see your class access, paste the confirmation message here. We check it against the payments Safaricom confirmed to us.</p>
        <p className="muted">Pasting a message never gives access by itself, so a copied or edited message cannot be used to get in.</p>
        <LookupForm />
      </section>
    </>
  );
}
