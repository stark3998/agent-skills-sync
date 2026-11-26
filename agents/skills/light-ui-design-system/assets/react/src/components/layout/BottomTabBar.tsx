// src/components/layout/BottomTabBar.tsx
import { NavLink } from 'react-router-dom';
import { motion } from 'motion/react';
import { cn } from '../../lib/cn';
import { spring } from '../../lib/motion';
import { MOBILE_TABS } from './tabs';

/**
 * Mobile navigation bar (hidden >= 1024px): translucent iOS material, Material 3 active-indicator pill that
 * slides between tabs. Padded for the home indicator.
 */
export function BottomTabBar({ label = 'Sections' }: { label?: string }) {
  return (
    <nav
      aria-label={label}
      className="material-bar fixed inset-x-0 bottom-0 z-40 pb-safe-bottom shadow-[0_-0.5px_0_rgb(0_0_0/0.15)] lg:hidden"
    >
      <ul className="mx-auto flex h-[var(--tabbar-h)] max-w-xl items-stretch px-[env(safe-area-inset-left)]">
        {MOBILE_TABS.map(({ id, path, label: tabLabel, icon: Icon }) => (
          <li key={id} className="flex-1">
            <NavLink
              to={path}
              className={({ isActive }) =>
                cn(
                  'group flex h-full flex-col items-center justify-center gap-0.5 text-caption2 font-medium transition-colors duration-short focus-visible:outline-none',
                  isActive ? 'text-brand-700' : 'text-slate-500 active:text-slate-700',
                )
              }
            >
              {({ isActive }) => (
                <>
                  <span className="relative flex h-8 w-14 items-center justify-center rounded-full group-focus-visible:ring-2 group-focus-visible:ring-brand-600">
                    {isActive ? (
                      <motion.span
                        layoutId="tabbar-indicator"
                        transition={spring.snappy}
                        aria-hidden
                        className="absolute inset-0 rounded-full bg-brand-100"
                      />
                    ) : null}
                    <motion.span
                      className="relative"
                      animate={{ scale: isActive ? 1 : 0.94, y: isActive ? 0 : 0.5 }}
                      transition={spring.bouncy}
                    >
                      <Icon
                        className="h-[1.375rem] w-[1.375rem]"
                        aria-hidden
                        strokeWidth={isActive ? 2.3 : 1.8}
                      />
                    </motion.span>
                  </span>
                  <span className={cn(isActive && 'font-semibold')}>{tabLabel}</span>
                </>
              )}
            </NavLink>
          </li>
        ))}
      </ul>
    </nav>
  );
}
