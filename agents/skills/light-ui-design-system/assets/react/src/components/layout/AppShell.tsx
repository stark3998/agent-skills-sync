// src/components/layout/AppShell.tsx
import { Suspense, type ReactNode } from 'react';
import { useLocation, useOutlet } from 'react-router-dom';
import { AnimatePresence, motion } from 'motion/react';
import { pageVariants } from '../../lib/motion';
import { Skeleton } from '../ui/Skeleton';
import { AppHeader } from './AppHeader';
import { BottomTabBar } from './BottomTabBar';
import { tabFromPath } from './tabs';

/**
 * Router layout: skip link, translucent nav bar, tab content with a Material "fade through" between tabs,
 * and the bottom tab bar on phones (a desktop sidebar can sit at `lg:pl-64`). The main column is padded for
 * the tab bar + home indicator so the last card is never hidden.
 */
export function AppShell({ title, trailing }: { title: string; trailing?: ReactNode }) {
  const location = useLocation();
  const outlet = useOutlet();
  const tab = tabFromPath(location.pathname);

  return (
    <div className="min-h-dvh bg-canvas">
      <a
        href="#main"
        className="sr-only z-[70] rounded-full bg-brand-600 px-4 py-2 font-semibold text-white focus:not-sr-only focus:fixed focus:left-3 focus:top-3"
      >
        Skip to content
      </a>
      <div className="flex min-h-dvh flex-col">
        <AppHeader title={title} trailing={trailing} />
        <main
          id="main"
          tabIndex={-1}
          className="min-w-0 flex-1 overflow-x-clip pb-[calc(var(--tabbar-h)+1.5rem+env(safe-area-inset-bottom))] focus:outline-none lg:pb-10"
        >
          <AnimatePresence mode="wait" initial={false} onExitComplete={() => window.scrollTo(0, 0)}>
            <motion.div
              key={tab?.id ?? location.pathname}
              variants={pageVariants}
              initial="initial"
              animate="animate"
              exit="exit"
            >
              <Suspense
                fallback={
                  <div className="mx-auto max-w-3xl space-y-4 px-4 pt-6">
                    <Skeleton className="h-10 w-2/3" />
                    <Skeleton className="h-32 w-full rounded-card" />
                    <Skeleton className="h-32 w-full rounded-card" />
                  </div>
                }
              >
                {outlet}
              </Suspense>
            </motion.div>
          </AnimatePresence>
        </main>
      </div>
      <BottomTabBar />
    </div>
  );
}
