// src/lib/haptics.ts
/** Light haptic feedback where supported (Android Chrome); a no-op elsewhere (iOS Safari has no Vibration API). */
const PATTERNS: Record<'light' | 'medium' | 'success' | 'warning', VibratePattern> = {
  light: 8,
  medium: 14,
  success: [10, 40, 14],
  warning: [18, 60, 18],
};

export function haptic(kind: keyof typeof PATTERNS = 'light'): void {
  try {
    if (typeof navigator !== 'undefined' && 'vibrate' in navigator)
      navigator.vibrate(PATTERNS[kind]);
  } catch {
    // Vibration can throw when blocked by the user agent; feedback is best-effort.
  }
}
