---
name: light-ui-design-system
description: Jatin's house design language for every app - a calm, light-only, mobile-first UI that borrows Apple HIG typography/interaction feel and Material 3 tonal colour + motion tokens, laid out like Wanderlog (white page, hairline translucent bars, no borders, soft-shadow object cards, grey tiles, bottom sheets, purposeful spring motion). Ships drop-in React 18 + Tailwind 3 + motion/react tokens and primitives (Button, Card, CollapsibleSection, Tile, Sheet, SegmentedControl, ListRow, Toaster, Skeleton, EmptyState, AppHeader, BottomTabBar) plus a SwiftUI mapping. USE FOR new app UI, restyling a "vibe-coded"/generic UI, design tokens, Tailwind theme, component styling, motion/animation, mobile layout, design review, DESIGN.md. DO NOT USE FOR backend work, dark-mode-first or brand-heavy marketing sites that explicitly need a different look.
---

# Light UI design system (house style)

The look and feel proven in **RoadTrip Copilot** (`stark3998/roadtrip-copilot`), generalised so every new app starts
from it instead of from a blank Tailwind page. It should feel like a calm, glanceable native app that works
one-handed on a phone and scales up to a clean desktop layout.

**Read before building UI:** this file, then [`references/design-system.md`](references/design-system.md) (tokens,
components, motion; copy it into the new repo as `DESIGN.md`). For SwiftUI see
[`references/ios-swiftui.md`](references/ios-swiftui.md). Drop-in code is in [`assets/react/`](assets/react).

## The seven principles

