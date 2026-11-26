// src/components/ui/PageHeader.tsx
import { useEffect, useRef, type ReactNode } from 'react';
import { cn } from '../../lib/cn';
import { useChromeStore } from '../../store/chrome';

/**
 * iOS large title. While it is visible the nav bar shows the app/context title; once it scrolls under the bar, the bar
 * cross-fades to a compact copy of this title.
 */
export function PageHeader({
  title,
  subtitle,
  action,
  className,
}: {
  title: string;
  subtitle?: ReactNode;
  action?: ReactNode;
  className?: string;
}) {
  const ref = useRef<HTMLHeadingElement>(null);
  const setPageTitle = useChromeStore((s) => s.setPageTitle);
  const setTitleCollapsed = useChromeStore((s) => s.setTitleCollapsed);

  useEffect(() => {
    setPageTitle(title);
    const el = ref.current;
    let observer: IntersectionObserver | undefined;
    if (el && typeof IntersectionObserver === 'function') {
      // The sticky header covers the top 56px (+ safe area); treat the title as hidden once under it.
      observer = new IntersectionObserver(
        ([entry]) => setTitleCollapsed(entry ? !entry.isIntersecting : false),
        { rootMargin: '-64px 0px 0px 0px', threshold: 0 },
      );
      observer.observe(el);
    }
    return () => {
      observer?.disconnect();
      setPageTitle(null);
      setTitleCollapsed(false);
    };
  }, [title, setPageTitle, setTitleCollapsed]);

  return (
    <div className={cn('flex items-end justify-between gap-3 pt-1', className)}>
      <div className="min-w-0">
        <h1 ref={ref} className="text-large-title text-label">
          {title}
        </h1>
        {subtitle ? <p className="mt-0.5 text-subhead text-slate-500">{subtitle}</p> : null}
      </div>
      {action ? <div className="flex shrink-0 items-center gap-1 pb-1">{action}</div> : null}
    </div>
  );
}

/** Standard tab content container (mobile padding, readable max width). */
export function TabPage({ children, className }: { children: ReactNode; className?: string }) {
  return (
    <div className={cn('mx-auto w-full max-w-3xl space-y-5 px-4 pt-3 sm:px-6 lg:pt-6', className)}>
      {children}
    </div>
  );
}
