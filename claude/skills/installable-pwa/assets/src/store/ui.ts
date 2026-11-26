// src/store/ui.ts
import { create } from 'zustand';
import { createJSONStorage, persist } from 'zustand/middleware';

/** Connection health shown as the header live dot ('polling' = socket down, event-log fallback). */
export type LiveStatus = 'live' | 'polling' | 'connecting' | 'offline';

export interface UiState {
  liveStatus: LiveStatus;
  /** epoch ms when the iOS "Add to Home Screen" banner was dismissed */
  iosBannerDismissedAt: number | null;
  setLiveStatus: (status: LiveStatus) => void;
  dismissIosBanner: () => void;
}

export const UI_STORAGE_KEY = 'app-ui';

export const useUiStore = create<UiState>()(
  persist(
    (set) => ({
      liveStatus: typeof navigator !== 'undefined' && !navigator.onLine ? 'offline' : 'connecting',
      iosBannerDismissedAt: null,
      setLiveStatus: (liveStatus) => set({ liveStatus }),
      dismissIosBanner: () => set({ iosBannerDismissedAt: Date.now() }),
    }),
    {
      name: UI_STORAGE_KEY,
      version: 1,
      storage: createJSONStorage(() => localStorage),
      // liveStatus is runtime-only
      partialize: (s) => ({ iosBannerDismissedAt: s.iosBannerDismissedAt }),
    },
  ),
);
