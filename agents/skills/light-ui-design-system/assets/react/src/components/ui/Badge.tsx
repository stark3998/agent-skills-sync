// src/components/ui/Badge.tsx
import type { ReactNode } from 'react';
import { cn } from '../../lib/cn';

export type BadgeTone = 'neutral' | 'blue' | 'green' | 'orange' | 'red' | 'purple';

const TONES: Record<BadgeTone, string> = {
  neutral: 'bg-fill text-slate-600',
  blue: 'bg-brand-50 text-brand-700',
  green: 'bg-risk-low-bg text-risk-low',
  orange: 'bg-risk-moderate-bg text-risk-moderate',
  red: 'bg-risk-high-bg text-risk-high',
  purple: 'bg-[#AF52DE]/12 text-[#8E3BB8]',
};

/** Small tinted pill for status/metadata (role, "Locked", "Tentative", counts). */
export function Badge({
  tone = 'neutral',
  icon,
  className,
  children,
}: {
  tone?: BadgeTone;
  icon?: ReactNode;
  className?: string;
  children: ReactNode;
}) {
  return (
    <span
      className={cn(
        'inline-flex items-center gap-1 whitespace-nowrap rounded-full px-2 py-0.5 text-caption font-semibold [&>svg]:h-3 [&>svg]:w-3',
        TONES[tone],
        className,
      )}
    >
      {icon}
      {children}
    </span>
  );
}
