// src/hooks/useNetworkStatus.ts
import { useEffect } from 'react';
import { useUiStore } from '../store/ui';
import { toast } from '../store/toast';

/**
 * Mirrors browser connectivity into `ui.liveStatus`. The realtime client refines this to
 * 'connecting' / 'live' based on its socket; going offline always wins.
 */
export function useNetworkStatus(): void {
  const setLiveStatus = useUiStore((s) => s.setLiveStatus);

  useEffect(() => {
    let offlineToast: number | null = null;
    const sync = (): void => {
      if (navigator.onLine) {
        setLiveStatus('live');
        if (offlineToast !== null) {
          toast.dismiss(offlineToast);
          offlineToast = null;
          toast.success('Back online');
        }
      } else {
        setLiveStatus('offline');
        offlineToast ??= toast.warning("You're offline", {
          description: 'Showing what was saved on this device. Changes will need a connection.',
          duration: 0,
        });
      }
    };
    sync();
    window.addEventListener('online', sync);
    window.addEventListener('offline', sync);
    return () => {
      window.removeEventListener('online', sync);
      window.removeEventListener('offline', sync);
      if (offlineToast !== null) toast.dismiss(offlineToast);
    };
  }, [setLiveStatus]);
}
