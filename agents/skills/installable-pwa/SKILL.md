---
name: installable-pwa
description: Make a React + Vite web app a first-class installable PWA the way RoadTrip Copilot does it - vite-plugin-pwa injectManifest custom service worker, precached shell + SPA fallback, NetworkFirst offline cache for the few critical reads, "Update available - Reload" prompt (never swap assets mid-edit), Web Push with VAPID (iOS 16.4+ installed PWAs), notification click routing, iOS "Add to Home Screen" banner, share_target, shortcuts, maskable icons, safe-area/standalone handling, offline toasts, and a realtime client with polling fallback. USE FOR PWA setup, service worker, offline support, web push notifications, install prompt, manifest/icons, Android users without a native app. DO NOT USE FOR native iOS/Android apps or server push infrastructure alone.
---

# Installable PWA (house pattern)

Android users and desktop get the PWA; iPhone users get it too (and optionally a native SwiftUI app on the same
API). The PWA must feel native: instant shell, works offline for what matters, push alerts, no surprise reloads.

Drop-in files are in [`assets/`](assets) (they rely on the `light-ui-design-system` starter for `api/client.ts`,
`store/toast.ts`, `lib/cn.ts`, `lib/motion.ts`, `components/ui/styles.ts`). Replace `APP_NAME`, `APP_SHORT`,
`APP_DESCRIPTION`.

## Setup

1. `npm i -D vite-plugin-pwa workbox-build workbox-window` and
   `npm i workbox-core workbox-expiration workbox-precaching workbox-routing workbox-strategies`.
2. Copy `assets/vite.config.ts` (VitePWA: `strategies: 'injectManifest'`, `srcDir: 'src'`, `filename: 'sw.ts'`,
   `registerType: 'prompt'`, `injectRegister: false`, `disable: mode === 'test'`, dev proxy for `/api` + `/auth`),
   `assets/pwa.manifest.ts`, `assets/tsconfig.sw.json` (webworker lib for `sw.ts`) and `assets/index.html`
   (`viewport-fit=cover, interactive-widget=resizes-content`, `theme-color #FFFFFF`, `color-scheme light`,
   apple-touch-icon, `apple-mobile-web-app-*` metas).
3. Copy `assets/src/sw.ts`, `src/lib/pwa.ts`, `src/lib/platform.ts`, `src/lib/push.ts`,
   `src/hooks/useNetworkStatus.ts`, `src/store/ui.ts`, `src/components/IosInstallBanner.tsx`.
4. Call `registerServiceWorker()` from `main.tsx` (production only) and `useNetworkStatus()` in a `GlobalEffects`
   component; render `<IosInstallBanner />` under the app header.
5. Icons: `public/icons/icon-192.png`, `icon-512.png`, `icon-maskable-512.png` (safe zone: content inside the
   central 80 %), `apple-touch-icon.png` (180), `favicon.svg`. `assets/scripts/generate-icons.mjs` draws PNGs
   procedurally with zero dependencies - replace its `artwork()` with the new brand and run `npm run gen:icons`.
6. Backend: serve the built SPA from the API container (one image): `/assets` via `StaticFiles` (hashed file
   names), `index.html` via a catch-all `FileResponse` with `Cache-Control: no-cache`, `/manifest.webmanifest`
   with the right MIME type, and keep `/api`, `/auth`, `/docs` out of the SPA fallback (the SW `NavigationRoute`
   denylist mirrors this).

## Service worker rules (`sw.ts`)

- `precacheAndRoute(self.__WB_MANIFEST)` + `cleanupOutdatedCaches()`; SPA `NavigationRoute` -> `/index.html` with a
  denylist for `/api/`, `/auth/`, `/healthz`, `/docs`, `/redoc`, `/openapi.json`.
- **NetworkFirst with `networkTimeoutSeconds: 4`** only for the reads someone needs with no signal (`OFFLINE_READS`,
  e.g. the itinerary/plan) plus `/api/me` and `/api/config` so the shell boots offline. Expiration plugin
  (maxEntries 30, 14 days). Clear these caches on sign-out (privacy).
