// src/components/ui/Avatar.tsx
import { useState } from 'react';
import { cn } from '../../lib/cn';

function initials(name: string | null | undefined, email: string | null | undefined): string {
  const source = (name || email || '?').trim();
  const parts = source.split(/[\s@._-]+/).filter(Boolean);
  const letters =
    parts.length >= 2 ? `${parts[0]?.[0] ?? ''}${parts[1]?.[0] ?? ''}` : source.slice(0, 2);
  return letters.toUpperCase();
}

export function Avatar({
  name,
  email,
  src,
  size = 36,
  className,
}: {
  name?: string | null;
  email?: string | null;
  src?: string | null;
  size?: number;
  className?: string;
}) {
  const [failed, setFailed] = useState(false);
  const label = name || email || 'User';
  const dims = { width: size, height: size };
  if (src && !failed) {
    return (
      <img
        src={src}
        alt=""
        {...dims}
        referrerPolicy="no-referrer"
        onError={() => setFailed(true)}
        className={cn('shrink-0 rounded-full object-cover', className)}
      />
    );
  }
  return (
    <span
      aria-hidden
      title={label}
      style={dims}
      className={cn(
        'inline-flex shrink-0 select-none items-center justify-center rounded-full bg-gradient-to-b from-[#A1A1A6] to-[#7C7C82] text-xs font-semibold tracking-wide text-white',
        className,
      )}
    >
      {initials(name, email)}
    </span>
  );
}
