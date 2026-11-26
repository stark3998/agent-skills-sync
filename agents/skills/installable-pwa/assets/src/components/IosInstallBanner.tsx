// src/components/IosInstallBanner.tsx
import { useMemo } from 'react';
import { AnimatePresence, motion } from 'motion/react';
import { PlusSquare, Share, X } from 'lucide-react';
import { cn } from '../lib/cn';
import { ease, spring } from '../lib/motion';
import { isIosSafari, isStandalone } from '../lib/platform';
import { useUiStore } from '../store/ui';
import { focusRing } from './ui/styles';

const SNOOZE_MS = 14 * 24 * 60 * 60 * 1000;

/**
 * iOS Safari only: explains "Share → Add to Home Screen". Web push on iOS (16.4+) only works for installed PWAs,
 * so this is how the group gets road alerts on iPhone. Slides down under the nav bar; dismissal snoozes it for
 * 14 days and collapses it away.
 */
export function IosInstallBanner({ className }: { className?: string }) {
  const dismissedAt = useUiStore((s) => s.iosBannerDismissedAt);
  const dismiss = useUiStore((s) => s.dismissIosBanner);
  const eligible = useMemo(() => isIosSafari() && !isStandalone(), []);
  const show = eligible && !(dismissedAt && Date.now() - dismissedAt < SNOOZE_MS);

  return (
    <AnimatePresence initial={false}>
      {show ? (
        <motion.div
          key="ios-install"
          initial={{ height: 0, opacity: 0 }}
          animate={{
            height: 'auto',
            opacity: 1,
            transition: { duration: 0.3, ease: ease.decelerate },
          }}
          exit={{ height: 0, opacity: 0, transition: { duration: 0.22, ease: ease.accelerate } }}
          className="overflow-hidden"
        >
          <motion.aside
            aria-label="Install APP_NAME on your iPhone"
            initial={{ y: -12 }}
            animate={{ y: 0, transition: spring.smooth }}
            className={cn(
              'mx-3 mb-1 mt-3 flex items-start gap-3 rounded-card bg-white p-3.5 shadow-card',
              className,
            )}
          >
            <img src="/icons/icon-192.png" alt="" className="h-10 w-10 shrink-0 rounded-[0.625rem]" />
            <div className="min-w-0 flex-1">
              <p className="text-subhead font-semibold text-label">
                Get road alerts on your iPhone
              </p>
              <p className="mt-0.5 text-footnote text-slate-600">
                Tap{' '}
                <Share
                  className="inline h-4 w-4 align-text-bottom text-brand-600"
                  aria-label="Share"
                />{' '}
                then{' '}
                <span className="whitespace-nowrap font-semibold text-label">
                  <PlusSquare
                    className="inline h-4 w-4 align-text-bottom text-brand-600"
                    aria-hidden
                  />{' '}
                  Add to Home Screen
                </span>
                , then open APP_NAME from your Home Screen.
              </p>
            </div>
            <button
              type="button"
              onClick={dismiss}
              aria-label="Dismiss install tip"
              className={cn(
                'pressable -m-2 flex h-11 w-11 shrink-0 items-center justify-center rounded-full text-slate-500 hover:bg-fill',
                focusRing,
              )}
            >
              <X className="h-4 w-4" aria-hidden strokeWidth={2.5} />
            </button>
          </motion.aside>
        </motion.div>
      ) : null}
    </AnimatePresence>
  );
}
