import { ThemePalette } from '../theme/MusicTheme';
import { BackdropShades } from '../model/PlayerBackdrop';

// Pure colour maths for the player backdrop. Everything here is deterministic
// and side-effect free so it can run in the service-tests harness.

export class RgbColor {
  r: number = 0;
  g: number = 0;
  b: number = 0;

  constructor(r: number = 0, g: number = 0, b: number = 0) {
    this.r = r;
    this.g = g;
    this.b = b;
  }
}

export class HslColor {
  h: number = 0;
  s: number = 0;
  l: number = 0;

  constructor(h: number = 0, s: number = 0, l: number = 0) {
    this.h = h;
    this.s = s;
    this.l = l;
  }
}

const HUE_BUCKETS = 24;
const SAT_BUCKETS = 4;
const LIGHT_BUCKETS = 4;
const BUCKET_COUNT = HUE_BUCKETS * SAT_BUCKETS * LIGHT_BUCKETS;

export function clamp(value: number, min: number, max: number): number {
  if (!Number.isFinite(value)) { return min; }
  return Math.max(min, Math.min(max, value));
}

export function rgbToHsl(color: RgbColor): HslColor {
  const r = clamp(color.r, 0, 255) / 255;
  const g = clamp(color.g, 0, 255) / 255;
  const b = clamp(color.b, 0, 255) / 255;
  const max = Math.max(r, g, b);
  const min = Math.min(r, g, b);
  const delta = max - min;
  const l = (max + min) / 2;
  if (delta === 0) { return new HslColor(0, 0, l); }
  const s = delta / (1 - Math.abs(2 * l - 1));
  let h = 0;
  if (max === r) { h = 60 * (((g - b) / delta) % 6); }
  else if (max === g) { h = 60 * (((b - r) / delta) + 2); }
  else { h = 60 * (((r - g) / delta) + 4); }
  if (h < 0) { h += 360; }
  return new HslColor(h, s, l);
}

export function hslToRgb(color: HslColor): RgbColor {
  const h = ((color.h % 360) + 360) % 360;
  const s = clamp(color.s, 0, 1);
  const l = clamp(color.l, 0, 1);
  const c = (1 - Math.abs(2 * l - 1)) * s;
  const x = c * (1 - Math.abs(((h / 60) % 2) - 1));
  const m = l - c / 2;
  let r = 0;
  let g = 0;
  let b = 0;
  if (h < 60) { r = c; g = x; }
  else if (h < 120) { r = x; g = c; }
  else if (h < 180) { g = c; b = x; }
  else if (h < 240) { g = x; b = c; }
  else if (h < 300) { r = x; b = c; }
  else { r = c; b = x; }
  return new RgbColor(Math.round((r + m) * 255), Math.round((g + m) * 255), Math.round((b + m) * 255));
}

export function rgbToHex(color: RgbColor): string {
  const part = (value: number): string => Math.round(clamp(value, 0, 255)).toString(16).padStart(2, '0');
  return ('#' + part(color.r) + part(color.g) + part(color.b)).toUpperCase();
}

// Mixes two hex colours; ratio is the weight of `second` (0..1).
export function mixHex(first: string, second: string, ratio: number): string {
  const a = hexToRgb(first);
  const b = hexToRgb(second);
  if (!a || !b) { return first; }
  const t = clamp(ratio, 0, 1);
  return rgbToHex(new RgbColor(
    a.r + (b.r - a.r) * t,
    a.g + (b.g - a.g) * t,
    a.b + (b.b - a.b) * t));
}

// Returns #AARRGGBB. Used for translucent bars/cards that must keep the tuned
// semantic colour of the current palette.
export function withAlpha(hex: string, alpha: number): string {
  const color = hexToRgb(hex);
  if (!color) { return hex; }
  const byte = Math.round(clamp(alpha, 0, 1) * 255).toString(16).padStart(2, '0').toUpperCase();
  return '#' + byte + rgbToHex(color).substring(1);
}

