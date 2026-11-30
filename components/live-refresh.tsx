"use client";
import { useRouter } from "next/navigation";
import { useEffect } from "react";
import { useLiveChannel } from "./use-live-channel";
import { studentTopic } from "@/lib/realtime/topics";

/** Re-renders the server page the moment something changes for this student (payment, window opened). Slow poll as fallback. */
export function LiveRefresh({ userId }: { userId: string }) {
  const router = useRouter();
  const on = useLiveChannel(studentTopic(userId), () => router.refresh());
  useEffect(() => { const t = setInterval(() => { if (document.visibilityState === "visible") router.refresh(); }, on ? 120_000 : 30_000); return () => clearInterval(t); }, [on, router]);
  return null;
}
