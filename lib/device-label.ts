/** A short human label for a browser, so a student and teacher can tell two devices apart. No fingerprinting: just the user-agent text. */
export function deviceLabel(ua: string | null | undefined): string {
  const s = ua ?? "";
  const os = /Android/i.test(s) ? "Android" : /iPhone|iPad|iPod/i.test(s) ? "iPhone/iPad" : /Windows/i.test(s) ? "Windows" : /Mac OS X|Macintosh/i.test(s) ? "Mac" : /CrOS/i.test(s) ? "Chromebook" : /Linux/i.test(s) ? "Linux" : "Unknown device";
  const br = /Edg\//.test(s) ? "Edge" : /OPR\/|Opera/.test(s) ? "Opera" : /SamsungBrowser/.test(s) ? "Samsung Internet" : /Firefox|FxiOS/.test(s) ? "Firefox" : /Chrome|CriOS/.test(s) ? "Chrome" : /Safari/.test(s) ? "Safari" : "browser";
  return `${br} on ${os}`;
}
