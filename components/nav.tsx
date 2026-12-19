import Link from "next/link";
import { getMe, hasRole } from "@/lib/auth";

export async function Nav() {
  const me = await getMe();
  return (
    <nav className="top" aria-label="Main">
      <div className="wrap">
        <Link href="/">Eduquench</Link>
        <span style={{ display: "flex", gap: "1rem" }}>
          {me && hasRole(me, "student") && <><Link href="/dashboard">My classes</Link><Link href="/access">Access code</Link><Link href="/receipt">Paid already?</Link><Link href="/devices">Devices</Link><Link href="/chat">Chat</Link><Link href="/certificates">Certificates</Link><Link href="/refunds">Refunds</Link></>}
          {me && hasRole(me, "parent") && <Link href="/parent">My children</Link>}
          {me && <Link href="/notifications">Alerts</Link>}
          {me && hasRole(me, "teacher", "assistant") && <><Link href="/sessions">Sessions</Link><Link href="/classes">Classes</Link><Link href="/approvals">Requests</Link><Link href="/chat">Chat</Link><Link href="/reviews">Reviews</Link><Link href="/reports">Reports</Link><Link href="/refunds">Refunds</Link></>}
          {me && hasRole(me, "school_admin") && <><Link href="/overview">School</Link><Link href="/unmatched">Payments to match</Link><Link href="/analytics">Analytics</Link><Link href="/blocked-words">Blocked words</Link><Link href="/guardians">Parents</Link></>}
          {me && hasRole(me, "system_admin") && <Link href="/audit">Audit</Link>}
          {me ? <form action="/api/auth/sign-out" method="post"><button className="btn ghost" style={{ color: "#fff", borderColor: "#fff" }}>Sign out</button></form> : <Link href="/sign-in">Sign in</Link>}
        </span>
      </div>
    </nav>
  );
}
