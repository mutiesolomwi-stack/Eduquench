import { redirect } from "next/navigation";
import { requireMe } from "@/lib/auth";
import { admin } from "@/lib/supabase/admin";
import { currentDeviceHash, deviceState } from "@/lib/device";
import { toBytea } from "@/lib/crypto";

const eat = new Intl.DateTimeFormat("en-KE", { timeZone: "Africa/Nairobi", day: "numeric", month: "short", year: "numeric", hour: "2-digit", minute: "2-digit" });

async function requestThisDevice() { "use server"; const me = await requireMe(); await deviceState(me.id); redirect("/devices"); }
async function withdraw(fd: FormData) {
  "use server"; const me = await requireMe();
  await admin().rpc("rpc_withdraw_device", { p_user: me.id, p_device: String(fd.get("id")) });
  redirect("/devices");
}

export default async function Devices() {
  const me = await requireMe();
  const hash = await currentDeviceHash();
  const { data } = await admin().rpc("rpc_my_devices", { p_user: me.id, p_current: hash ? toBytea(hash) : toBytea(Buffer.alloc(32)) });
  const rows = (data ?? []) as { device_id: string; label: string | null; status: "active" | "pending"; created_at: string; is_current: boolean }[];
  const here = rows.find((r) => r.is_current);
  return (
    <>
      <h1>My devices</h1>
      <p className="muted">For fair attendance, one device is allowed at a time. A new device needs your teacher's approval before it can join lessons.</p>
      {rows.length === 0 && <p className="card muted">No device registered yet. The first device you use for a class is registered automatically.</p>}
      {rows.map((r) => (
        <div className="card row" key={r.device_id}>
          <div><strong>{r.label ?? "Browser"}</strong>{r.is_current && <span className="badge"> This device</span>}
            <div className="muted">{r.status === "active" ? "Allowed to join lessons" : "Waiting for your teacher to approve"} · added {eat.format(new Date(r.created_at))}</div></div>
          {r.status === "pending" && <form action={withdraw}><input type="hidden" name="id" value={r.device_id} /><button className="btn ghost" type="submit">Cancel request</button></form>}
        </div>))}
      {!here && (
        <section className="card">
          <h2>Use this device</h2>
          <p>This browser is not registered. If you use it for a class, your teacher must approve it first. Your current device keeps working until then.</p>
          <form action={requestThisDevice}><button className="btn big" type="submit">Request to use this device</button></form>
        </section>)}
    </>
  );
}