- Never cache POST/PUT/DELETE, chat streams, tokens, or anything cross-origin.
- Updates: `registerType: 'prompt'` -> `onNeedRefresh` shows a sticky toast "Update available - Reload" that posts
  `SKIP_WAITING`; `clientsClaim()`. Never auto-reload while the user may be editing.
- Push: parse JSON `{title, body, url, tag, severity}`; `critical` -> `requireInteraction`; `tag` + `renotify`
  collapses repeats. `notificationclick` focuses an existing same-origin window and navigates it, else opens one;
  only same-origin URLs.

## Web Push

- Server: VAPID keys in Key Vault/env (`VAPID_PUBLIC_KEY`, `VAPID_PRIVATE_KEY`, `VAPID_SUBJECT`), `pywebpush`;
  `GET /api/config` exposes `vapidPublicKey`; `POST/DELETE /api/me/push-subscriptions`; prune 404/410 endpoints;
  respect per-user quiet hours (critical alerts bypass them); severity drives `requireInteraction`.
- Client (`lib/push.ts`): `pushSupport()` -> `unsupported | ios-needs-install (iOS, not installed) | supported`;
  ask permission only from a user gesture on a settings row, never on load.
- iOS: push works only for **installed** PWAs (iOS 16.4+), hence `IosInstallBanner` (Safari only, not standalone,
  snoozed 14 days when dismissed, slides under the nav bar).

## Native-feel details

- `isStandalone()` / `isIos()` / `isIosSafari()` in `lib/platform.ts` (iPadOS reports a Mac UA - check
  `maxTouchPoints`).
- Safe areas: `pt-safe-top` on the header, `pb-safe-bottom` on the tab bar and sheet footers; `overscroll-y-none`
  on body; `-webkit-tap-highlight-color: transparent`; inputs >= 16 px so iOS doesn't zoom.
- Offline: `useNetworkStatus` mirrors `navigator.onLine` into `ui.liveStatus` with a sticky "You're offline" toast
  and a "Back online" toast; the header live dot reflects it.
- `share_target` (GET `/share-target?title&text&url`) lets people share a link/text from any app into the PWA
  (RoadTrip turns a shared Google Maps link into a previewed itinerary change).
- `shortcuts` for the 2 most common entry points; `display: standalone`, `orientation: portrait`.
- Haptics via `navigator.vibrate` (Android only; no-op on iOS).

## Realtime with graceful fallback (pattern)

Server publishes `{event, data, ts, id}` envelopes to a group per tenant/resource (Azure Web PubSub,
`json.webpubsub.azure.v1`) **and** persists them (24 h TTL) for `GET /api/<scope>/{id}/events?since=<ts>`.
Client (`lib/realtime.ts` in RoadTrip):
1. `GET /api/realtime/negotiate` -> `{url, expiresAt}`; `url === null` (local/memory mode) -> poll.
2. WebSocket with exponential backoff; renegotiate before `expiresAt`, honour `retryAfter`.
3. After (re)connect, and every 20 s while the socket is down, gap-fill from `/events?since=`.
4. De-duplicate by `id@ts`; map each event to TanStack Query invalidations (a pure, unit-tested `eventEffects`)
   plus toasts for warning/critical events; drive the header live dot (`live | polling | connecting | offline`).

## Verification

- `npm run build && npm run preview`, then Chrome DevTools > Application: manifest has no errors, SW activated,
  "Offline" checkbox -> shell + offline reads still render; Lighthouse PWA/installability passes.
- Bump a file, rebuild: the "Update available" toast appears and Reload swaps versions.
- Push: subscribe from settings, send a test push from the API, click it -> app focuses the right URL.
- On an iPhone: Safari shows the install banner; after Add to Home Screen the app opens standalone with correct
  safe areas and can enable notifications.
