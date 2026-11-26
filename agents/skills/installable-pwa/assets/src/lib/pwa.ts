// src/lib/pwa.ts
import { toast } from '../store/toast';

/**
 * Register the service worker (production builds only). When a new version is waiting, show a sticky toast with
 * a Reload action instead of swapping assets under the user mid-edit.
 */
export async function registerServiceWorker(): Promise<void> {
  if (!import.meta.env.PROD || !('serviceWorker' in navigator)) return;
  const { registerSW } = await import('virtual:pwa-register');
  const updateSW = registerSW({
    immediate: true,
    onNeedRefresh() {
      toast.info('Update available', {
        description: 'A new version of APP_NAME is ready.',
        duration: 0,
        action: { label: 'Reload', onClick: () => void updateSW(true) },
      });
    },
    onOfflineReady() {
      toast.success('Ready to work offline');
    },
    onRegisterError(error: unknown) {
      console.warn('Service worker registration failed', error);
    },
  });
}
