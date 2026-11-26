// src/lib/platform.ts

/** True on iPhone/iPad/iPod, including iPadOS 13+ which reports a desktop Mac user agent. */
export function isIos(
  ua: string = navigator.userAgent,
  maxTouchPoints: number = navigator.maxTouchPoints,
): boolean {
  return /iPhone|iPad|iPod/i.test(ua) || (/Macintosh/.test(ua) && maxTouchPoints > 1);
}

/** Safari proper (not Chrome/Firefox/Edge for iOS, which can't install PWAs on older iOS). */
export function isIosSafari(ua: string = navigator.userAgent): boolean {
  return isIos(ua) && /Safari/i.test(ua) && !/CriOS|FxiOS|EdgiOS|OPiOS|GSA|YaBrowser/i.test(ua);
}

/** Running as an installed app (Home Screen / standalone window). */
export function isStandalone(): boolean {
  const nav = navigator as Navigator & { standalone?: boolean };
  if (nav.standalone === true) return true;
  return typeof window.matchMedia === 'function'
    ? window.matchMedia('(display-mode: standalone)').matches
    : false;
}
