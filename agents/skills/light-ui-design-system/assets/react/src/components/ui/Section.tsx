// src/components/ui/Section.tsx
import { useId, useState, type ReactNode } from 'react';
import { AnimatePresence, motion } from 'motion/react';
import { ChevronDown } from 'lucide-react';
import { cn } from '../../lib/cn';
import { ease } from '../../lib/motion';
import { focusRing } from './styles';

/**
 * Unboxed page section (Wanderlog-style): a bold title row with an optional collapse chevron and trailing
 * actions, then content on the page itself. Use instead of wrapping whole sections in cards; only individual
 * objects inside (an order, a task, a booking) get a Card.
 */
export function CollapsibleSection({
  title,
  subtitle,
  action,
  defaultOpen = true,
  collapsible = true,
  children,
  className,
}: {
  title: ReactNode;
  subtitle?: ReactNode;
  /** Trailing control(s) - e.g. a KebabMenu or a `text` button. */
  action?: ReactNode;
  defaultOpen?: boolean;
  collapsible?: boolean;
  children: ReactNode;
  className?: string;
}) {
  const [open, setOpen] = useState(defaultOpen);
  const contentId = useId();
  const heading = (
    <span className="min-w-0">
      <span className="block truncate text-title3 text-label">{title}</span>
      {subtitle ? (
        <span className="block truncate text-footnote text-slate-500">{subtitle}</span>
      ) : null}
    </span>
  );
  return (
    <section
      className={cn('border-t border-separator pt-4 first:border-t-0 first:pt-0', className)}
    >
      <div className="flex min-h-touch items-center gap-2">
        {collapsible ? (
          <h2 className="min-w-0 flex-1">
            <button
              type="button"
              aria-expanded={open}
              aria-controls={contentId}
              onClick={() => setOpen((o) => !o)}
              className={cn(
                '-ml-1 flex w-full min-w-0 items-center gap-1.5 rounded-lg px-1 text-left',
                focusRing,
              )}
            >
              <ChevronDown
                aria-hidden
                strokeWidth={2.5}
                className={cn(
                  'h-4 w-4 shrink-0 text-slate-500 transition-transform duration-medium ease-emphasized',
                  !open && '-rotate-90',
                )}
              />
              {heading}
            </button>
          </h2>
        ) : (
          <h2 className="min-w-0 flex-1">{heading}</h2>
        )}
        {action ? <div className="flex shrink-0 items-center">{action}</div> : null}
      </div>
      <AnimatePresence initial={false}>
        {open ? (
          <motion.div
            id={contentId}
            key="content"
            // Clip only while animating so card shadows inside aren't cut off once open.
            initial={{ height: 0, opacity: 0, overflow: 'hidden' }}
            animate={{
              height: 'auto',
              opacity: 1,
              transition: { duration: 0.32, ease: ease.emphasized },
              transitionEnd: { overflow: 'visible' },
            }}
            exit={{
              height: 0,
              opacity: 0,
              overflow: 'hidden',
              transition: { duration: 0.22, ease: ease.emphasized },
            }}
          >
            <div className="pb-2 pt-3">{children}</div>
          </motion.div>
        ) : null}
      </AnimatePresence>
    </section>
  );
}

/** Soft grey summary tile (no border, no shadow) for grouped facts: "Reservations", "Budget", stats. */
export function Tile({ className, children }: { className?: string; children: ReactNode }) {
  return <div className={cn('rounded-2xl bg-surface-muted p-4', className)}>{children}</div>;
}