export function hexToRgb(hex: string): RgbColor | undefined {
  if (!hex || typeof hex !== 'string') { return undefined; }
  const value = hex.trim();
  if (/^#[0-9a-fA-F]{6}$/.test(value)) {
    return new RgbColor(parseInt(value.substring(1, 3), 16), parseInt(value.substring(3, 5), 16), parseInt(value.substring(5, 7), 16));
  }
  if (/^#[0-9a-fA-F]{8}$/.test(value)) {
    return new RgbColor(parseInt(value.substring(1, 3), 16), parseInt(value.substring(3, 5), 16), parseInt(value.substring(5, 7), 16));
  }
  return undefined;
}

function channelLuminance(value: number): number {
  const c = clamp(value, 0, 255) / 255;
  return c <= 0.03928 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4);
}

export function relativeLuminance(color: RgbColor): number {
  return 0.2126 * channelLuminance(color.r) + 0.7152 * channelLuminance(color.g) + 0.0722 * channelLuminance(color.b);
}

export function contrastRatio(a: RgbColor, b: RgbColor): number {
  const first = relativeLuminance(a);
  const second = relativeLuminance(b);
  const lighter = Math.max(first, second);
  const darker = Math.min(first, second);
  return (lighter + 0.05) / (darker + 0.05);
}

// Near-black and near-white pixels are usually borders, text or matting around
// the artwork. They still count, but with a lower weight so a large white frame
// does not become the album colour.
function pixelWeight(lightness: number): number {
  if (lightness < 0.05 || lightness > 0.97) { return 1; }
  if (lightness < 0.10 || lightness > 0.92) { return 2; }
  return 4;
}

// Quantises the image into hue/saturation/lightness buckets and returns the
// average RGB of the heaviest bucket. This is not a centre sample and not a
// global average, so a small bright logo does not win over the main field.
export function representativeColor(data: Uint8Array, order: string = 'rgba'): RgbColor | undefined {
  if (!data || data.length < 4) { return undefined; }
  const pixels = Math.floor(data.length / 4);
  const weights = new Array<number>(BUCKET_COUNT);
  const reds = new Array<number>(BUCKET_COUNT);
  const greens = new Array<number>(BUCKET_COUNT);
  const blues = new Array<number>(BUCKET_COUNT);
  for (let i = 0; i < BUCKET_COUNT; i++) { weights[i] = 0; reds[i] = 0; greens[i] = 0; blues[i] = 0; }
  const bgra = order === 'bgra';
  let total = 0;
  for (let p = 0; p < pixels; p++) {
    const base = p * 4;
    const alpha = data[base + 3];
    if (alpha < 128) { continue; }
    const r = data[base + (bgra ? 2 : 0)];
    const g = data[base + 1];
    const b = data[base + (bgra ? 0 : 2)];
    const hsl = rgbToHsl(new RgbColor(r, g, b));
    const weight = pixelWeight(hsl.l);
    const hueBin = Math.min(HUE_BUCKETS - 1, Math.floor(hsl.h / (360 / HUE_BUCKETS)));
    const satBin = Math.min(SAT_BUCKETS - 1, Math.floor(hsl.s * SAT_BUCKETS));
    const lightBin = Math.min(LIGHT_BUCKETS - 1, Math.floor(hsl.l * LIGHT_BUCKETS));
    const bucket = (hueBin * SAT_BUCKETS + satBin) * LIGHT_BUCKETS + lightBin;
    weights[bucket] += weight;
    reds[bucket] += r * weight;
    greens[bucket] += g * weight;
    blues[bucket] += b * weight;
    total += weight;
  }
  if (total <= 0) { return undefined; }
  let best = -1;
  let bestWeight = 0;
  for (let i = 0; i < BUCKET_COUNT; i++) {
    if (weights[i] > bestWeight) { bestWeight = weights[i]; best = i; }
  }
  if (best < 0 || bestWeight <= 0) { return undefined; }
  const color = new RgbColor(Math.round(reds[best] / bestWeight), Math.round(greens[best] / bestWeight), Math.round(blues[best] / bestWeight));
  const hsl = rgbToHsl(color);
  // A grey / black / white cover keeps a neutral result instead of acquiring a
  // random hue from rounding noise.
  if (hsl.s < 0.06) {
    const grey = Math.round(hsl.l * 255);
    return new RgbColor(grey, grey, grey);
  }
  return color;
}

function hslHex(hue: number, saturation: number, lightness: number): string {
  return rgbToHex(hslToRgb(new HslColor(hue, saturation, lightness)));
}

