import { AbilityConstant, Configuration, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { navigationMaterialType } from '../services/MaterialPolicy';
import { playbackRuntime } from '../services/PlaybackRuntime';
import { LibraryStore } from '../services/LibraryStore';
import {
  ThemeMode, setThemeMode, parseThemeMode, resolveDayMode,
  DAY_MODE_STORAGE_KEY, DAY_MODE_PREFERENCE_KEY, THEME_MODE_PREFERENCE_KEY, THEME_MODE_STORAGE_KEY
} from '../services/AppTheme';
import { listeningStats } from '../services/ListeningStatsStore';

const DOMAIN = 0x0000;

export default class EntryAbility extends UIAbility {
  private mainWindow: window.Window | undefined = undefined;
  private immersiveLayout: boolean = false;
  private dayMode: boolean = true;
  private themeMode: ThemeMode = 'day';
  private readonly avoidAreaListener = (options: window.AvoidAreaOptions): void => {
    if (options.type === window.AvoidAreaType.TYPE_SYSTEM ||
      options.type === window.AvoidAreaType.TYPE_CUTOUT ||
      options.type === window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR) {
      this.updateSafeAreaInsets();
    }
  };
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    playbackRuntime.configure(this.context);
    this.updateMaterialPolicy();
    this.restoreTheme();
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onCreate');
  }

  onDestroy(): void {
    playbackRuntime.shutdown().catch(() => {});
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onDestroy');
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    // Main window is created, set main page for this ability
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onWindowStageCreate');

    // Configure edge-to-edge before loading the page to avoid a black first frame.
    this.loadImmersiveContent(windowStage);
  }

  // Read the persisted appearance before the first frame so the restored theme
  // (and system bar glyph color) is correct without a visible flash.
  private restoreTheme(): void {
    let mode: ThemeMode = 'day';
    try {
      const store = new LibraryStore(this.context);
      mode = parseThemeMode(store.read(THEME_MODE_PREFERENCE_KEY, ''), store.read(DAY_MODE_PREFERENCE_KEY, 'true'));
    } catch (_) { /* Fall back to the day theme if preferences are unavailable. */ }
    this.themeMode = mode;
    const systemColorMode = this.context?.config?.colorMode;
    this.dayMode = resolveDayMode(mode, systemColorMode);
    setThemeMode(this.context, mode, systemColorMode);
  }

  onConfigurationUpdate(newConfig: Configuration): void {
    const storedMode = AppStorage.get<ThemeMode>(THEME_MODE_STORAGE_KEY);
    if (storedMode) { this.themeMode = storedMode; }
    if (this.themeMode !== 'system') { return; }
    const day = resolveDayMode('system', newConfig.colorMode);
    const currentDay = AppStorage.get<boolean>(DAY_MODE_STORAGE_KEY);
    if (currentDay !== undefined && day === currentDay) { return; }
    this.dayMode = day;
    setThemeMode(this.context, 'system', newConfig.colorMode);
    if (this.mainWindow) {
      this.mainWindow.setWindowSystemBarProperties({
        statusBarColor: '#00000000', statusBarContentColor: day ? '#000000' : '#FFFFFF',
        navigationBarColor: '#00000000', navigationBarContentColor: day ? '#000000' : '#FFFFFF'
      }).catch(() => {});
    }
  }

  private async loadImmersiveContent(windowStage: window.WindowStage): Promise<void> {
    try {
      const mainWindow = await windowStage.getMainWindow();
      this.mainWindow = mainWindow;
      await mainWindow.setWindowLayoutFullScreen(true);
      this.immersiveLayout = true;
      this.updateSafeAreaInsets();
      try {
        mainWindow.on('avoidAreaChange', this.avoidAreaListener);
      } catch (_) {
        hilog.warn(DOMAIN, 'SimpleWindow', 'Safe-area listener unavailable; using initial window insets.');
      }
      // navigationBarColor alone only styles three-button navigation on some devices.
      // The gesture area must show the page background through a transparent system bar.
      await mainWindow.setWindowSystemBarProperties({
        statusBarColor: '#00000000', statusBarContentColor: this.dayMode ? '#000000' : '#FFFFFF',
        navigationBarColor: '#00000000', navigationBarContentColor: this.dayMode ? '#000000' : '#FFFFFF'
      });
      this.updateSafeAreaInsets();
    } catch (error) {
      hilog.warn(DOMAIN, 'SimpleWindow', 'Some immersive window settings are unavailable.');
    }

    // Load even if system-bar configuration is unsupported on a particular device.
    windowStage.loadContent('pages/Index', (error) => {
      if (error.code) {
        hilog.error(DOMAIN, 'SimpleWindow', 'Failed to load player page. Code: %{public}d', error.code);
      }
    });
  }

  private updateMaterialPolicy(): void {
    AppStorage.setOrCreate('playerNavigationMaterial', navigationMaterialType());
  }

  private readAvoidArea(type: window.AvoidAreaType): window.AvoidArea | undefined {
    try {
      return this.mainWindow?.getWindowAvoidArea(type);
    } catch (_) {
      return undefined;
    }
  }

  private updateSafeAreaInsets(): void {
    if (!this.immersiveLayout) { return; }
    const system = this.readAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
    const cutout = this.readAvoidArea(window.AvoidAreaType.TYPE_CUTOUT);
    const gesture = this.readAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
    // Window rectangles are physical pixels. Convert in the page's UIContext, not here.
    AppStorage.setOrCreate('playerTopInsetPx', Math.max(system?.topRect.height ?? 0, cutout?.topRect.height ?? 0));
    AppStorage.setOrCreate('playerBottomInsetPx', Math.max(system?.bottomRect.height ?? 0,
      cutout?.bottomRect.height ?? 0, gesture?.bottomRect.height ?? 0));
  }

  onWindowStageDestroy(): void {
    try {
      this.mainWindow?.off('avoidAreaChange', this.avoidAreaListener);
    } catch (_) { /* The window may already be destroyed. */ }
    this.mainWindow = undefined;
    this.immersiveLayout = false;
    // Main window is destroyed, release UI related resources
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onWindowStageDestroy');
  }

  onForeground(): void {
    playbackRuntime.setForeground(true);
    this.updateMaterialPolicy();
    this.updateSafeAreaInsets();
    listeningStats.refreshIfDayChanged();
    // Ability has brought to foreground
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onForeground');
  }

  onBackground(): void {
    playbackRuntime.setForeground(false);
    // Ability has back to background
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onBackground');
  }
}

