// src/components/ui/Sheet.tsx
import {
  useEffect,
  useId,
  useRef,
  type PointerEvent as ReactPointerEvent,
  type ReactNode,
  type RefObject,
} from 'react';
import { createPortal } from 'react-dom';
import { AnimatePresence, motion, useDragControls, type PanInfo } from 'motion/react';
import { X } from 'lucide-react';
import { useMediaQuery } from '../../hooks/useMediaQuery';
import { cn } from '../../lib/cn';
import { ease, spring } from '../../lib/motion';
import { focusRing } from './styles';

/** Open sheets, bottom-most first: only the top one reacts to Escape / owns the focus trap. */
const stack: string[] = [];

const FOCUSABLE =
  'a[href],button:not([disabled]),input:not([disabled]):not([type="hidden"]),select:not([disabled]),textarea:not([disabled]),[tabindex]:not([tabindex="-1"])';

/** Drag distance (px) or fling velocity (px/s) that dismisses a bottom sheet. */
const DISMISS_OFFSET = 110;
const DISMISS_VELOCITY = 650;

export interface SheetProps {
  open: boolean;
  onClose: () => void;
  title: ReactNode;
  description?: ReactNode;
  children: ReactNode;
  /** Sticky footer (actions). */
  footer?: ReactNode;
  /** `md` (default) ~ 30rem on desktop, `lg` ~ 42rem. */
  size?: 'md' | 'lg';
  /** Element to focus first (defaults to the panel itself). */
  initialFocusRef?: RefObject<HTMLElement | null>;
}

/**
 * Accessible modal sheet. Phones: iOS-style bottom sheet that springs up and can be dragged down to dismiss
 * (from the grabber/header). >= 640px: centred dialog that scales in. Escape / backdrop close, focus trap,
 * focus restore, body scroll lock. Stacks (a preview sheet can open on top of a form sheet).
 */
export function Sheet(props: SheetProps) {
  return createPortal(
    <AnimatePresence>{props.open ? <SheetPanel key="sheet" {...props} /> : null}</AnimatePresence>,
    document.body,
  );
}