// Dark mode: muted colour at the top fading to near-black. Light mode: a very
// pale tint at the top fading to near-white. The same seed produces both, so
// switching day/night never needs another image download.
export function shadesFor(seed: RgbColor, day: boolean): BackdropShades {
  const hsl = rgbToHsl(seed);
  const grey = hsl.s < 0.05;
  const hue = grey ? 215 : hsl.h;
  if (day) {
    // Day mode keeps dark text but uses a clearly coloured page, not a pale
    // near-white tint.
    const saturation = grey ? 0 : clamp(hsl.s * 1.10, 0.26, 0.58);
    return new BackdropShades(
      hslHex(hue, saturation, 0.76),
      hslHex(hue, saturation * 0.76, 0.84),
      hslHex(hue, saturation * 0.54, 0.91));
  }
  // Keep the album hue visible across the whole page instead of fading to pure
  // black halfway down. Grey covers stay fully neutral to match the monochrome
  // brand instead of picking up a leftover blue cast.
  const saturation = grey ? 0 : clamp(hsl.s * 1.10, 0.16, 0.55);
  return new BackdropShades(
    hslHex(hue, saturation, 0.22),
    hslHex(hue, saturation * 0.80, 0.16),
    hslHex(hue, saturation * 0.62, 0.105));
}

export function neutralShades(background: string): BackdropShades {
  const color = hexToRgb(background);
  const value = color ? rgbToHex(color) : '#000000';
  return new BackdropShades(value, value, value);
}

// Lightens (dark theme) or darkens (light theme) the foreground until it meets
// the requested contrast ratio against the worst gradient stop. Falls back to
// pure white / black only when the hue cannot reach the target.
export function ensureReadable(foreground: string, background: RgbColor, day: boolean, minRatio: number): string {
  const start = hexToRgb(foreground);
  if (!start) { return day ? '#000000' : '#FFFFFF'; }
  if (contrastRatio(start, background) >= minRatio) { return rgbToHex(start); }
  const hsl = rgbToHsl(start);
  const step = day ? -0.04 : 0.04;
  for (let i = 1; i <= 24; i++) {
    const lightness = hsl.l + step * i;
    if (lightness < 0 || lightness > 1) { break; }
    const candidate = hslToRgb(new HslColor(hsl.h, hsl.s, lightness));
    if (contrastRatio(candidate, background) >= minRatio) { return rgbToHex(candidate); }
  }
  return day ? '#000000' : '#FFFFFF';
}

export function clonePalette(base: ThemePalette): ThemePalette {
  const palette = new ThemePalette();
  palette.background = base.background;
  palette.surface = base.surface;
  palette.surfaceInput = base.surfaceInput;
  palette.surfaceRaised = base.surfaceRaised;
  palette.surfaceAccent = base.surfaceAccent;
  palette.selectedSurface = base.selectedSurface;
  palette.textPrimary = base.textPrimary;
  palette.textSecondary = base.textSecondary;
  palette.textTertiary = base.textTertiary;
  palette.textMuted = base.textMuted;
  palette.placeholder = base.placeholder;
  palette.divider = base.divider;
  palette.primary = base.primary;
  palette.gradientStart = base.gradientStart;
  palette.gradientMiddle = base.gradientMiddle;
  palette.gradientEnd = base.gradientEnd;
  palette.onPrimary = base.onPrimary;
  palette.onGradient = base.onGradient;
  palette.accent = base.accent;
  palette.tintAccent = base.tintAccent;
  palette.progressTrack = base.progressTrack;
  palette.warning = base.warning;
  palette.danger = base.danger;
  palette.dangerSurface = base.dangerSurface;
  palette.navUnselected = base.navUnselected;
  palette.heroScrimTop = base.heroScrimTop;
  palette.heroScrimMid = base.heroScrimMid;
  palette.glassSurface = base.glassSurface;
  palette.glassInput = base.glassInput;
  palette.glassRaised = base.glassRaised;
  palette.glassSelected = base.glassSelected;
  palette.bufferTrack = base.bufferTrack;
  palette.tinted = base.tinted;
  return palette;
}

