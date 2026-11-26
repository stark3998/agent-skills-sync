// src/components/ui/Spinner.tsx
import { Loader2 } from 'lucide-react';
import { cn } from '../../lib/cn';

/** Inline activity indicator (buttons, rows). */
export function Spinner({ className }: { className?: string }) {
  return <Loader2 className={cn('h-4 w-4 animate-spin', className)} aria-hidden />;
}

/** Full-screen boot/loading state (used while auth resolves and for lazy route chunks). */
export function FullPageLoader({ label = 'Loading\u2026' }: { label?: string }) {
  return (
    <div className="flex min-h-dvh animate-fade-in flex-col items-center justify-center gap-5 bg-canvas">
      <img
        src="/icons/icon-192.png"
        alt=""
        className="h-16 w-16 animate-pulse rounded-[1.125rem] shadow-raised"
      />
      <p role="status" className="text-footnote text-slate-500">
        {label}
      </p>
    </div>
  );
}
