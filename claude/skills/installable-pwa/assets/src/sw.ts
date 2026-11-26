// src/sw.ts
/// <reference lib="webworker" />
/**
 * APP_NAME service worker (vite-plugin-pwa injectManifest).
 * - Precaches the app shell; SPA navigations fall back to index.html offline.
 * - NetworkFirst runtime cache for the few reads the app must show offline (OFFLINE_READS), /api/me and /api/config.
 * - Web push → notification; click → focus an existing window or open the target URL.
 */
import { clientsClaim } from 'workbox-core';
import { ExpirationPlugin } from 'workbox-expiration';
import {
  cleanupOutdatedCaches,
  createHandlerBoundToURL,
  precacheAndRoute,
} from 'workbox-precaching';
import { NavigationRoute, registerRoute } from 'workbox-routing';
import { NetworkFirst } from 'workbox-strategies';

declare const self: ServiceWorkerGlobalScope & {
  __WB_MANIFEST: Array<{ url: string; revision: string | null } | string>;
};

precacheAndRoute(self.__WB_MANIFEST);
cleanupOutdatedCaches();

// SPA navigation fallback (never for API/auth/docs routes served by FastAPI).
registerRoute(
  new NavigationRoute(createHandlerBoundToURL('/index.html'), {
    denylist: [
      /^\/api\//,
      /^\/auth\//,
      /^\/\.auth\//,
      /^\/healthz/,
      /^\/docs/,
      /^\/redoc/,
      /^\/openapi\.json/,
    ],
  }),
);

// Offline-critical reads (the screen people open with no signal): latest server copy, cached copy after 4 s.
// Replace with the app's own; keep the list short - never cache everything.
const OFFLINE_READS: RegExp[] = [/^\/api\/items(\/|$)/];
registerRoute(
  ({ url, request }) =>
    request.method === 'GET' &&
    url.origin === self.location.origin &&
    OFFLINE_READS.some((re) => re.test(url.pathname)),
  new NetworkFirst({
    cacheName: 'api-offline',
    networkTimeoutSeconds: 4,
    plugins: [new ExpirationPlugin({ maxEntries: 30, maxAgeSeconds: 14 * 24 * 60 * 60 })],
  }),
);

// Session + config so the shell can boot offline (cleared on sign-out by the app).
registerRoute(
  ({ url, request }) =>
    request.method === 'GET' && url.origin === self.location.origin && url.pathname === '/api/me',
  new NetworkFirst({ cacheName: 'api-me', networkTimeoutSeconds: 4 }),
);
registerRoute(
  ({ url, request }) =>
    request.method === 'GET' &&
    url.origin === self.location.origin &&
    url.pathname === '/api/config',
  new NetworkFirst({ cacheName: 'api-config', networkTimeoutSeconds: 4 }),
);

// Update flow: the page asks the waiting worker to activate (see src/lib/pwa.ts).
self.addEventListener('message', (event) => {
  const data: unknown = event.data;
  if (
    typeof data === 'object' &&
    data !== null &&
    (data as { type?: unknown }).type === 'SKIP_WAITING'
  ) {
    void self.skipWaiting();
  }
});
clientsClaim();

// ---------------------------------------------------------------------------------------------------------------
// Web push
// ---------------------------------------------------------------------------------------------------------------

interface PushPayload {
  title?: string;
  body?: string;
  url?: string;
  tag?: string;
  /** 'critical' (or critical: true) keeps the notification on screen until acted on. */
  severity?: 'info' | 'warning' | 'critical';
  critical?: boolean;
  icon?: string;
}

function parsePush(event: PushEvent): PushPayload {
  if (!event.data) return {};
  try {
    return event.data.json() as PushPayload;
  } catch {
    return { body: event.data.text() };
  }
}

self.addEventListener('push', (event) => {
  const p = parsePush(event);
  const critical = p.critical === true || p.severity === 'critical';
  const title = p.title || 'APP_NAME';
  const options: NotificationOptions & { renotify?: boolean } = {
    body: p.body ?? '',
    icon: p.icon ?? '/icons/icon-192.png',
    badge: '/icons/icon-192.png',
    data: { url: p.url ?? '/' },
    tag: p.tag,
    renotify: Boolean(p.tag),
    requireInteraction: critical,
  };
  event.waitUntil(self.registration.showNotification(title, options));
});

self.addEventListener('notificationclick', (event) => {
  event.notification.close();
  const raw = (event.notification.data as { url?: string } | null)?.url ?? '/';
  const target = new URL(raw, self.location.origin);
  // Only navigate within our own origin.
  const url = target.origin === self.location.origin ? target.href : self.location.origin + '/';

  event.waitUntil(
    (async () => {
      const windows = await self.clients.matchAll({ type: 'window', includeUncontrolled: true });
      const exact = windows.find((c) => c.url === url);
      if (exact) {
        await exact.focus();
        return;
      }
      const sameOrigin = windows.find((c) => new URL(c.url).origin === self.location.origin);
      if (sameOrigin) {
        const focused = await sameOrigin.focus();
        await focused.navigate(url).catch(() => undefined);
        return;
      }
      await self.clients.openWindow(url);
    })(),
  );
});
