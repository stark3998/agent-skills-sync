// tailwind.config.ts
// Design system: Apple HIG surfaces/typography + Material 3 tonal colour & motion. Light theme only.
// See DESIGN.md.
import type { Config } from 'tailwindcss';

const SYSTEM_SANS = [
  '-apple-system',
  'BlinkMacSystemFont',
  '"SF Pro Text"',
  '"SF Pro Display"',
  '"Segoe UI Variable Text"',
  '"Segoe UI"',
  'Roboto',
  '"Helvetica Neue"',
  'Inter',
  'Arial',
  'sans-serif',
  '"Apple Color Emoji"',
  '"Segoe UI Emoji"',
];

export default {
  content: ['./index.html', './src/**/*.{ts,tsx}'],
  // Light only: no element ever gets the dark class.
  darkMode: 'class',
  theme: {
    extend: {
      fontFamily: {
        sans: SYSTEM_SANS,
        display: ['"SF Pro Display"', ...SYSTEM_SANS],
        mono: ['"SF Mono"', 'ui-monospace', 'Menlo', 'Consolas', 'monospace'],
      },
      // iOS Dynamic Type scale (default size), tuned slightly for the web.
      fontSize: {
        'large-title': [
          '2.125rem',
          { lineHeight: '2.5rem', letterSpacing: '-0.022em', fontWeight: '700' },
        ],
        title1: [
          '1.75rem',
          { lineHeight: '2.125rem', letterSpacing: '-0.02em', fontWeight: '700' },
        ],
        title2: [
          '1.375rem',
          { lineHeight: '1.75rem', letterSpacing: '-0.016em', fontWeight: '700' },
        ],
        title3: [
          '1.25rem',
          { lineHeight: '1.5625rem', letterSpacing: '-0.012em', fontWeight: '600' },
        ],
        headline: [
          '1.0625rem',
          { lineHeight: '1.375rem', letterSpacing: '-0.01em', fontWeight: '600' },
        ],
        body: ['1.0625rem', { lineHeight: '1.375rem', letterSpacing: '-0.01em' }],
        callout: ['1rem', { lineHeight: '1.3125rem', letterSpacing: '-0.008em' }],
        subhead: ['0.9375rem', { lineHeight: '1.25rem', letterSpacing: '-0.006em' }],
        footnote: ['0.8125rem', { lineHeight: '1.125rem', letterSpacing: '-0.002em' }],
        caption: ['0.75rem', { lineHeight: '1rem' }],
        caption2: ['0.6875rem', { lineHeight: '0.8125rem', letterSpacing: '0.01em' }],
      },
      colors: {
        // Neutral greys (Apple system greys), replacing Tailwind's blue-tinted slate everywhere.
        slate: {
          50: '#F9F9FB',
          100: '#F2F2F7',
          200: '#E5E5EA',
          300: '#D1D1D6',
          400: '#A1A1A6',
          500: '#76767C',
          600: '#636366',
          700: '#48484A',
          800: '#2C2C2E',
          900: '#1C1C1E',
          950: '#0C0C0D',
        },
        // Primary accent: system blue tonal palette (600 = filled buttons, 700 = text/links).
        brand: {
          50: '#F0F6FF',
          100: '#E0EDFF',
          200: '#C2DBFF',
          300: '#94C0FF',
          400: '#5C9EFA',
          500: '#2A84F2',
          600: '#0071E3',
          700: '#005CC2',
          800: '#004C9E',
          900: '#003B7A',
          950: '#002550',
        },
        canvas: '#FFFFFF',
        surface: {
          DEFAULT: '#FFFFFF',
          muted: '#F5F5F7',
          sunken: '#EFEFF4',
        },
        label: {
          DEFAULT: '#1C1C1E',
          secondary: '#636366',
          tertiary: '#76767C',
        },
        separator: 'rgb(60 60 67 / 0.13)',
        fill: {
          DEFAULT: 'rgb(118 118 128 / 0.12)',
          strong: 'rgb(118 118 128 / 0.2)',
        },
        risk: {
          low: '#248A3D',
          'low-solid': '#34C759',
          'low-bg': '#E9F8EE',
          moderate: '#B25000',
          'moderate-solid': '#FF9500',
          'moderate-bg': '#FFF3E0',
          high: '#C4161C',
          'high-solid': '#FF3B30',
          'high-bg': '#FFECEB',
        },
      },
      borderRadius: {
        control: '0.75rem',
        card: '1.25rem',
        sheet: '1.75rem',
      },
      spacing: {
        'safe-top': 'env(safe-area-inset-top)',
        'safe-bottom': 'env(safe-area-inset-bottom)',
        'safe-left': 'env(safe-area-inset-left)',
        'safe-right': 'env(safe-area-inset-right)',
      },
      minHeight: { touch: '44px' },
      minWidth: { touch: '44px' },
      boxShadow: {
        card: '0 1px 2px rgb(16 24 40 / 0.04), 0 4px 18px -2px rgb(16 24 40 / 0.08)',
        raised: '0 2px 6px rgb(16 24 40 / 0.06), 0 12px 32px -6px rgb(16 24 40 / 0.14)',
        overlay:
          '0 0 0 0.5px rgb(0 0 0 / 0.06), 0 8px 20px rgb(0 0 0 / 0.08), 0 32px 64px -16px rgb(0 0 0 / 0.24)',
        button: '0 1px 2px rgb(0 0 0 / 0.08), inset 0 0.5px 0 rgb(255 255 255 / 0.2)',
        'focus-brand': '0 0 0 4px rgb(0 113 227 / 0.22)',
      },
      transitionTimingFunction: {
        // Material 3 motion tokens + the iOS sheet curve.
        emphasized: 'cubic-bezier(0.2, 0, 0, 1)',
        decelerate: 'cubic-bezier(0.05, 0.7, 0.1, 1)',
        accelerate: 'cubic-bezier(0.3, 0, 0.8, 0.15)',
        ios: 'cubic-bezier(0.32, 0.72, 0, 1)',
      },
      transitionDuration: {
        short: '150ms',
        medium: '250ms',
        long: '400ms',
      },
      keyframes: {
        'fade-up': {
          from: { opacity: '0', transform: 'translateY(8px)' },
          to: { opacity: '1', transform: 'translateY(0)' },
        },
        'fade-in': { from: { opacity: '0' }, to: { opacity: '1' } },
        'scale-in': {
          from: { opacity: '0', transform: 'scale(0.96)' },
          to: { opacity: '1', transform: 'scale(1)' },
        },
        pop: {
          '0%': { transform: 'scale(0.6)', opacity: '0' },
          '60%': { transform: 'scale(1.12)', opacity: '1' },
          '100%': { transform: 'scale(1)' },
        },
        shimmer: {
          from: { backgroundPosition: '200% 0' },
          to: { backgroundPosition: '-200% 0' },
        },
        'live-ping': {
          '75%, 100%': { transform: 'scale(2.2)', opacity: '0' },
        },
        'toast-in': {
          from: { opacity: '0', transform: 'translateY(12px) scale(0.98)' },
          to: { opacity: '1', transform: 'translateY(0) scale(1)' },
        },
      },
      animation: {
        'fade-up': 'fade-up 360ms cubic-bezier(0.05, 0.7, 0.1, 1) both',
        'fade-in': 'fade-in 250ms cubic-bezier(0.2, 0, 0, 1) both',
        'scale-in': 'scale-in 250ms cubic-bezier(0.05, 0.7, 0.1, 1) both',
        pop: 'pop 360ms cubic-bezier(0.2, 0, 0, 1) both',
        shimmer: 'shimmer 1.6s linear infinite',
        'live-ping': 'live-ping 1.8s cubic-bezier(0, 0, 0.2, 1) infinite',
        'toast-in': 'toast-in 250ms cubic-bezier(0.05, 0.7, 0.1, 1)',
      },
    },
  },
  plugins: [],
} satisfies Config;