function SheetPanel({
  onClose,
  title,
  description,
  children,
  footer,
  size = 'md',
  initialFocusRef,
}: SheetProps) {
  const id = useId();
  const titleId = `${id}-title`;
  const descId = `${id}-desc`;
  const panelRef = useRef<HTMLDivElement>(null);
  const onCloseRef = useRef(onClose);
  onCloseRef.current = onClose;
  const wide = useMediaQuery('(min-width: 640px)');
  const dragControls = useDragControls();

  useEffect(() => {
    const previouslyFocused = document.activeElement as HTMLElement | null;
    stack.push(id);
    const prevOverflow = document.body.style.overflow;
    document.body.style.overflow = 'hidden';

    const focusTimer = window.setTimeout(() => {
      const panel = panelRef.current;
      if (!panel) return;
      const target =
        initialFocusRef?.current ?? panel.querySelector<HTMLElement>('[data-autofocus]') ?? panel;
      // Focusing the panel (not the first input) keeps the scroll at the top and avoids popping the
      // on-screen keyboard on phones; Tab moves into the content.
      target.focus({ preventScroll: true });
    }, 0);

    const onKey = (e: KeyboardEvent): void => {
      if (stack[stack.length - 1] !== id) return;
      if (e.key === 'Escape') {
        e.stopPropagation();
        onCloseRef.current();
        return;
      }
      if (e.key === 'Tab' && panelRef.current) {
        const items = Array.from(panelRef.current.querySelectorAll<HTMLElement>(FOCUSABLE)).filter(
          (el) => !el.hasAttribute('disabled') && el.getAttribute('aria-hidden') !== 'true',
        );
        const first = items[0];
        const last = items[items.length - 1];
        if (!first || !last) return;
        if (e.shiftKey && document.activeElement === first) {
          e.preventDefault();
          last.focus();
        } else if (!e.shiftKey && document.activeElement === last) {
          e.preventDefault();
          first.focus();
        }
      }
    };
    document.addEventListener('keydown', onKey);
    return () => {
      window.clearTimeout(focusTimer);
      document.removeEventListener('keydown', onKey);
      const i = stack.indexOf(id);
      if (i !== -1) stack.splice(i, 1);
      if (stack.length === 0) document.body.style.overflow = prevOverflow;
      previouslyFocused?.focus?.({ preventScroll: true });
    };
    // initialFocusRef is a ref object; intentionally only run on mount/unmount.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [id]);

  const onDragEnd = (_: unknown, info: PanInfo): void => {
    if (info.offset.y > DISMISS_OFFSET || info.velocity.y > DISMISS_VELOCITY) onCloseRef.current();
  };

  const startDrag = (e: ReactPointerEvent): void => {
    if (wide) return;
    // Don't hijack taps on the close button.
    if ((e.target as HTMLElement).closest('button')) return;
    dragControls.start(e);
  };

  return (
    <div className="fixed inset-0 z-[60] flex items-end justify-center sm:items-center sm:p-6">
      <motion.div
        aria-hidden
        className="absolute inset-0 bg-black/30"
        initial={{ opacity: 0 }}
        animate={{ opacity: 1, transition: { duration: 0.25, ease: ease.emphasized } }}
        exit={{ opacity: 0, transition: { duration: 0.2, ease: ease.accelerate } }}
        onClick={() => onCloseRef.current()}
      />
      <motion.div
        ref={panelRef}
        role="dialog"
        aria-modal="true"
        aria-labelledby={titleId}
        aria-describedby={description ? descId : undefined}
        tabIndex={-1}
        className={cn(
          'relative flex max-h-[92dvh] w-full flex-col overflow-hidden rounded-t-sheet bg-white shadow-overlay focus:outline-none',
          'sm:max-h-[min(88dvh,52rem)] sm:rounded-sheet',
          size === 'lg' ? 'sm:max-w-[42rem]' : 'sm:max-w-[30rem]',
        )}
        initial={wide ? { opacity: 0, scale: 0.96, y: 12 } : { y: '100%' }}
        animate={
          wide
            ? { opacity: 1, scale: 1, y: 0, transition: spring.sheet }
            : { y: 0, transition: spring.sheet }
        }
        exit={
          wide
            ? { opacity: 0, scale: 0.97, transition: { duration: 0.15, ease: ease.accelerate } }
            : { y: '100%', transition: { duration: 0.24, ease: ease.accelerate } }
        }
        drag={wide ? false : 'y'}
        dragListener={false}
        dragControls={dragControls}
        dragConstraints={{ top: 0, bottom: 0 }}
        dragElastic={{ top: 0, bottom: 0.7 }}
        onDragEnd={onDragEnd}
      >
        <div onPointerDown={startDrag} className="shrink-0 touch-none sm:touch-auto">
          <div
            aria-hidden
            className="mx-auto mt-2 h-[5px] w-9 rounded-full bg-slate-300 sm:hidden"
          />
          <header className="flex items-start gap-3 px-5 pb-3 pt-3 sm:pt-5">
            <div className="min-w-0 flex-1">
              <h2 id={titleId} className="text-title3 text-label">
                {title}
              </h2>
              {description ? (
                <p id={descId} className="mt-0.5 text-subhead text-slate-500">
                  {description}
                </p>
              ) : null}
            </div>
            <button
              type="button"
              onClick={() => onCloseRef.current()}
              aria-label="Close"
              className={cn(
                'pressable -mr-2 -mt-1.5 flex h-11 w-11 shrink-0 items-center justify-center rounded-full',
                focusRing,
              )}
            >
              <span className="flex h-[1.875rem] w-[1.875rem] items-center justify-center rounded-full bg-fill text-slate-500 transition-colors hover:bg-fill-strong">
                <X className="h-4 w-4" aria-hidden strokeWidth={2.6} />
              </span>
            </button>
          </header>
        </div>
        <div className="sheet-body min-h-0 flex-1 overflow-y-auto overscroll-contain px-5 pb-5">
          {children}
        </div>
        {footer ? (
          <div className="flex flex-wrap items-center justify-end gap-2 border-t border-separator bg-white/90 px-5 py-3 pb-[calc(0.75rem+env(safe-area-inset-bottom))] backdrop-blur sm:pb-3">
            {footer}
          </div>
        ) : null}
      </motion.div>
    </div>
  );
}
