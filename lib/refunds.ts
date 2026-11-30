/** Plain-language wording for the refund workflow. Pure, so the screens and tests agree. */
export type RefundStatus = "requested" | "teacher_approved" | "approved" | "rejected" | "paid";

export const REFUND_LABEL: Record<RefundStatus, string> = {
  requested: "Waiting for the teacher", teacher_approved: "Waiting for final approval", approved: "Approved, payout pending", rejected: "Rejected", paid: "Paid back",
};
export const REFUND_HELP: Record<RefundStatus, string> = {
  requested: "A teacher of the class decides first.", teacher_approved: "A system admin gives the final approval.",
  approved: "A system admin sends the money back and records the M-Pesa reference.", rejected: "No money will be returned for this request.", paid: "The money was sent back.",
};
export const isOpen = (s: RefundStatus) => s === "requested" || s === "teacher_approved" || s === "approved";

/** Receipt codes are typed by hand: accept lower case and spaces. */
export const cleanReceipt = (s: string): string | null => { const r = s.replace(/\s/g, "").toUpperCase(); return /^[A-Z0-9]{10}$/.test(r) ? r : null; };
/** Whole or two-decimal shillings only. */
export function parseKes(s: string): number | null {
  const t = s.replace(/[,\s]|KES|Ksh/gi, "");
  if (!/^\d{1,7}(\.\d{1,2})?$/.test(t)) return null;
  const n = Number(t); return n > 0 ? n : null;
}
