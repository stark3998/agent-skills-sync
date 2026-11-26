// src/components/ui/List.tsx
import type { ReactNode } from 'react';
import { Link } from 'react-router-dom';
import { ChevronRight } from 'lucide-react';
import { cn } from '../../lib/cn';
import { IconTile, type IconTone } from './IconTile';
import { focusRing } from './styles';

/** iOS inset-grouped section: caps caption, white rounded group with hairline separators, footnote. */
export function ListSection({
  title,
  footer,
  action,
  children,
  className,
  inset = '3.75rem',
}: {
  title?: ReactNode;
  footer?: ReactNode;
  action?: ReactNode;
  children: ReactNode;
  className?: string;
  /** Leading inset of row separators (default aligns with text after a 36px icon tile). */
  inset?: string;
}) {
  return (
    <section className={className}>
      {title || action ? (
        <div className="flex items-end justify-between">
          {title ? <h2 className="section-label">{title}</h2> : <span />}
          {action ? <div className="pb-1 pr-2">{action}</div> : null}
        </div>
      ) : null}
      <div
        // Round the end rows instead of clipping, so popover menus inside rows can overflow the group.
        className="list-group rounded-card bg-white shadow-card [&>*:first-child]:rounded-t-card [&>*:last-child]:rounded-b-card"
        style={{ ['--list-inset' as string]: inset }}
      >
        {children}
      </div>
      {footer ? <p className="px-4 pt-1.5 text-footnote text-slate-500">{footer}</p> : null}
    </section>
  );
}

interface RowBase {
  icon?: ReactNode;
  iconTone?: IconTone;
  title: ReactNode;
  subtitle?: ReactNode;
  /** Trailing value text or element (e.g. "On", a badge, a switch). */
  detail?: ReactNode;
  destructive?: boolean;
  className?: string;
}

function RowBody({
  icon,
  iconTone = 'blue',
  title,
  subtitle,
  detail,
  destructive,
  chevron,
}: RowBase & { chevron?: boolean }) {
  return (
    <>
      {icon ? (
        <IconTile tone={destructive ? 'red' : iconTone} variant="solid" size="sm">
          {icon}
        </IconTile>
      ) : null}
      <span className="min-w-0 flex-1 py-3">
        <span
          className={cn(
            'block truncate text-callout',
            destructive ? 'text-[#E5322B]' : 'text-label',
          )}
        >
          {title}
        </span>
        {subtitle ? <span className="block text-footnote text-slate-500">{subtitle}</span> : null}
      </span>
      {detail !== undefined ? (
        <span className="shrink-0 text-callout text-slate-500">{detail}</span>
      ) : null}
      {chevron ? (
        <ChevronRight className="h-4 w-4 shrink-0 text-slate-300" aria-hidden strokeWidth={2.5} />
      ) : null}
    </>
  );
}

const rowClass = 'flex min-h-touch w-full items-center gap-3 px-4 text-left';
const interactive = 'transition-colors duration-short hover:bg-slate-50 active:bg-slate-100';

/** Static row (content only) or tappable row (`onClick`, `to` or `href`). */
export function ListRow(
  props: RowBase & {
    onClick?: () => void;
    to?: string;
    href?: string;
    external?: boolean;
    disabled?: boolean;
    chevron?: boolean;
  },
) {
  const { onClick, to, href, external, disabled, className } = props;
  const chevron = props.chevron ?? Boolean(to || href || onClick);
  const cls = cn(
    rowClass,
    (onClick || to || href) && interactive,
    focusRing,
    'focus-visible:ring-inset focus-visible:ring-offset-0',
    className,
  );
  if (to) {
    return (
      <Link to={to} className={cls}>
        <RowBody {...props} chevron={chevron} />
      </Link>
    );
  }
  if (href) {
    return (
      <a
        href={href}
        className={cls}
        {...(external ? { target: '_blank', rel: 'noopener noreferrer' } : {})}
      >
        <RowBody {...props} chevron={chevron} />
      </a>
    );
  }
  if (onClick) {
    return (
      <button
        type="button"
        onClick={onClick}
        disabled={disabled}
        className={cn(cls, 'disabled:opacity-50')}
      >
        <RowBody {...props} chevron={chevron} />
      </button>
    );
  }
  return (
    <div className={cn(rowClass, className)}>
      <RowBody {...props} chevron={false} />
    </div>
  );
}
