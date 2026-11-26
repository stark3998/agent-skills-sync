// src/components/ui/RetryButton.tsx
import type { ReactNode } from 'react';
import { RotateCw } from 'lucide-react';
import { useCountdown } from '../../hooks/useCountdown';
import { formatWait } from '../../lib/errors';
import { Button, type ButtonProps } from './Button';

export interface RetryButtonProps extends Omit<ButtonProps, 'onClick' | 'children'> {
  onRetry: () => void;
  /** Epoch ms before which retrying is pointless (a 429's `retryAfter`): disabled with a countdown until then. */
  retryAt?: number | null;
  children?: ReactNode;
  /** Show the circular-arrow glyph (default true). */
  icon?: boolean;
}

/**
 * "Retry" that waits out a rate limit: disabled and counting down ("Retry in 37 s") until `retryAt`. The countdown
 * is visual only, so the accessible name stays "Retry" and live regions aren't flooded every second.
 */
export function RetryButton({
  onRetry,
  retryAt,
  children = 'Retry',
  icon = true,
  disabled,
  size = 'sm',
  variant = 'outline',
  ...rest
}: RetryButtonProps) {
  const wait = useCountdown(retryAt);
  return (
    <Button
      {...rest}
      size={size}
      variant={variant}
      disabled={disabled || wait > 0}
      onClick={onRetry}
    >
      {icon ? <RotateCw aria-hidden /> : null}
      {children}
      {wait > 0 ? (
        <span aria-hidden className="font-normal tabular-nums">
          in {formatWait(wait)}
        </span>
      ) : null}
    </Button>
  );
}
