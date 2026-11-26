// src/components/ui/styles.ts
import { cn } from '../../lib/cn';

/**
 * Button variants (Material 3 roles, Apple capsule shapes):
 *  primary  - filled accent (one per view: the main action)
 *  tonal    - tinted accent (secondary actions)
 *  secondary- alias of tonal (kept for existing call sites)
 *  outline  - white with hairline border
 *  plain    - grey fill (iOS "gray" button)
 *  ghost    - transparent, neutral text (toolbar / icon buttons)
 *  text     - transparent, accent text (inline actions, "See all")
 *  danger   - filled destructive
 *  danger-tonal - tinted destructive
 */
export type ButtonVariant =
  | 'primary'
  | 'tonal'
  | 'secondary'
  | 'outline'
  | 'plain'
  | 'ghost'
  | 'text'
  | 'danger'
  | 'danger-tonal';
export type ButtonSize = 'sm' | 'md' | 'lg' | 'icon' | 'icon-sm';

/** Shared, WCAG-visible focus ring. */
export const focusRing =
  'focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-brand-600 focus-visible:ring-offset-2 focus-visible:ring-offset-white';

const variants: Record<ButtonVariant, string> = {
  primary:
    'bg-brand-600 text-white shadow-button hover:bg-brand-500 active:bg-brand-700 disabled:bg-brand-600/50 disabled:shadow-none',
  tonal: 'bg-brand-50 text-brand-700 hover:bg-brand-100 active:bg-brand-200',
  secondary: 'bg-brand-50 text-brand-700 hover:bg-brand-100 active:bg-brand-200',
  outline:
    'bg-white text-label ring-1 ring-inset ring-slate-300/80 hover:bg-slate-50 active:bg-slate-100',
  plain: 'bg-fill text-label hover:bg-fill-strong active:bg-fill-strong',
  ghost: 'text-slate-700 hover:bg-fill active:bg-fill-strong',
  text: 'text-brand-700 hover:bg-brand-50 active:bg-brand-100',
  danger: 'bg-[#E5322B] text-white shadow-button hover:bg-[#F04A43] active:bg-[#C4161C]',
  'danger-tonal': 'bg-risk-high-bg text-risk-high hover:bg-[#FFDCDA] active:bg-[#FFCCC9]',
};

const sizes: Record<ButtonSize, string> = {
  sm: 'h-8 gap-1.5 rounded-full px-3.5 text-footnote',
  md: 'min-h-touch gap-2 rounded-full px-5 text-subhead',
  lg: 'h-[3.25rem] gap-2 rounded-full px-6 text-callout',
  icon: 'h-11 w-11 rounded-full',
  'icon-sm': 'h-9 w-9 rounded-full',
};

/** Class string for button-styled elements, including links (`<a>` / `<Link>`). */
export function buttonClasses(
  variant: ButtonVariant = 'primary',
  size: ButtonSize = 'md',
  className?: string,
): string {
  return cn(
    'pressable inline-flex shrink-0 items-center justify-center whitespace-nowrap font-semibold disabled:cursor-not-allowed disabled:opacity-50 [&>svg]:shrink-0',
    size === 'sm' ? '[&>svg]:h-4 [&>svg]:w-4' : '[&>svg]:h-[1.125rem] [&>svg]:w-[1.125rem]',
    focusRing,
    variants[variant],
    sizes[size],
    className,
  );
}

/** Plain text input / select / textarea (M3 filled field on iOS grey). */
export const fieldClasses =
  'block w-full rounded-control border-0 bg-fill px-3.5 py-2.5 text-callout text-label placeholder:text-slate-400 transition-shadow duration-short ease-emphasized focus:bg-white focus:outline-none focus:ring-2 focus:ring-brand-600 disabled:opacity-60';

/** Field label above an input. */
export const labelClasses = 'mb-1.5 block text-footnote font-medium text-slate-600';
