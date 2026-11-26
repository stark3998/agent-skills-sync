// src/store/toast.ts
import { create } from 'zustand';

export type ToastTone = 'info' | 'success' | 'warning' | 'error';

export interface Toast {
  id: number;
  title: string;
  description?: string;
  tone: ToastTone;
  /** ms; 0 = sticky until dismissed */
  duration: number;
  action?: { label: string; onClick: () => void };
}

interface ToastState {
  toasts: Toast[];
  push: (
    t: Omit<Toast, 'id' | 'tone' | 'duration'> & Partial<Pick<Toast, 'tone' | 'duration'>>,
  ) => number;
  dismiss: (id: number) => void;
  clear: () => void;
}

let nextId = 1;
const MAX_TOASTS = 4;

export const useToastStore = create<ToastState>()((set) => ({
  toasts: [],
  push: (t) => {
    const id = nextId++;
    const toast: Toast = { tone: 'info', duration: t.tone === 'error' ? 8000 : 4000, ...t, id };
    set((s) => ({ toasts: [...s.toasts, toast].slice(-MAX_TOASTS) }));
    return id;
  },
  dismiss: (id) => set((s) => ({ toasts: s.toasts.filter((t) => t.id !== id) })),
  clear: () => set({ toasts: [] }),
}));

type ToastInput = Parameters<ToastState['push']>[0];
type ToastShortcutInput = Omit<ToastInput, 'title' | 'tone'>;

/** Imperative toast API usable outside React (e.g. mutation callbacks). */
export const toast = Object.assign((input: ToastInput) => useToastStore.getState().push(input), {
  success: (title: string, opts?: ToastShortcutInput) =>
    useToastStore.getState().push({ ...opts, title, tone: 'success' }),
  error: (title: string, opts?: ToastShortcutInput) =>
    useToastStore.getState().push({ ...opts, title, tone: 'error' }),
  warning: (title: string, opts?: ToastShortcutInput) =>
    useToastStore.getState().push({ ...opts, title, tone: 'warning' }),
  info: (title: string, opts?: ToastShortcutInput) =>
    useToastStore.getState().push({ ...opts, title, tone: 'info' }),
  dismiss: (id: number) => useToastStore.getState().dismiss(id),
});