1. **White page, quiet chrome.** Page is `bg-canvas` (#FFF). Nav and tab bars are translucent white
   (`.material-bar`, blur + saturate) with a single 0.5 px hairline that appears only when content scrolls under.
   No borders and no `ring-1` outlines on anything.
2. **Box only real objects.** A thing the user can act on (an order, a booking, a proposal, a place) is a `Card`:
   white, `rounded-card` (20 px), soft diffuse `shadow-card`, no border. **Sections are never boxed**: use
   `CollapsibleSection` (bold title3 + chevron + trailing "..." menu) separated by whitespace/hairlines. Grouped
   facts and summary numbers sit in grey `Tile`s (`bg-surface-muted`, no shadow).
3. **One accent.** System blue (`brand-*`, #0071E3) marks what is interactive or selected. Green/orange/red carry
   *meaning only* (status, risk, destructive). No gradients on content, no indigo/violet, no second brand colour.
4. **Hierarchy through type, not boxes.** iOS Dynamic Type scale (`text-large-title` ... `text-caption2`), secondary
   text `text-slate-500` (slate is remapped to Apple neutral greys). No uppercase eyebrow labels except tiny field
   captions ("CONFIRMATION #"). `tabular-nums` for times, money, distances, counters.
5. **One primary action per view/card.** Filled `primary` capsule for it; `tonal` / `plain` / `text` for the rest.
6. **Motion explains change.** Animate where things come from and go to: sheets, reorder, expand, tab switch,
   selection pills (`layoutId`). 150-400 ms, M3 emphasized/decelerate easing or critically damped springs; never
   bouncy for spectacle, never blocking input; `<MotionConfig reducedMotion="user">` + CSS reduced-motion rule.
7. **Thumb reach and 44 px targets.** Main actions sit low (sheet footers, bottom of cards); everything tappable is
   at least 44 x 44 (`min-h-touch`); works at **360 px** wide; safe-area insets respected (`pt-safe-top`,
   `pb-safe-bottom`).

## What makes a UI look "vibe-coded" (reject these)

| Smell | Do instead |
|---|---|
| Every section in a bordered card ("cardification"), cards inside cards | Unboxed `CollapsibleSection`; cards only for objects; tiles for grouped facts |
| `border`, `ring-1`, thick outlines, `shadow-lg` on everything | No borders; `shadow-card` on objects only; `shadow-overlay` only on sheets/menus |
| Gradient hero banners, gradient buttons, glassmorphism on content | White surfaces; translucency only on bars/sheets chrome |
| Uppercase tracking-wide eyebrow above every heading | Title3/headline weight does the job |
| Several accent colours, colour-coded everything | One blue accent; semantic colours only where they mean something |
| Spinners for page loads, blank screens | Shimmer `Skeleton`s that mirror the final layout |
| Modals for everything, centred on phones | Bottom `Sheet` on phones (drag to dismiss), centred dialog >= 640 px |
| `alert()` / inline red text for every error | Toast for transient outcomes; inline `LoadError` row with Retry (+countdown) where data would be |
| Bouncy/elastic animations, animating width/height/top | transform/opacity only; presets from `lib/motion.ts` |
| Dark-mode classes sprinkled in a light design | Light only (`color-scheme: light`); no `dark:` classes |
| Emoji as icons, mixed icon sets | `lucide-react` (stroke 1.8, 2.3 when active) or SF Symbols on iOS |
| "Something went wrong" / raw error text | Human sentence from the server's `detail`; say what to do next and how long to wait |
| Desktop-first tables that overflow on phones | List rows / cards on phones; tables only >= `md` |

## Bootstrapping a new app

1. Stack: React 18 + Vite 5 + TypeScript strict + Tailwind 3 + `motion` (motion/react) + `lucide-react` +
   `clsx` + `tailwind-merge` + `zustand` + `@tanstack/react-query` + `react-router-dom` 6.
   `npm i motion lucide-react clsx tailwind-merge zustand @tanstack/react-query react-router-dom`
2. Copy [`assets/react/`](assets/react) into the frontend root (it mirrors `src/`): `tailwind.config.ts`,
   `postcss.config.js`, `src/index.css`, `src/lib/{cn,motion,haptics,errors}.ts`, `src/hooks/*`,
   `src/store/{toast,chrome}.ts`, `src/api/client.ts`, `src/components/ui/*`, `src/components/layout/*`.
   Replace `APP_NAME` placeholders. Keep `cn.ts`'s tailwind-merge extension in sync with any new token.
3. In `App.tsx`: `<QueryClientProvider>` > `<MotionConfig reducedMotion="user">` > router + `<Toaster />`.
   Use `AppShell` (header + fade-through outlet + `BottomTabBar`) as the router layout; edit `layout/tabs.ts`
   (max 4 tabs + More on phones).
4. `index.html`: `viewport-fit=cover, interactive-widget=resizes-content`, `theme-color #FFFFFF`,
   `color-scheme light` (see the `installable-pwa` skill for the full head).
5. Copy [`references/design-system.md`](references/design-system.md) to the repo as `DESIGN.md` (or
   `docs/design-system.md`) and reference it from `.github/copilot-instructions.md`:
   *"UI follows DESIGN.md (light only, white page, hairline bars, soft-shadow object cards, no borders, no `dark:`
   classes). Use the primitives in `src/components/ui/` and motion presets in `src/lib/motion.ts`."*
6. Pages: `TabPage` > `PageHeader` (large title that collapses into the nav bar) > `CollapsibleSection`s with
   `Card`s/`Tile`s/`ListSection`s inside. Forms and create/edit flows open in a `Sheet` with a sticky footer
   holding Cancel (`plain`) + the primary action.

## Interaction patterns that make it feel native

- **Large title -> compact nav title**: `PageHeader` registers its title in `store/chrome.ts`; `AppHeader`
  cross-fades to it once the large title scrolls under the bar (IntersectionObserver, `rootMargin -64px`).
- **Tab bar**: M3 active-indicator pill that slides between tabs (`layoutId`, `spring.snappy`), icon scales.
- **Tab switch**: Material "fade through" (`pageVariants`, `AnimatePresence mode="wait"`), scroll to top on exit.
- **Lists**: staggered entrance on first render only (`listVariants` + `listItemVariants`); `layout` on items
  whose position changes (reorder with dnd-kit + `spring.smooth`); haptic on drop (`lib/haptics.ts`).
- **Sheets**: iOS bottom sheet (spring up, drag grabber/header down to dismiss: 110 px or 650 px/s), stacked
  sheets, focus trap + restore, Escape/backdrop close, body scroll lock, sticky footer padded for the home bar.
- **Preview -> Apply**: any change that matters (especially AI-proposed) is shown as a change card/diff first,
  then applied with one primary button; conflicts show a fresh preview, not an error.
- **Optimistic, but honest**: TanStack Query mutations; toasts for outcomes (success 4 s, errors 8 s, sticky with
  action for "Update available"/offline); never swap content under a user mid-edit.
- **Loading / empty / error** for every data view: skeleton mirroring the layout; `EmptyState` (tinted glyph
  circle, title3, one line, one action); error row with the server's sentence + `RetryButton` that counts down
  `retryAfter` and is hidden when retrying can't help.
- **Live data**: a tiny live dot in the header (live / polling / offline); new advisories get a brief highlight or
  a toast, never a full re-animation of the page.
- **Pressable**: `.pressable` (scale 0.97) on every custom tappable surface; buttons have it built in.
- **Desktop >= 1024 px**: white sidebar with hairline instead of the tab bar; content column max-w-3xl; optional
  persistent second pane (map/detail) - Wanderlog split.

## Voice and copy

Sentence case everywhere. Buttons are verbs ("Add stop", "Apply changes"). Errors are one or two complete sentences
a person can act on, including how long to wait; never exception names, ids or HTTP jargon. Empty states say what
will appear and offer the one action that makes it appear. Times/dates in the user's local zone, relative when near
("in 2 h", "Sat, Dec 20").

## Review checklist (run on every UI change)

- [ ] No `border`/`ring-1` on surfaces, no `dark:` classes, no gradients on content, no arbitrary colours
      (hex in className) except the semantic danger tones already in `styles.ts`.
- [ ] Sections unboxed; only objects are Cards; summary facts in Tiles; no nested cards.
- [ ] One primary button per view/card; others tonal/plain/text.
- [ ] Type uses the scale (`text-headline`, `text-subhead`, `text-footnote`...), not `text-sm/lg` mixes.
- [ ] Loading skeleton, empty state, error + retry all present.
- [ ] 360 px wide: no horizontal overflow, 44 px targets, primary action reachable by thumb, safe areas.
- [ ] Motion uses `lib/motion.ts` presets; transform/opacity only; reduced motion respected.
- [ ] Semantic roles + accessible names (`dialog`, `tablist`, `switch`, `menu`), `focusRing` on custom controls,
      body text contrast >= 4.5:1 (never `text-slate-400` body text on white).
- [ ] Screenshots at 390 x 844 and 1280 x 800 look calm: lots of white, few shadows, one accent.

## Verification

`npm run typecheck && npm run lint && npm test && npm run build`, then open the app at 390 x 844 (Playwright or
Chrome DevTools device mode) and 1280 x 800, tab through it, toggle OS "Reduce motion", and compare against the
checklist. For a full audit, hand off to the UI/UX Designer agent.
