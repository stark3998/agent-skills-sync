// src/lib/errors.ts
/**
 * How the app talks about failures (docs/api-errors.md → "Clients"). `ApiError.detail` is already a safe, user-facing
 * sentence, shown as it is: the server's own detail already says how long to wait. These helpers add the few things
 * that differ by status/code: whether trying again can help (and when, for the Retry countdown), the wait for a 429
 * that came without a sentence of its own, the signed-out case, and a consistent error toast.
 */
import { isAbortError, isApiError } from '../api/client';
import { toast } from '../store/toast';

export const GENERIC_ERROR_MESSAGE = 'Something went wrong. Please try again.';

/** Waits longer than this (daily quotas, budgets until midnight) aren't offered as an in-app retry. */
const MAX_IN_APP_WAIT_S = 15 * 60;

/** Codes where repeating the same request soon won't help (it needs an admin, tomorrow, or different input). */
const TERMINAL_CODES = new Set([
  'ai_auth_failed',
  'ai_budget_exceeded',
  'ai_input_rejected',
  'maps_not_configured',
  'maps_quota_exceeded',
  'not_found',
]);

/** 409/412 codes that mean "changed at the same moment": trying again works. */
const RETRYABLE_CONFLICT_CODES = new Set([
  'concurrent_modification',
  'conflict',
  'precondition_failed',
  'invite_busy',
  'attachment_busy',
]);

/** "37 s", "2 min", "3 h" (rounded up). */
export function formatWait(seconds: number): string {
  const s = Math.max(1, Math.ceil(seconds));
  if (s < 60) return `${s} s`;
  if (s < 3600) return `${Math.ceil(s / 60)} min`;
  return `${Math.ceil(s / 3600)} h`;
}

/**
 * The status-free half of `isRetryable`, for failures reported in-band in a 2xx body (e.g. a failed extraction's
 * `code` / `retryAfter`): trying again can help unless the code needs an admin, tomorrow or different input, or the
 * server asks to wait longer than 15 minutes.
 */
export function isRetryableCode(
  code: string | null | undefined,
  retryAfter?: number | null,
): boolean {
  if (code && TERMINAL_CODES.has(code.toLowerCase())) return false;
  return !(typeof retryAfter === 'number' && retryAfter > MAX_IN_APP_WAIT_S);
}

/** Would sending the same request again (now, or after `retryAfter`) plausibly succeed? */
export function isRetryable(e: unknown): boolean {
  if (isAbortError(e)) return false;
  if (!isApiError(e)) return true; // dropped connections, stream resets: worth another go
  if (!isRetryableCode(e.code, e.retryAfter)) return false;
  if (e.status === 409 || e.status === 412)
    return e.code !== null && RETRYABLE_CONFLICT_CODES.has(e.code);
  return (
    e.status === 0 ||
    e.status === 408 ||
    e.status === 425 ||
    e.status === 429 ||
    (e.status >= 500 && e.status !== 501)
  );
}

/** Epoch ms before which a retry would just be refused again (429 / `retryAfter`); null when it can be now. */
export function retryAtOf(e: unknown): number | null {
  if (!isApiError(e) || !isRetryable(e)) return null;
  return e.retryAt;
}

/** The session expired / the user isn't signed in (the client redirects to sign-in). */
export function isSignedOut(e: unknown): boolean {
  return isApiError(e) && e.status === 401;
}

/** The AI assistant failed: show the server's sentence, never send people to Chat for it. */
export function isAiError(e: unknown): boolean {
  return isApiError(e) && (e.code?.startsWith('ai_') ?? false);
}

/** A rate limit the user can wait out in-app. */
export function isRateLimited(e: unknown): boolean {
  return isApiError(e) && e.status === 429 && isRetryable(e);
}

/**
 * The sentence to show for any error: the server's `detail` as it is (safe and complete: a 429's already says how
 * long to wait, so no wait is ever added to it), a "try again in N s" only for a rate limit that came without a
 * sentence of its own (e.g. a proxy's plain-text 429 with a `Retry-After` header), or `fallback` for non-API errors
 * (browser/library messages are never shown). `retryAfter` otherwise only drives the Retry countdown (`retryAtOf`).
 */
export function errorMessage(e: unknown, fallback = GENERIC_ERROR_MESSAGE): string {
  if (!isApiError(e)) return fallback;
  if (e.genericDetail && e.retryAfter && isRateLimited(e))
    return `You’re going a bit fast. Try again in ${formatWait(e.retryAfter)}.`;
  return e.detail;
}

export interface ErrorToastOptions {
  /** Replaces the computed description. */
  description?: string;
  action?: { label: string; onClick: () => void };
  duration?: number;
}

/**
 * The standard error toast: a context title ("Couldn’t add member") and the friendly reason. Skipped for 401s,
 * which are already on their way to the sign-in page.
 */
export function toastError(title: string, e: unknown, opts: ErrorToastOptions = {}): void {
  if (isSignedOut(e) || isAbortError(e)) return;
  toast.error(title, {
    description: opts.description ?? errorMessage(e),
    action: opts.action,
    ...(opts.duration !== undefined ? { duration: opts.duration } : {}),
  });
}
