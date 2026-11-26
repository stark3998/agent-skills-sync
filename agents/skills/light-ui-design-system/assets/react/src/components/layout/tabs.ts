// src/components/layout/tabs.ts
// App sections. Phones show at most 5 tabs in the bottom bar (4 + "More"); the rest live in More and the desktop
// sidebar. Replace the entries with the app's own sections.
import { CircleEllipsis, Home, MessageCircle, Search, Settings, type LucideIcon } from 'lucide-react';

export interface AppTab {
  id: string;
  path: string;
  label: string;
  icon: LucideIcon;
  /** Shown in the phone tab bar; otherwise reachable from More and the desktop sidebar. */
  mobile: boolean;
}

export const TABS: readonly AppTab[] = [
  { id: 'home', path: '/', label: 'Home', icon: Home, mobile: true },
  { id: 'explore', path: '/explore', label: 'Explore', icon: Search, mobile: true },
  { id: 'chat', path: '/chat', label: 'Chat', icon: MessageCircle, mobile: true },
  { id: 'settings', path: '/settings', label: 'Settings', icon: Settings, mobile: false },
  { id: 'more', path: '/more', label: 'More', icon: CircleEllipsis, mobile: true },
];

export const MOBILE_TABS: readonly AppTab[] = TABS.filter((t) => t.mobile);

export function tabFromPath(pathname: string): AppTab | undefined {
  return [...TABS].sort((a, b) => b.path.length - a.path.length).find((t) =>
    t.path === '/' ? pathname === '/' : pathname.startsWith(t.path),
  );
}
