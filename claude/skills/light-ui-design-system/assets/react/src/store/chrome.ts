// src/store/chrome.ts
import { create } from 'zustand';

/** App-chrome state shared between the page's large title and the sticky nav bar (runtime only). */
export interface ChromeState {
  /** Title of the current page's large header, mirrored as a compact nav-bar title once scrolled away. */
  pageTitle: string | null;
  /** True when the large title has scrolled under the nav bar. */
  titleCollapsed: boolean;
  setPageTitle: (title: string | null) => void;
  setTitleCollapsed: (collapsed: boolean) => void;
}

export const useChromeStore = create<ChromeState>()((set) => ({
  pageTitle: null,
  titleCollapsed: false,
  setPageTitle: (pageTitle) => set({ pageTitle }),
  setTitleCollapsed: (titleCollapsed) => set({ titleCollapsed }),
}));
