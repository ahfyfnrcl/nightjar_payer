// Semantic color palette. The active instance is kept in AppStorage under
// 'palette'. Switching day/night replaces that object, so every component that
// observes it (via @StorageProp) re-renders without restarting the app.
//
// The brand colour is monochrome: night uses white actions with dark labels on
// the AMOLED black page, day uses near-black actions with white labels on the
// white page. Surfaces are neutral greys so nothing carries the old blue cast.
// warning / danger stay chromatic on purpose: they carry meaning, not brand.
export class ThemePalette {
  background: string = '#000000';
  surface: string = '#141414';
  surfaceInput: string = '#171717';
  surfaceRaised: string = '#1E1E1E';
  surfaceAccent: string = '#1C1C1C';
  selectedSurface: string = '#151515';
  textPrimary: string = '#FFFFFF';
  textSecondary: string = '#B4BEC6';
  textTertiary: string = '#8D9AA4';
  textMuted: string = '#717D87';
  placeholder: string = '#7D8C98';
  divider: string = '#1F1F1F';
  primary: string = '#FFFFFF';
  gradientStart: string = '#FFFFFF';
  gradientMiddle: string = '#E4E9ED';
  gradientEnd: string = '#B6C0C8';
  onPrimary: string = '#0B0D10';
  onGradient: string = '#0B0D10';
  accent: string = '#FFFFFF';
  // Cover-derived accent for controls that should take the artwork colour
  // (the favorited heart). It stays readable on the page/backdrop, and falls
  // back to `accent` when the artwork is neutral or unknown so the monochrome
  // themes keep one consistent accent.
  tintAccent: string = '#FFFFFF';
  progressTrack: string = '#1F1F1F';
  warning: string = '#D8B38A';
  danger: string = '#E4A39B';
  dangerSurface: string = '#211719';
  // Unselected tab icons must stay clearly dimmer than the white selection.
  navUnselected: string = '#8A949E';
  heroScrimTop: string = '#66000000';
  heroScrimMid: string = '#26000000';
  // Card / input colours that can be derived from the album tint. They fall
  // back to the normal surfaces when no playback tint is active.
  glassSurface: string = '#141414';
  glassInput: string = '#171717';
  glassRaised: string = '#1E1E1E';
  glassSelected: string = '#151515';
  // Low-emphasis bar showing the playable data ahead of the current position.
  bufferTrack: string = '#4DD3DAE0';
  // True only for the runtime palette derived from the current album artwork.
  // Theme switching publishes an untinted base palette, which must not be
  // mistaken for a tint notification (otherwise the two watchers loop).
  tinted: boolean = false;
}

function darkPalette(): ThemePalette {
  return new ThemePalette();
}

function lightPalette(): ThemePalette {
  const palette = new ThemePalette();
  palette.background = '#FFFFFF';
  palette.surface = '#F4F6F8';
  palette.surfaceInput = '#F1F3F5';
  palette.surfaceRaised = '#E9EDF1';
  palette.surfaceAccent = '#E6E9EC';
  palette.selectedSurface = '#DDE1E5';
  palette.textPrimary = '#16191C';
  palette.textSecondary = '#444F59';
  palette.textTertiary = '#6C7780';
  palette.textMuted = '#8A949D';
  palette.placeholder = '#9AA4AD';
  palette.divider = '#E4E8EB';
  palette.primary = '#14181C';
  palette.gradientStart = '#2B3138';
  palette.gradientMiddle = '#14181C';
  palette.gradientEnd = '#070809';
  palette.onPrimary = '#FFFFFF';
  palette.onGradient = '#FFFFFF';
  palette.accent = '#14181C';
  palette.tintAccent = '#14181C';
  palette.progressTrack = '#D8DCE0';
  palette.warning = '#8A5A1E';
  palette.danger = '#A8402F';
  palette.dangerSurface = '#F7E4E1';
  palette.navUnselected = '#5A646E';
  palette.heroScrimTop = '#66FFFFFF';
  palette.heroScrimMid = '#26FFFFFF';
  palette.glassSurface = '#F4F6F8';
  palette.glassInput = '#F1F3F5';
  palette.glassRaised = '#E9EDF1';
  palette.glassSelected = '#DDE1E5';
  palette.bufferTrack = '#4014181C';
  return palette;
}

export function paletteFor(day: boolean): ThemePalette {
  return day ? lightPalette() : darkPalette();
}

export const darkTheme: ThemePalette = darkPalette();
export const lightTheme: ThemePalette = lightPalette();
