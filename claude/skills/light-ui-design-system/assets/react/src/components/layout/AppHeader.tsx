// src/components/layout/AppHeader.tsx
import type { ReactNode } from 'react';
import { AnimatePresence, motion } from 'motion/react';
import { useScrolled } from '../../hooks/useScrolled';
import { cn } from '../../lib/cn';
import { ease } from '../../lib/motion';
import { useChromeStore } from '../../store/chrome';

const swap = {
  initial: { opacity: 0, y: 6 },
  animate: { opacity: 1, y: 0, transition: { duration: 0.22, ease: ease.decelerate } },
  exit: { opacity: 0, y: -6, transition: { duration: 0.12, ease: ease.accelerate } },
};

/**
 * Sticky translucent nav bar (iOS material). Shows the app/context title; once the page's large title
 * (`PageHeader`) scrolls under it, it cross-fades to a compact copy of that title. The hairline appears only
 * when content is scrolled underneath. Trailing slot for 1-3 icon buttons (share, inbox, avatar).
 */
export function AppHeader({
  title,
  leading,
  trailing,
  className,
}: {
  title: string;
  /** Logo / back button. */
  leading?: ReactNode;
  trailing?: ReactNode;
  className?: string;
}) {
  const scrolled = useScrolled();
  const pageTitle = useChromeStore((s) => s.pageTitle);
  const collapsed = useChromeStore((s) => s.titleCollapsed);
  const showCompact = Boolean(pageTitle && collapsed);

  return (
    <header
      className={cn(
        'material-bar sticky top-0 z-40 pt-safe-top transition-shadow duration-medium',
        scrolled ? 'shadow-[0_0.5px_0_rgb(0_0_0/0.15)]' : 'shadow-none',
        className,
      )}
    >
      <div className="flex h-14 items-center gap-1 pl-[max(0.75rem,env(safe-area-inset-left))] pr-[max(0.375rem,env(safe-area-inset-right))] lg:px-6">
        {leading}
        <div className="relative min-w-0 flex-1">
          <AnimatePresence mode="popLayout" initial={false}>
            <motion.p
              key={showCompact ? 'compact' : 'app'}
              {...swap}
              aria-hidden={showCompact || undefined}
              className="truncate px-1 text-headline text-label"
            >
              {showCompact ? pageTitle : title}
            </motion.p>
          </AnimatePresence>
        </div>
        {trailing}
      </div>
    </header>
  );
}
