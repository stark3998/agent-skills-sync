# Design system (house style)

> Copy this file into a new repo as `DESIGN.md` (or `docs/design-system.md`). Origin: RoadTrip Copilot.
> Paths below are relative to the frontend root.

Light-only UI that borrows **Apple HIG** typography and interaction feel and **Material 3** tonal colour roles
and motion tokens, laid out like **Wanderlog**: a clean white page, light hairline nav bars, no borders, and soft
diffuse shadows only on the few objects that float. It's meant to be a calm, glanceable app you can use
one-handed on the move. Anti-patterns follow the garden-skills `web-design-engineer` failure catalogue
(no "cardification", no uppercase eyebrows on every heading, no gradient heroes, no bouncy motion for spectacle).

Tokens live in `tailwind.config.ts` and
`src/index.css`; motion presets in
`src/lib/motion.ts`; primitives in
`src/components/ui/`.

## Principles

1. **White page, quiet chrome.** The page is white (`bg-canvas` = #FFF). Nav/tab bars are translucent white
   (`.material-bar`) with a single hairline. There are no borders or `ring-1` outlines anywhere.
2. **Box only real objects.** An order, a booking, a place or a proposal is a `Card` (white with a soft diffuse
   `shadow-card`, no border). Sections themselves are **not** boxed: use `CollapsibleSection` (bold title,
   chevron, trailing "..." menu) separated by whitespace/hairlines. Grouped facts/summary numbers sit in grey
   `Tile`s (`bg-surface-muted`, no shadow), like Wanderlog's "Reservations" and "Budgeting" tiles.
3. **One accent.** System blue (`brand-*`) marks what's interactive or selected. Green/orange/red only carry
   *meaning* (risk, status, destructive). No gradients (a hero header is a white card, not a gradient).
4. **Hierarchy through type, not boxes.** Use the type scale below; secondary text is `text-slate-500`; no
   uppercase eyebrow labels except tiny field captions (e.g. "CONFIRMATION #").
5. **One primary action per view/card.** Filled `primary` button for it; `tonal`/`plain`/`text` for the rest.
6. **Motion explains change.** Animate where things come from and go to (sheets, reorder, expand, tab switch).
   Keep it short (150-400 ms), expo-out / critically-damped springs, never bouncy, never blocking input.
7. **Thumb reach and 44 px targets.** Main actions sit low in cards / sheets; every tappable thing is at least 44 px.

## Colour

| Token | Use |
|---|---|
| `bg-canvas` (#FFFFFF) | Page background |
| `bg-white` + `shadow-card` | Object cards (order, booking, place, proposal) - no border |
| `bg-surface-muted` (#F5F5F7) | `Tile`s: grouped facts, summary numbers, secondary panels - no shadow |
| `bg-fill` / `bg-fill-strong` | Neutral fills: inputs, plain buttons, segmented track, chips |
| `text-label` | Primary text |
| `text-slate-500` / `text-slate-600` | Secondary text / emphasised secondary |
| `text-slate-400` | Placeholders, disabled glyphs only (not body text) |
| `border-separator` | Hairlines (`border-t border-separator`) |
| `brand-600` | Filled buttons, selected states, links on fills |
| `brand-700` | Accent text on white (`text` buttons, active tab) |
| `brand-50` / `brand-100` | Tonal accent backgrounds |
| `risk-low*`, `risk-moderate*`, `risk-high*` | `-bg` tinted pill background, base = text, `-solid` = dots/fills |

`slate-*` has been remapped to Apple's neutral greys, so existing `slate` classes are already neutral.
**Do not use** `amber-*` as an accent, `indigo`, `violet`, gradients on content cards, `ring-1` card outlines or
dark-mode (`dark:`) classes.

Status tones live in one module (e.g. `src/lib/tone.ts`: `statusTone`, `severityTone`) and
`components/ui/Badge.tsx`. Map/chart hexes: green `#28A745`, orange `#F08C00`, red `#E5322B`, accent `#0071E3`.

## Typography (iOS Dynamic Type sizes)

| Class | Size | Use |
|---|---|---|
| `text-large-title` | 34 | Page title (`PageHeader`) |
| `text-title1` / `title2` | 28 / 22 | Hero numbers, key headline in a hero card |
| `text-title3` | 20 | Sheet titles, empty states |
| `text-headline` | 17 semibold | Card titles, list row titles that need weight |
| `text-callout` | 16 | Body copy, inputs, list rows |
| `text-subhead` | 15 | Default body / button text |
| `text-footnote` | 13 | Secondary lines, metadata |
| `text-caption` / `caption2` | 12 / 11 | Badges, tab labels, timestamps |

Use `tabular-nums` for times, distances and counters.

## Layout

- Page: `TabPage` (max-w-3xl, 16 px gutters) starting with `PageHeader` (large title that collapses into the
  nav bar). Then unboxed `CollapsibleSection`s separated by hairlines; object `Card`s and grey `Tile`s inside.
- Card padding 16 px (`p-4`), radius `rounded-card` (20 px). Tiles `rounded-2xl bg-surface-muted`.
- Settings-style screens use `ListSection` + `ListRow` (inset grouped lists with solid `IconTile`s).
- Desktop >= 1024 px: white sidebar with hairline, content + an optional persistent pane (map/detail) (Wanderlog split).

## Components (`components/ui`)

| Component | Notes |
|---|---|
| `Button` / `buttonClasses(variant, size)` | Capsule buttons. Variants: `primary`, `tonal`, `outline`, `plain`, `ghost`, `text`, `danger`, `danger-tonal`. Sizes `sm`, `md`, `lg`, `icon`, `icon-sm`. Press scale built in. |
| `Card`, `CardHeader` | Object card (soft shadow, no border). `CardHeader icon iconTone="orange"` gives a tinted icon tile. |
| `CollapsibleSection`, `Tile` (`Section.tsx`) | Unboxed section with chevron + trailing actions (animated height); grey summary tile. |
| `IconTile` | Rounded-square glyph; `variant="solid"` (Settings style) or `tinted`. Tones: blue, green, orange, red, purple, teal, indigo, pink, gray, yellow. |
| `Badge` | Tinted pill: neutral, blue, green, orange, red, purple. |
| `SegmentedControl` | iOS segmented control with sliding thumb; `mode="tablist"` for view switching. |
| `ListSection`, `ListRow` | Inset grouped list; rows can be links/buttons with chevrons, `detail`, `destructive`. |
| `Sheet` | Bottom sheet on phones (spring, drag-down to dismiss), centred dialog >= 640 px. Footer is sticky. |
| `KebabMenu` (`Menu.tsx`) | "..." button + context-menu popover (scale-in from anchor). |
| `Switch` | iOS switch (green). |
| `Skeleton`, `SkeletonCard` | Shimmer placeholders; mirror the final layout. |
| `EmptyState` | Tinted glyph circle, title3, one line of help, one action. |
| `Toaster` / `toast()` | Inverse-surface snackbar, swipe sideways to dismiss. |
| `fieldClasses`, `labelClasses` (`styles.ts`) | Filled grey inputs that turn white with a blue ring on focus. |

## Motion

All JS animation uses `motion/react` with presets from `lib/motion.ts`; `<MotionConfig reducedMotion="user">`
(`App.tsx`) and a global CSS rule honour "Reduce motion".

| Preset | Use |
|---|---|
| `pageVariants` | Tab switch "fade through" (`AppShell`) |
| `listVariants` + `listItemVariants` | Staggered entrance of cards/rows on first render (`initial="initial" animate="animate"`) |
| `popoverVariants` | Menus/popovers |
| `spring.snappy` | Indicators, toggles, chips, `layoutId` selection pills |
| `spring.smooth` | Layout changes, expanding cards, reordering |
| `spring.sheet` | Sheets/dialogs |
| `spring.bouncy` | Count badges, success checkmarks (critically damped, no cartoon overshoot) |
| CSS `pressable` | Tap feedback (scale 0.97) on any custom tappable surface |
| CSS `animate-fade-up`, `animate-scale-in`, `animate-pop` | Cheap one-off entrances without JS |

Guidelines: animate `transform`/`opacity` only; expanding sections use `AnimatePresence` with
`initial={{height:0, opacity:0}} animate={{height:'auto', opacity:1}}`; use `layout` on list items whose position
changes; give live data (status changes, new alerts) a brief highlight rather than re-animating whole pages.
`lib/haptics.ts` adds Android vibration for drag/drop and apply success.

## Accessibility

- Contrast: body text >= 4.5:1 (`text-label`, `text-slate-500/600` on white all pass); don't put `slate-400` text on white.
- Focus: `focusRing` from `styles.ts` on every custom control; `:focus-visible` fallback is global.
- Keep semantic roles (`dialog`, `menu`, `tablist`, `switch`) and accessible names; tests rely on them.

## Layout shell (`components/layout`)

| Component | Notes |
|---|---|
| `AppShell` | Router layout: skip link, `AppHeader`, fade-through outlet with skeleton fallback, `BottomTabBar`; main column padded for tab bar + home indicator. |
| `AppHeader` | Sticky `.material-bar`, hairline only when scrolled, cross-fades to the page's compact title (`store/chrome.ts`). |
| `BottomTabBar` | Phones only (`lg:hidden`); `layoutId` indicator pill; max 4 tabs + More (`tabs.ts`). |

## Data states

Every data view handles **loading** (skeleton mirroring the layout), **empty** (`EmptyState`), **error** (server's
`detail` sentence + `RetryButton` with `retryAfter` countdown; no retry when it can't help) and **offline** (last
saved data + a slim notice). Errors come from the typed `ApiError` in `src/api/client.ts`; helpers in `src/lib/errors.ts`.
