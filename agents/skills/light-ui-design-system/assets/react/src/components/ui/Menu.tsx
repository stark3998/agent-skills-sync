// src/components/ui/Menu.tsx
import { useCallback, useId, useRef, useState, type KeyboardEvent, type ReactNode } from 'react';
import { AnimatePresence, motion } from 'motion/react';
import { MoreHorizontal } from 'lucide-react';
import { useDismiss } from '../../hooks/useDismiss';
import { cn } from '../../lib/cn';
import { popoverVariants } from '../../lib/motion';
import { focusRing } from './styles';

export interface MenuItem {
  key: string;
  label: string;
  icon?: ReactNode;
  onSelect: () => void;
  danger?: boolean;
  disabled?: boolean;
}

/** "More" (...) button with an iOS context-menu style popover; full keyboard support (arrows, Home/End, Escape). */
export function KebabMenu({ label, items }: { label: string; items: MenuItem[] }) {
  const [open, setOpen] = useState(false);
  const ref = useRef<HTMLDivElement>(null);
  const buttonRef = useRef<HTMLButtonElement>(null);
  const menuId = useId();
  const close = useCallback(() => setOpen(false), []);
  useDismiss(ref, open, close);

  const focusItem = (index: number): void => {
    const nodes = ref.current?.querySelectorAll<HTMLButtonElement>(
      '[role="menuitem"]:not([disabled])',
    );
    if (!nodes || nodes.length === 0) return;
    const i = ((index % nodes.length) + nodes.length) % nodes.length;
    nodes[i]?.focus();
  };

  const onMenuKey = (e: KeyboardEvent<HTMLDivElement>): void => {
    const nodes = Array.from(
      ref.current?.querySelectorAll<HTMLButtonElement>('[role="menuitem"]:not([disabled])') ?? [],
    );
    const current = nodes.findIndex((n) => n === document.activeElement);
    if (e.key === 'ArrowDown') {
      e.preventDefault();
      focusItem(current + 1);
    } else if (e.key === 'ArrowUp') {
      e.preventDefault();
      focusItem(current - 1);
    } else if (e.key === 'Home') {
      e.preventDefault();
      focusItem(0);
    } else if (e.key === 'End') {
      e.preventDefault();
      focusItem(nodes.length - 1);
    } else if (e.key === 'Escape' || e.key === 'Tab') {
      setOpen(false);
      if (e.key === 'Escape') buttonRef.current?.focus();
    }
  };

  return (
    <div ref={ref} className="relative">
      <button
        ref={buttonRef}
        type="button"
        aria-label={label}
        aria-haspopup="menu"
        aria-expanded={open}
        aria-controls={open ? menuId : undefined}
        onClick={() => {
          setOpen((o) => !o);
          if (!open) window.setTimeout(() => focusItem(0), 0);
        }}
        onKeyDown={(e) => {
          if (e.key === 'ArrowDown' && !open) {
            e.preventDefault();
            setOpen(true);
            window.setTimeout(() => focusItem(0), 0);
          }
        }}
        className={cn(
          'pressable flex h-11 w-11 items-center justify-center rounded-full text-slate-500 hover:bg-fill',
          open && 'bg-fill text-label',
          focusRing,
        )}
      >
        <MoreHorizontal className="h-5 w-5" aria-hidden />
      </button>
      <AnimatePresence>
        {open ? (
          <motion.div
            id={menuId}
            role="menu"
            aria-label={label}
            onKeyDown={onMenuKey}
            variants={popoverVariants}
            initial="initial"
            animate="animate"
            exit="exit"
            style={{ transformOrigin: 'top right' }}
            className="list-group absolute right-0 top-12 z-40 w-60 overflow-hidden rounded-2xl bg-white/95 shadow-overlay backdrop-blur-xl [--list-inset:0px]"
          >
            {items.map((item) => (
              <button
                key={item.key}
                type="button"
                role="menuitem"
                disabled={item.disabled}
                onClick={() => {
                  setOpen(false);
                  item.onSelect();
                }}
                className={cn(
                  'flex min-h-touch w-full items-center justify-between gap-3 px-4 text-left text-callout transition-colors hover:bg-slate-100 focus:bg-slate-100 focus:outline-none disabled:opacity-40',
                  item.danger ? 'text-[#E5322B]' : 'text-label',
                )}
              >
                {item.label}
                {item.icon ? (
                  <span aria-hidden className="[&>svg]:h-[1.125rem] [&>svg]:w-[1.125rem]">
                    {item.icon}
                  </span>
                ) : null}
              </button>
            ))}
          </motion.div>
        ) : null}
      </AnimatePresence>
    </div>
  );
}
