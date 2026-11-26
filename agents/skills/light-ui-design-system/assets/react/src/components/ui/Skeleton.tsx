// src/components/ui/Skeleton.tsx
import type { HTMLAttributes } from 'react';
import { cn } from '../../lib/cn';

/** Shimmering placeholder block; size it to mirror the final layout (e.g. `h-4 w-3/4`). */
export function Skeleton({ className, ...rest }: HTMLAttributes<HTMLDivElement>) {
  return <div aria-hidden className={cn('skeleton rounded-md', className)} {...rest} />;
}

/** Card-shaped skeleton with a title row and a few text lines. */
export function SkeletonCard({ lines = 3, className }: { lines?: number; className?: string }) {
  return (
    <div className={cn('rounded-card bg-white p-4 shadow-card', className)}>
      <div className="flex items-center gap-3">
        <Skeleton className="h-9 w-9 rounded-[0.625rem]" />
        <div className="flex-1 space-y-2">
          <Skeleton className="h-4 w-1/2" />
          <Skeleton className="h-3 w-1/3" />
        </div>
      </div>
      <div className="mt-4 space-y-2">
        {Array.from({ length: lines }, (_, i) => (
          <Skeleton key={`line-${i}`} className={cn('h-3', i === lines - 1 ? 'w-2/3' : 'w-full')} />
        ))}
      </div>
    </div>
  );
}
