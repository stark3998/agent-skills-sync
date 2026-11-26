// src/hooks/useCountdown.ts
import { useEffect, useState } from 'react';

/**
 * Whole seconds left until `until` (epoch ms), re-rendering once a second while it runs; 0 when it is null or past.
 * Used to keep a Retry disabled for a 429's `retryAfter`.
 */
export function useCountdown(until: number | null | undefined): number {
  const [now, setNow] = useState(() => Date.now());
  useEffect(() => {
    setNow(Date.now());
    if (!until || until <= Date.now()) return;
    const tick = window.setInterval(() => setNow(Date.now()), 1000);
    const end = window.setTimeout(
      () => {
        window.clearInterval(tick);
        setNow(Date.now());
      },
      until - Date.now() + 20,
    );
    return () => {
      window.clearInterval(tick);
      window.clearTimeout(end);
    };
  }, [until]);
  return until ? Math.max(0, Math.ceil((until - now) / 1000)) : 0;
}
