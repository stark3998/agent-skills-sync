// src/components/ui/Card.tsx
import type { HTMLAttributes, ReactNode } from 'react';
import { cn } from '../../lib/cn';
import { IconTile, type IconTone } from './IconTile';

/** White surface card on the grey canvas (no borders; soft elevation). */
export function Card({ className, ...rest }: HTMLAttributes<HTMLDivElement>) {
  return <div className={cn('rounded-card bg-white shadow-card', className)} {...rest} />;
}

export function CardHeader({
  title,
  subtitle,
  icon,
  iconTone = 'blue',
  action,
  className,
}: {
  title: ReactNode;
  subtitle?: ReactNode;
  icon?: ReactNode;
  /** Colour of the icon tile (semantic: orange = caution, red = danger, green = ok ...). */
  iconTone?: IconTone;
  action?: ReactNode;
  className?: string;
}) {
  return (
    <div className={cn('flex items-center gap-3 px-4 pt-4', className)}>
      {icon ? <IconTile tone={iconTone}>{icon}</IconTile> : null}
      <div className="min-w-0 flex-1">
        <h2 className="truncate text-headline text-label">{title}</h2>
        {subtitle ? <p className="truncate text-footnote text-slate-500">{subtitle}</p> : null}
      </div>
      {action}
    </div>
  );
}
