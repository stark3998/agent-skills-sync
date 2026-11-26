// src/lib/motion.ts
// Shared motion tokens (Material 3 easing + iOS-like springs). Every animation must use these so the app
// moves consistently; <MotionConfig reducedMotion="user"> in App.tsx honours the OS "reduce motion" setting.
import type { Transition, Variants } from 'motion/react';

export const ease = {
  /** M3 emphasized — most UI transitions. */
  emphasized: [0.2, 0, 0, 1],
  /** M3 emphasized decelerate — elements entering the screen. */
  decelerate: [0.05, 0.7, 0.1, 1],
  /** M3 emphasized accelerate — elements leaving the screen. */
  accelerate: [0.3, 0, 0.8, 0.15],
} as const satisfies Record<string, [number, number, number, number]>;

export const spring = {
  /** Small controls: toggles, tab indicators, chips. */
  snappy: { type: 'spring', stiffness: 520, damping: 40, mass: 0.8 },
  /** Cards, list items, layout changes. */
  smooth: { type: 'spring', stiffness: 320, damping: 34, mass: 1 },
  /** Bottom sheets / dialogs (iOS sheet feel: quick, no overshoot). */
  sheet: { type: 'spring', stiffness: 380, damping: 40, mass: 1 },
  /** Confirmation pop for badges/checkmarks: quick, almost no overshoot (never cartoon-bouncy). */
  bouncy: { type: 'spring', stiffness: 560, damping: 34, mass: 0.7 },
} as const satisfies Record<string, Transition>;

export const duration = { short: 0.15, medium: 0.25, long: 0.4 } as const;

/** Tab/page "fade through" (M3): outgoing fades quickly, incoming fades + rises. */
export const pageVariants: Variants = {
  initial: { opacity: 0, y: 8 },
  animate: { opacity: 1, y: 0, transition: { duration: 0.32, ease: ease.decelerate } },
  exit: { opacity: 0, transition: { duration: 0.1, ease: ease.accelerate } },
};

/** Parent for staggered lists (cards on Today, stops on Plan). */
export const listVariants: Variants = {
  initial: {},
  animate: { transition: { staggerChildren: 0.045, delayChildren: 0.02 } },
};

export const listItemVariants: Variants = {
  initial: { opacity: 0, y: 12 },
  animate: { opacity: 1, y: 0, transition: { duration: 0.36, ease: ease.decelerate } },
};

/** Popover/menu scale-in from its anchor. */
export const popoverVariants: Variants = {
  initial: { opacity: 0, scale: 0.94, y: -4 },
  animate: { opacity: 1, scale: 1, y: 0, transition: spring.snappy },
  exit: { opacity: 0, scale: 0.96, transition: { duration: 0.12, ease: ease.accelerate } },
};
