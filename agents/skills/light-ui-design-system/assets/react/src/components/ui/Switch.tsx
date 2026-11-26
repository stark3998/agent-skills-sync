// src/components/ui/Switch.tsx
import { cn } from '../../lib/cn';
import { focusRing } from './styles';

/** iOS-style on/off switch (role="switch") with label + optional description; 44px touch target. */
export function Switch({
  checked,
  onChange,
  label,
  description,
  disabled,
  className,
}: {
  checked: boolean;
  onChange: (next: boolean) => void;
  label: string;
  description?: string;
  disabled?: boolean;
  className?: string;
}) {
  return (
    <button
      type="button"
      role="switch"
      aria-checked={checked}
      disabled={disabled}
      onClick={() => onChange(!checked)}
      className={cn(
        'flex min-h-touch w-full items-center justify-between gap-4 rounded-xl text-left disabled:opacity-50',
        focusRing,
        className,
      )}
    >
      <span className="min-w-0">
        <span className="block text-callout text-label">{label}</span>
        {description ? (
          <span className="mt-0.5 block text-footnote text-slate-500">{description}</span>
        ) : null}
      </span>
      <span
        aria-hidden
        className={cn(
          'relative inline-flex h-[1.9375rem] w-[3.1875rem] shrink-0 items-center rounded-full p-0.5 transition-colors duration-medium ease-emphasized',
          checked ? 'bg-[#34C759]' : 'bg-slate-200',
        )}
      >
        <span
          className={cn(
            'h-[1.6875rem] w-[1.6875rem] rounded-full bg-white shadow-[0_3px_8px_rgb(0_0_0/0.15),0_1px_1px_rgb(0_0_0/0.16)] transition-transform duration-medium ease-ios',
            checked ? 'translate-x-5' : 'translate-x-0',
          )}
        />
      </span>
    </button>
  );
}
