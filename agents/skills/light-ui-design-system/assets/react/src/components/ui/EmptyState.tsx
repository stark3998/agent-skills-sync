// src/components/ui/EmptyState.tsx
import type { ReactNode } from 'react';
import { cn } from '../../lib/cn';

export interface EmptyStateProps {
  icon: ReactNode;
  title: string;
  description?: ReactNode;
  action?: ReactNode;
  /** Small status pill above the title (e.g. "Pending"). */
  badge?: string;
  className?: string;
}

/** Calm, centred empty/placeholder state: tinted glyph, title, one line of guidance, one action. */
export function EmptyState({
  icon,
  title,
  description,
  action,
  badge,
  className,
}: EmptyStateProps) {
  return (
    <div
      className={cn('flex animate-fade-up flex-col items-center px-6 py-12 text-center', className)}
    >
      <div className="mb-4 flex h-16 w-16 items-center justify-center rounded-full bg-brand-50 text-brand-600 [&>svg]:h-7 [&>svg]:w-7">
        {icon}
      </div>
      {badge ? (
        <span className="mb-2 rounded-full bg-risk-moderate-bg px-2.5 py-0.5 text-caption font-semibold text-risk-moderate">
          {badge}
        </span>
      ) : null}
      <h2 className="text-title3 text-label">{title}</h2>
      {description ? (
        <div className="mt-1.5 max-w-sm text-subhead text-slate-500">{description}</div>
      ) : null}
      {action ? <div className="mt-6 flex flex-wrap justify-center gap-2">{action}</div> : null}
    </div>
  );
}
