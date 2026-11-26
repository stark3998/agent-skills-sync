// src/hooks/useMediaQuery.ts
import { useSyncExternalStore } from 'react';

/** Subscribe to a CSS media query (SSR/test-safe: returns false when matchMedia is unavailable). */
export function useMediaQuery(query: string): boolean {
  return useSyncExternalStore(
    (onChange) => {
      if (typeof window.matchMedia !== 'function') return () => undefined;
      const mql = window.matchMedia(query);
      mql.addEventListener('change', onChange);
      return () => mql.removeEventListener('change', onChange);
    },
    () => (typeof window.matchMedia === 'function' ? window.matchMedia(query).matches : false),
    () => false,
  );
}

/** Tailwind `lg` breakpoint (≥1024px): sidebar + two-column layout. */
export function useIsDesktop(): boolean {
  return useMediaQuery('(min-width: 1024px)');
}
