// src/lib/cn.ts
import { clsx, type ClassValue } from 'clsx';
import { extendTailwindMerge } from 'tailwind-merge';

// Teach tailwind-merge the design-system tokens from tailwind.config.ts. Without this it treats custom font
// sizes (`text-subhead`) as text colours and drops e.g. `text-white` from the same class list.
const twMerge = extendTailwindMerge({
  extend: {
    classGroups: {
      'font-size': [
        {
          text: [
            'large-title',
            'title1',
            'title2',
            'title3',
            'headline',
            'body',
            'callout',
            'subhead',
            'footnote',
            'caption',
            'caption2',
          ],
        },
      ],
      shadow: [{ shadow: ['card', 'raised', 'overlay', 'button', 'focus-brand'] }],
      rounded: [{ rounded: ['control', 'card', 'sheet'] }],
    },
  },
});

/** Merge conditional class names and resolve conflicting Tailwind utilities (last one wins). */
export function cn(...inputs: ClassValue[]): string {
  return twMerge(clsx(inputs));
}
