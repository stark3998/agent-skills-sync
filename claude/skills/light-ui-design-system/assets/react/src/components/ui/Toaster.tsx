// src/components/ui/Toaster.tsx
import { useEffect } from 'react';
import { AnimatePresence, motion, type PanInfo } from 'motion/react';
import { AlertTriangle, CheckCircle2, Info, X, XCircle } from 'lucide-react';
import { cn } from '../../lib/cn';
import { ease, spring } from '../../lib/motion';
import { useToastStore, type Toast, type ToastTone } from '../../store/toast';

const toneStyles: Record<ToastTone, { icon: typeof Info; className: string }> = {
  info: { icon: Info, className: 'text-[#64B5FF]' },
  success: { icon: CheckCircle2, className: 'text-[#4CD964]' },
  warning: { icon: AlertTriangle, className: 'text-[#FFB340]' },
  error: { icon: XCircle, className: 'text-[#FF6961]' },
};

const lightFocus =
  'focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-white/80 focus-visible:ring-offset-0';

function ToastItem({ toast }: { toast: Toast }) {
  const dismiss = useToastStore((s) => s.dismiss);
  const { icon: Icon, className } = toneStyles[toast.tone];

  useEffect(() => {
    if (!toast.duration) return;
    const t = window.setTimeout(() => dismiss(toast.id), toast.duration);
    return () => window.clearTimeout(t);
  }, [toast.id, toast.duration, dismiss]);

  const onDragEnd = (_: unknown, info: PanInfo): void => {
    if (Math.abs(info.offset.x) > 90 || Math.abs(info.velocity.x) > 500) dismiss(toast.id);
  };

  return (
    <motion.li
      layout
      role={toast.tone === 'error' ? 'alert' : 'status'}
      initial={{ opacity: 0, y: 24, scale: 0.96 }}
      animate={{ opacity: 1, y: 0, scale: 1, transition: spring.smooth }}
      exit={{ opacity: 0, scale: 0.96, transition: { duration: 0.16, ease: ease.accelerate } }}
      drag="x"
      dragSnapToOrigin
      dragElastic={0.6}
      onDragEnd={onDragEnd}
      className="pointer-events-auto flex w-full cursor-grab touch-pan-y items-start gap-3 rounded-2xl bg-[#1C1C1E]/95 py-3 pl-4 pr-2 text-white shadow-overlay backdrop-blur-xl active:cursor-grabbing"
    >
      <Icon className={cn('mt-0.5 h-5 w-5 shrink-0', className)} aria-hidden />
      <div className="min-w-0 flex-1">
        <p className="text-subhead font-semibold">{toast.title}</p>
        {toast.description ? (
          <p className="mt-0.5 text-footnote text-white/70">{toast.description}</p>
        ) : null}
      </div>
      {toast.action ? (
        <button
          type="button"
          onClick={() => {
            toast.action?.onClick();
            dismiss(toast.id);
          }}
          className={cn(
            'pressable -my-1 shrink-0 self-center rounded-full px-3 py-2 text-subhead font-semibold text-[#64B5FF] hover:bg-white/10',
            lightFocus,
          )}
        >
          {toast.action.label}
        </button>
      ) : null}
      <button
        type="button"
        aria-label="Dismiss notification"
        onClick={() => dismiss(toast.id)}
        className={cn(
          '-my-1 flex h-8 w-8 shrink-0 items-center justify-center self-center rounded-full text-white/60 hover:bg-white/10 hover:text-white',
          lightFocus,
        )}
      >
        <X className="h-4 w-4" aria-hidden />
      </button>
    </motion.li>
  );
}

/** Snackbar viewport: bottom-centre above the tab bar on phones, bottom-right on desktop. Swipe sideways to dismiss. */
export function Toaster() {
  const toasts = useToastStore((s) => s.toasts);
  return (
    <div
      aria-live="polite"
      className="pointer-events-none fixed inset-x-0 bottom-[calc(var(--tabbar-h)+0.75rem+env(safe-area-inset-bottom))] z-[70] flex justify-center px-3 lg:bottom-6 lg:left-auto lg:right-6 lg:w-[24rem] lg:px-0"
    >
      <ol className="flex w-full max-w-md flex-col gap-2">
        <AnimatePresence initial={false}>
          {toasts.map((t) => (
            <ToastItem key={t.id} toast={t} />
          ))}
        </AnimatePresence>
      </ol>
    </div>
  );
}