// The artwork hue as a readable foreground colour: light in night mode, dark in
// day mode, both contrast-checked against the strongest gradient stop. A neutral
// (grey/black/white) artwork keeps the monochrome accent, so a colourless cover
// cannot dilute the theme.
export function tintAccentFor(shades: BackdropShades, base: ThemePalette, day: boolean): string {
  const seed = hexToRgb(shades.top);
  if (!seed) { return base.tintAccent; }
  const hsl = rgbToHsl(seed);
  if (hsl.s < 0.05) { return base.tintAccent; }
  const saturation = clamp(hsl.s * 1.15, 0.30, 0.70);
  const candidate = hslHex(hsl.h, saturation, day ? 0.42 : 0.55);
  return ensureReadable(candidate, seed, day, 4.8);
}

// Player-page semantic colours. Derived from the normal palette and the actual
// gradient, never written back into AppStorage('palette'), so library / mine /
// settings keep their original theme.
export function playbackPalette(base: ThemePalette, shades: BackdropShades, day: boolean): ThemePalette {
  const palette = clonePalette(base);
  const worst = hexToRgb(shades.top) || hexToRgb(base.background) || new RgbColor(0, 0, 0);
  palette.background = shades.bottom;
  palette.textPrimary = ensureReadable(base.textPrimary, worst, day, 7.0);
  palette.textSecondary = ensureReadable(base.textSecondary, worst, day, 6.0);
  palette.textTertiary = ensureReadable(base.textTertiary, worst, day, 4.8);
  palette.textMuted = ensureReadable(base.textMuted, worst, day, 4.6);
  palette.placeholder = ensureReadable(base.placeholder, worst, day, 4.5);
  palette.accent = ensureReadable(base.accent, worst, day, 4.8);
  palette.tintAccent = tintAccentFor(shades, base, day);
  palette.navUnselected = palette.textSecondary;
  palette.progressTrack = day ? '#33000000' : '#40FFFFFF';
  palette.divider = day ? '#22000000' : '#26FFFFFF';
  palette.bufferTrack = withAlpha(palette.textSecondary, day ? 0.32 : 0.40);
  return palette;
}

// Deeper, more saturated stop of the album hue used by buttons, checkboxes and
// selected chips. White labels are mandatory here, so the lightness is lowered
// until white meets the contrast target; very light covers (yellow, white) end
// up as a dark version of their own hue instead of an unreadable bright one.
function actionShade(hue: number, saturation: number, lightness: number): string {
  let value = lightness;
  const white = new RgbColor(255, 255, 255);
  for (let i = 0; i < 16; i++) {
    const candidate = hslHex(hue, saturation, value);
    const rgb = hexToRgb(candidate);
    if (rgb && contrastRatio(white, rgb) >= 4.5) { return candidate; }
    value = Math.max(0.12, value - 0.02);
  }
  return hslHex(hue, saturation, 0.16);
}

// Prominent controls follow the cover as well, but as a stronger version of the
// tint so they stay distinguishable from the cards and search fields.
function applyActionColors(palette: ThemePalette, base: ThemePalette, top: string, day: boolean): void {
  const seed = hexToRgb(top) || hexToRgb(base.background) || new RgbColor(0, 0, 0);
  const hsl = rgbToHsl(seed);
  const grey = hsl.s < 0.05;
  const hue = grey ? 215 : hsl.h;
  const saturation = grey ? 0
    : clamp(hsl.s * 1.15, day ? 0.30 : 0.22, day ? 0.66 : 0.58);
  palette.primary = actionShade(hue, saturation, day ? 0.42 : 0.34);
  palette.gradientStart = actionShade(hue, saturation, day ? 0.48 : 0.36);
  palette.gradientMiddle = actionShade(hue, saturation * 0.95, day ? 0.43 : 0.30);
  palette.gradientEnd = actionShade(hue, saturation * 0.90, day ? 0.38 : 0.26);
  const primary = hexToRgb(palette.primary) || seed;
  palette.onPrimary = ensureReadable('#FFFFFF', primary, day, 4.5);
  // Gradient buttons use the same white label as the flat action colour: both
  // stops are already dark enough for it, so the two stay consistent.
  const gradient = hexToRgb(palette.gradientStart) || seed;
  palette.onGradient = ensureReadable('#FFFFFF', gradient, day, 4.5);
}

