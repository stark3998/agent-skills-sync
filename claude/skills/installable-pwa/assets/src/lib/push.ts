// src/lib/push.ts
/**
 * Web Push subscription flow:
 *   VAPID public key (GET /api/config → `vapidPublicKey`, else GET /api/config/push) →
 *   Notification permission → `PushManager.subscribe({userVisibleOnly, applicationServerKey})` →
 *   POST /api/me/push-subscriptions (PushSubscription.toJSON()).
 * Unsubscribe: DELETE /api/me/push-subscriptions {endpoint} then `PushSubscription.unsubscribe()`.
 *
 * iOS/iPadOS only deliver web push to Home Screen apps (16.4+), so in a Safari tab we report `ios-needs-install`.
 */
import { api, http, isApiError } from '../api/client';
import { isIos, isStandalone } from './platform';

export type PushSupport = 'supported' | 'unsupported' | 'ios-needs-install';

/** A push setup problem whose message is written for people (safe to show as is). */
export class PushSetupError extends Error {
  constructor(message: string) {
    super(message);
    this.name = 'PushSetupError';
  }
}

export class PushPermissionError extends Error {
  constructor(readonly permission: NotificationPermission) {
    super(
      permission === 'denied'
        ? 'Notifications are blocked for this site. Enable them in your browser or system settings.'
        : 'Notification permission was not granted.',
    );
    this.name = 'PushPermissionError';
  }
}

/** Decode a URL-safe base64 VAPID key into the bytes PushManager expects. */
export function urlBase64ToUint8Array(base64: string): Uint8Array<ArrayBuffer> {
  const padding = '='.repeat((4 - (base64.length % 4)) % 4);
  const b64 = (base64 + padding).replace(/-/g, '+').replace(/_/g, '/');
  const raw = atob(b64);
  const out = new Uint8Array(new ArrayBuffer(raw.length));
  for (let i = 0; i < raw.length; i++) out[i] = raw.charCodeAt(i);
  return out;
}

function sameKey(a: ArrayBuffer | null | undefined, b: Uint8Array): boolean {
  if (!a) return false;
  const x = new Uint8Array(a);
  if (x.length !== b.length) return false;
  return x.every((v, i) => v === b[i]);
}

/** Can this browser receive web push right now? */
export function pushSupport(): PushSupport {
  const hasApis =
    typeof window !== 'undefined' &&
    'serviceWorker' in navigator &&
    'PushManager' in window &&
    typeof Notification !== 'undefined';
  if (isIos() && !isStandalone()) return 'ios-needs-install';
  return hasApis ? 'supported' : 'unsupported';
}

/** VAPID public key from /api/config (preferred) or /api/config/push; null when push isn't configured. */
export async function fetchVapidPublicKey(): Promise<string | null> {
  try {
    const cfg = await http.get<{ vapidPublicKey?: string | null }>('/api/config', {
      redirectOn401: false,
    });
    if (cfg.vapidPublicKey) return cfg.vapidPublicKey;
  } catch {
    /* fall through */
  }
  try {
    const push = await http.get<{ vapidPublicKey?: string | null; enabled?: boolean }>(
      '/api/config/push',
      { redirectOn401: false },
    );
    return push.vapidPublicKey ?? null;
  } catch (e) {
    if (isApiError(e) && e.status === 404) return null;
    throw e;
  }
}

/** The active service worker registration (waits up to `timeoutMs` for it to become ready). */
export async function getRegistration(timeoutMs = 10_000): Promise<ServiceWorkerRegistration> {
  if (!('serviceWorker' in navigator))
    throw new PushSetupError('This browser can’t receive notifications from this app.');
  let timer: ReturnType<typeof setTimeout> | undefined;
  const timeout = new Promise<never>((_, reject) => {
    timer = setTimeout(
      () =>
        reject(
          new PushSetupError('The app isn’t fully installed yet — reload the page and try again.'),
        ),
      timeoutMs,
    );
  });
  try {
    return await Promise.race([navigator.serviceWorker.ready, timeout]);
  } finally {
    clearTimeout(timer);
  }
}

/** This browser's current push subscription, if any. */
export async function getPushSubscription(
  registration?: ServiceWorkerRegistration,
): Promise<PushSubscription | null> {
  const reg = registration ?? (await getRegistration());
  return reg.pushManager.getSubscription();
}

export interface SubscribeOptions {
  vapidPublicKey?: string | null;
  registration?: ServiceWorkerRegistration;
  /** Injected for tests; defaults to `Notification.requestPermission`. */
  requestPermission?: () => Promise<NotificationPermission>;
}

/**
 * Ask for permission, subscribe with the server's VAPID key and register the subscription with the API.
 * Re-uses an existing subscription made with the same key; replaces one made with a different key.
 */
export async function subscribeToPush(opts: SubscribeOptions = {}): Promise<PushSubscription> {
  const key = opts.vapidPublicKey ?? (await fetchVapidPublicKey());
  if (!key) throw new PushSetupError('Push notifications are not configured on the server.');
  const ask = opts.requestPermission ?? (() => Notification.requestPermission());
  const permission = await ask();
  if (permission !== 'granted') throw new PushPermissionError(permission);

  const reg = opts.registration ?? (await getRegistration());
  const appKey = urlBase64ToUint8Array(key);
  let sub = await reg.pushManager.getSubscription();
  if (sub && !sameKey(sub.options?.applicationServerKey, appKey)) {
    await sub.unsubscribe().catch(() => false);
    sub = null;
  }
  sub ??= await reg.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: appKey });
  await http.post<{ id: string }>('/api/me/push-subscriptions', sub.toJSON());
  return sub;
}

/** Remove the subscription server-side (idempotent) and in the browser. Returns false when none existed. */
export async function unsubscribeFromPush(
  registration?: ServiceWorkerRegistration,
): Promise<boolean> {
  const sub = await getPushSubscription(registration);
  if (!sub) return false;
  await api<null>('/api/me/push-subscriptions', {
    method: 'DELETE',
    body: { endpoint: sub.endpoint },
  });
  await sub.unsubscribe();
  return true;
}
