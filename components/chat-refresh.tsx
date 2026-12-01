"use client";
import { useRouter } from "next/navigation";
import { useEffect } from "react";
import { useLiveChannel } from "./use-live-channel";
import { studentTopic } from "@/lib/realtime/topics";

/** Chat screen: refreshes when a message nudge arrives for this person, and every 8 seconds while the tab is visible as the fallback. */
export function ChatRefresh({ userId }: { userId: string }) {
  const router = useRouter();
  const on = useLiveChannel(studentTopic(userId), () => router.refresh());
  useEffect(() => { const t = setInterval(() => { if (document.visibilityState === "visible") router.refresh(); }, on ? 60_000 : 8_000); return () => clearInterval(t); }, [on, router]);
  return null;
}
