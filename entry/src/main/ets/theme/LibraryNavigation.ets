import { HdsNavigationTitleBarOptions, TitleBarContentOptions, HdsNavigationMenuItemOptions,
  ScrollEffectType, IconStyleMode, DividerShowType, TitleSize } from '@kit.UIDesignKit';
import { LengthMetrics } from '@kit.ArkUI';
import { ThemePalette } from './MusicTheme';

// All library routes share the tested safe-area and scroll-material settings.
// Return fresh options per route so title/menu updates cannot leak to other pages.
// Colors come from the active palette so the native header follows day/night mode.
export function libraryTitleBar(title: string, titleId: string, palette: ThemePalette,
  menu: HdsNavigationMenuItemOptions[] = [], onBack?: () => void): HdsNavigationTitleBarOptions {
  const content: TitleBarContentOptions = {
    title: { mainTitle: title, mainTitleId: titleId, mainTitleSize: TitleSize.TITLE_S },
    menu: { maxCount: 3, value: menu },
    divider: { showType: DividerShowType.OFF }
  };
  if (onBack) {
    // Omit icon to retain HDS's native back glyph. A stroke-only chevron SVG
    // becomes a filled triangle when the native icon tint is applied.
    content.backIcon = { label: '返回', type: IconStyleMode.SMALL, action: onBack };
  }
  return {
    avoidLayoutSafeArea: true,
    enableComponentSafeArea: true,
    content,
    style: {
      scrollEffectOpts: {
        enableScrollEffect: true,
        scrollEffectType: ScrollEffectType.IMMERSIVE_GRADIENT_BLUR,
        blurEffectiveStartOffset: LengthMetrics.vp(0),
        blurEffectiveEndOffset: LengthMetrics.vp(56)
      },
      originalStyle: {
        backgroundStyle: { backgroundColor: Color.Transparent },
        contentStyle: {
          titleStyle: { mainTitleColor: palette.textPrimary },
          menuStyle: { backgroundColor: Color.Transparent, iconColor: palette.textPrimary, textColor: palette.textPrimary },
          backIconStyle: { backgroundColor: Color.Transparent, iconColor: palette.textPrimary, textColor: palette.textPrimary }
        }
      },
      scrollEffectStyle: {
        backgroundStyle: { backgroundColor: Color.Transparent, maskExtraHeight: 32 },
        contentStyle: {
          titleStyle: { mainTitleColor: palette.textPrimary },
          menuStyle: { iconColor: palette.textPrimary, textColor: palette.textPrimary },
          backIconStyle: { iconColor: palette.textPrimary, textColor: palette.textPrimary }
        }
      }
    }
  };
}
