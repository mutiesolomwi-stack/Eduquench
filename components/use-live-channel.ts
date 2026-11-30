"use client";
import { useEffect, useRef, useState } from "react";
import type { RealtimeChannel } from "@supabase/supabase-js";
import { supabaseBrowser } from "@/lib/supabase/browser";

/** Subscribes to a private Broadcast channel. Returns true while connected. Callers keep a slow poll as a fallback. */
export function useLiveChannel(topic: string | null, onEvent: (event: string) => void): boolean {
  const [connected, setConnected] = useState(false);
  const handler = useRef(onEvent); handler.current = onEvent;
  useEffect(() => {
    if (!topic) return;
    const sb = supabaseBrowser(); let ch: RealtimeChannel | null = null, off = false;
    (async () => {
      await sb.realtime.setAuth();
      if (off) return;
      ch = sb.channel(topic, { config: { private: true } })
        .on("broadcast", { event: "*" }, (m) => handler.current(String((m as { event?: string }).event ?? "")))
        .subscribe((s) => setConnected(s === "SUBSCRIBED"));
    })().catch(() => setConnected(false));
    return () => { off = true; setConnected(false); if (ch) sb.removeChannel(ch); };
  }, [topic]);
  return connected;
}
