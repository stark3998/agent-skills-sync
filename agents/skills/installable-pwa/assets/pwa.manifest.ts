// pwa.manifest.ts
import type { ManifestOptions } from 'vite-plugin-pwa';

/** Web app manifest (emitted as /manifest.webmanifest by vite-plugin-pwa). */
export const manifest: Partial<ManifestOptions> = {
  id: '/',
  name: 'APP_NAME',
  short_name: 'APP_SHORT',
  description:
    'APP_DESCRIPTION',
  lang: 'en-US',
  start_url: '/',
  scope: '/',
  display: 'standalone',
  orientation: 'portrait',
  background_color: '#FFFFFF',
  theme_color: '#FFFFFF',
  categories: ['productivity', 'lifestyle'],
  icons: [
    { src: '/icons/icon-192.png', sizes: '192x192', type: 'image/png', purpose: 'any' },
    { src: '/icons/icon-512.png', sizes: '512x512', type: 'image/png', purpose: 'any' },
    {
      src: '/icons/icon-maskable-512.png',
      sizes: '512x512',
      type: 'image/png',
      purpose: 'maskable',
    },
    { src: '/favicon.svg', sizes: 'any', type: 'image/svg+xml', purpose: 'any' },
  ],
  share_target: {
    action: '/share-target',
    method: 'GET',
    params: { title: 'title', text: 'text', url: 'url' },
  },
  shortcuts: [
    { name: 'Home', url: '/', icons: [{ src: '/icons/icon-192.png', sizes: '192x192' }] },
    { name: 'Chat', url: '/chat', icons: [{ src: '/icons/icon-192.png', sizes: '192x192' }] },
  ],
};
