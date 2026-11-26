// src/components/ui/SegmentedControl.tsx
import { useId, useRef, type KeyboardEvent, type ReactNode } from 'react';
import { motion } from 'motion/react';
import { cn } from '../../lib/cn';
import { spring } from '../../lib/motion';

export interface Segment<T extends string> {
  value: T;
  label: ReactNode;
  icon?: ReactNode;
  /** Small count bubble after the label. */
  count?: number;
}

/**
 * iOS segmented control with a sliding thumb. `role="tablist"` when it switches views (pass `controls`),
 * `radiogroup` when it picks a value.
 */
export function SegmentedControl<T extends string>({
  segments,
  value,
  onChange,
  label,
  mode = 'radiogroup',
  idPrefix,
  className,
}: {
  segments: ReadonlyArray<Segment<T>>;
  value: T;
  onChange: (value: T) => void;
  label: string;
  mode?: 'radiogroup' | 'tablist';
  /** For tablist mode: tab ids are `${idPrefix}-tab-${value}`, panels `${idPrefix}-panel-${value}`. */
  idPrefix?: string;
  className?: string;
}) {
  const layoutId = useId();
  const ref = useRef<HTMLDivElement>(null);
  const isTabs = mode === 'tablist';

  const onKeyDown = (e: KeyboardEvent<HTMLDivElement>): void => {
    const i = segments.findIndex((s) => s.value === value);
    let next = -1;
    if (e.key === 'ArrowRight' || e.key === 'ArrowDown') next = (i + 1) % segments.length;
    else if (e.key === 'ArrowLeft' || e.key === 'ArrowUp')
      next = (i - 1 + segments.length) % segments.length;
    else if (e.key === 'Home') next = 0;
    else if (e.key === 'End') next = segments.length - 1;
    if (next < 0) return;
    e.preventDefault();
    const seg = segments[next];
    if (!seg) return;
    onChange(seg.value);
    ref.current?.querySelectorAll<HTMLButtonElement>('button')[next]?.focus();
  };

  return (
    <div
      ref={ref}
      role={mode}
      aria-label={label}
      onKeyDown={onKeyDown}
      className={cn('relative flex rounded-[0.6875rem] bg-fill p-0.5', className)}
    >
      {segments.map((s) => {
        const active = s.value === value;
        return (
          <button
            key={s.value}
            type="button"
            role={isTabs ? 'tab' : 'radio'}
            id={isTabs && idPrefix ? `${idPrefix}-tab-${s.value}` : undefined}
            aria-controls={isTabs && idPrefix ? `${idPrefix}-panel-${s.value}` : undefined}
            aria-selected={isTabs ? active : undefined}
            aria-checked={isTabs ? undefined : active}
            tabIndex={active ? 0 : -1}
            onClick={() => onChange(s.value)}
            className={cn(
              'relative flex min-h-[2.25rem] flex-1 items-center justify-center gap-1.5 rounded-[0.5625rem] px-3 text-footnote font-semibold transition-colors duration-short focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-brand-600',
              active ? 'text-label' : 'text-slate-600 hover:text-label',
            )}
          >
            {active ? (
              <motion.span
                layoutId={layoutId}
                transition={spring.snappy}
                aria-hidden
                className="absolute inset-0 rounded-[0.5625rem] bg-white shadow-[0_3px_8px_rgb(0_0_0/0.12),0_0_0_0.5px_rgb(0_0_0/0.04)]"
              />
            ) : null}
            <span className="relative flex items-center gap-1.5 [&>svg]:h-4 [&>svg]:w-4">
              {s.icon}
              {s.label}
              {s.count ? (
                <span className="rounded-full bg-[#FF3B30] px-1.5 text-caption2 font-bold leading-4 text-white">
                  {s.count > 99 ? '99+' : s.count}
                </span>
              ) : null}
            </span>
          </button>
        );
      })}
    </div>
  );
}
