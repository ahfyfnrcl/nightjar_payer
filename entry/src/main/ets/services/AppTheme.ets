import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { ThemePalette, paletteFor } from '../theme/MusicTheme';

export type ThemeMode = 'system' | 'day' | 'night';

export const DAY_MODE_STORAGE_KEY: string = 'dayMode';
export const THEME_MODE_STORAGE_KEY: string = 'themeMode';
export const PALETTE_STORAGE_KEY: string = 'palette';
export const DAY_MODE_PREFERENCE_KEY: string = 'day_mode';
export const THEME_MODE_PREFERENCE_KEY: string = 'theme_mode';
export const COVER_TINT_PREFERENCE_KEY: string = 'cover_tint';

export function parseThemeMode(raw: string, legacyDay: string = 'true'): ThemeMode {
  if (raw === 'system' || raw === 'day' || raw === 'night') { return raw; }
  return legacyDay === 'false' ? 'night' : 'day';
}

export function resolveDayMode(mode: ThemeMode, systemColorMode: ConfigurationConstant.ColorMode | undefined): boolean {
  if (mode === 'day') { return true; }
  if (mode === 'night') { return false; }
  return systemColorMode !== ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
}

// Publish the palette so every @StorageProp observer re-renders. The app color
// mode is updated as well so native surfaces (dialogs, text selection) follow.
export function setThemeMode(context: common.UIAbilityContext | undefined, mode: ThemeMode,
  systemColorMode?: ConfigurationConstant.ColorMode): ThemePalette {
  const resolvedSystemMode = systemColorMode !== undefined ? systemColorMode : context?.config?.colorMode;
  const day = resolveDayMode(mode, resolvedSystemMode);
  const palette = paletteFor(day);
  AppStorage.setOrCreate(THEME_MODE_STORAGE_KEY, mode);
  AppStorage.setOrCreate(DAY_MODE_STORAGE_KEY, day);
  AppStorage.setOrCreate(PALETTE_STORAGE_KEY, palette);
  if (context) {
    try {
      const target = mode === 'system' ? ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET :
        (day ? ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT : ConfigurationConstant.ColorMode.COLOR_MODE_DARK);
      context.getApplicationContext().setColorMode(target);
    } catch (_) { /* Some devices may lock the color mode; the app palette still applies. */ }
  }
  return palette;
}

export function setDayMode(context: common.UIAbilityContext | undefined, day: boolean): ThemePalette {
  const palette = paletteFor(day);
  AppStorage.setOrCreate(DAY_MODE_STORAGE_KEY, day);
  AppStorage.setOrCreate(PALETTE_STORAGE_KEY, palette);
  if (context) {
    try {
      context.getApplicationContext().setColorMode(
        day ? ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT : ConfigurationConstant.ColorMode.COLOR_MODE_DARK);
    } catch (_) { /* Some devices may lock the color mode; the app palette still applies. */ }
  }
  return palette;
}

// The status/navigation bar glyphs must contrast with the (transparent) window
// background: dark glyphs on the white day theme, light glyphs on black.
export async function applySystemBars(context: common.UIAbilityContext | undefined, day: boolean): Promise<void> {
  if (!context) { return; }
  try {
    const mainWindow = await window.getLastWindow(context);
    await mainWindow.setWindowSystemBarProperties({
      statusBarColor: '#00000000', statusBarContentColor: day ? '#000000' : '#FFFFFF',
      navigationBarColor: '#00000000', navigationBarContentColor: day ? '#000000' : '#FFFFFF'
    });
  } catch (_) { /* System bar styling is best-effort. */ }
}
