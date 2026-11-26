// src/components/ui/IconTile.tsx
import type { ReactNode } from 'react';
import { cn } from '../../lib/cn';

export type IconTone =
  'blue' | 'green' | 'orange' | 'red' | 'purple' | 'teal' | 'indigo' | 'pink' | 'gray' | 'yellow';

const SOLID: Record<IconTone, string> = {
  blue: 'bg-[#0A84FF]',
  green: 'bg-[#30C759]',
  orange: 'bg-[#FF9500]',
  red: 'bg-[#FF3B30]',
  purple: 'bg-[#AF52DE]',
  teal: 'bg-[#30B0C7]',
  indigo: 'bg-[#5856D6]',
  pink: 'bg-[#FF2D55]',
  gray: 'bg-[#8E8E93]',
  yellow: 'bg-[#FFCC00]',
};

const TINTED: Record<IconTone, string> = {
  blue: 'bg-[#0A84FF]/10 text-[#0062CC]',
  green: 'bg-[#30C759]/12 text-[#1F7A35]',
  orange: 'bg-[#FF9500]/12 text-[#B25000]',
  red: 'bg-[#FF3B30]/10 text-[#C4161C]',
  purple: 'bg-[#AF52DE]/12 text-[#8E3BB8]',
  teal: 'bg-[#30B0C7]/12 text-[#0E7A8C]',
  indigo: 'bg-[#5856D6]/10 text-[#3F3DB8]',
  pink: 'bg-[#FF2D55]/10 text-[#C8133B]',
  gray: 'bg-fill text-slate-600',
  yellow: 'bg-[#FFCC00]/20 text-[#8A6A00]',
};

const SIZES = {
  sm: 'h-7 w-7 rounded-[0.5rem] [&>svg]:h-4 [&>svg]:w-4',
  md: 'h-9 w-9 rounded-[0.625rem] [&>svg]:h-5 [&>svg]:w-5',
  lg: 'h-11 w-11 rounded-xl [&>svg]:h-6 [&>svg]:w-6',
} as const;

/**
 * Rounded-square icon badge. `solid` = iOS Settings style (white glyph on colour), `tinted` = M3 tonal.
 */
export function IconTile({
  tone = 'blue',
  variant = 'tinted',
  size = 'md',
  className,
  children,
}: {
  tone?: IconTone;
  variant?: 'solid' | 'tinted';
  size?: keyof typeof SIZES;
  className?: string;
  children: ReactNode;
}) {
  return (
    <span
      aria-hidden
      className={cn(
        'inline-flex shrink-0 items-center justify-center',
        SIZES[size],
        variant === 'solid' ? cn(SOLID[tone], 'text-white') : TINTED[tone],
        className,
      )}
    >
      {children}
    </span>
  );
}