// Runtime palette for the whole app: the same album tint as the player page,
// flattened to one colour so library / mine / settings / sheets share it. The
// player page still paints the full gradient, this is the page background.
export function appPalette(base: ThemePalette, shades: BackdropShades, day: boolean): ThemePalette {
  const palette = playbackPalette(base, shades, day);
  palette.background = shades.top;
  // Cards/inputs use a lighter (day) or slightly lifted (night) version of the
  // same album tint, so they belong to the backdrop instead of looking white.
  palette.glassSurface = mixHex(shades.top, '#FFFFFF', day ? 0.58 : 0.10);
  palette.glassInput = mixHex(shades.top, '#FFFFFF', day ? 0.72 : 0.06);
  palette.glassRaised = mixHex(shades.top, '#FFFFFF', day ? 0.46 : 0.16);
  palette.glassSelected = mixHex(shades.top, '#FFFFFF', day ? 0.32 : 0.22);
  // The ordinary surfaces are repainted too, so search fields, sheets and
  // secondary-page buttons follow the cover like the My-page cards. Each level
  // keeps a different lift so input / card / raised stay distinguishable.
  palette.surface = palette.glassSurface;
  palette.surfaceInput = palette.glassInput;
  palette.surfaceRaised = palette.glassRaised;
  palette.surfaceAccent = mixHex(shades.top, '#FFFFFF', day ? 0.50 : 0.14);
  palette.selectedSurface = palette.glassSelected;
  applyActionColors(palette, base, shades.top, day);
  // Night cards are lighter than the page, so muted/secondary text, the accent
  // and placeholders must also stay readable on the lightest tinted surface.
  if (!day) {
    const card = hexToRgb(palette.glassSelected);
    if (card) {
      palette.textSecondary = ensureReadable(palette.textSecondary, card, false, 6.0);
      palette.textTertiary = ensureReadable(palette.textTertiary, card, false, 5.0);
      palette.textMuted = ensureReadable(palette.textMuted, card, false, 4.5);
      palette.placeholder = ensureReadable(palette.placeholder, card, false, 4.5);
      palette.accent = ensureReadable(palette.accent, card, false, 4.8);
      // Icon-grade contrast only: a stronger target would wash a vivid artwork
      // accent out to white and lose its hue.
      palette.tintAccent = ensureReadable(palette.tintAccent, card, false, 3.0);
    }
    const raised = hexToRgb(palette.glassRaised);
    if (raised) {
      palette.accent = ensureReadable(palette.accent, raised, false, 4.8);
      palette.tintAccent = ensureReadable(palette.tintAccent, raised, false, 3.0);
    }
  } else {
    const raised = hexToRgb(palette.glassRaised);
    if (raised) {
      palette.accent = ensureReadable(palette.accent, raised, true, 4.8);
      palette.tintAccent = ensureReadable(palette.tintAccent, raised, true, 3.0);
    }
  }
  palette.tinted = true;
  return palette;
}

// Reuses the authenticated URL built by NavidromeClient; only the artwork size
// changes. Non-HTTP sources (local demo covers) have no colour to extract.
export function smallCoverUrl(url: string, size: number): string {
  if (!url || typeof url !== 'string' || !/^https?:\/\//i.test(url)) { return ''; }
  const safe = Math.max(32, Math.min(256, Math.round(size)));
  if (/[?&]size=\d+/.test(url)) { return url.replace(/([?&])size=\d+/, `$1size=${safe}`); }
  return url + (url.indexOf('?') >= 0 ? '&' : '?') + 'size=' + safe;
}

// Account scoped identity. coverArtId is the most stable, then albumId, then the
// track id. The URL itself is never part of the key, so a size/param change does
// not invalidate a known colour, and two accounts can never share a cache entry.
export function coverIdentity(scope: string, coverUrl: string, coverArtId?: string,
  albumId?: string, trackId?: string): string {
  if (!scope || !smallCoverUrl(coverUrl, 96)) { return ''; }
  let identity = '';
  if (coverArtId && coverArtId.length > 0) { identity = 'cover:' + coverArtId; }
  else if (albumId && albumId.length > 0) { identity = 'album:' + albumId; }
  else if (trackId && trackId.length > 0) { identity = 'track:' + trackId; }
  return identity ? scope + '|' + identity : '';
}
