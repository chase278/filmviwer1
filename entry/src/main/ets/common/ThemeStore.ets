import { ConfigurationConstant } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { ThemeMode } from './DesignTokens';

const TAG: string = 'FilmViewer';
const DOMAIN: number = 0x0000;
const PREF_FILE: string = 'filmviewer_prefs';
const KEY_THEME: string = 'theme_mode';

/** 玻璃材质开关，首次安装默认关闭。 */
export const KEY_GLASS: string = 'fvGlassEnabled';
export const KEY_FAST_SAVE: string = 'fvFastSave';
export const KEY_THEME_MODE: string = 'fvThemeMode';
/** AppStorage 键：当前实际生效的深浅色（仅「跟随系统」时才会被系统推送更新） */
export const KEY_COLOR_MODE: string = 'fvColorMode';

/**
 * 主题模式存储与切换。
 *
 * 关键语义：setColorMode 是「覆盖」而不是「建议」。
 * 一旦设成 LIGHT/DARK，应用层就被钉死，系统再切深浅色也不会传下来，
 * onConfigurationUpdate 也不会触发 —— 只有 COLOR_MODE_NOT_SET 才能重新接回系统监听。
 */
export class ThemeStore {
  static toColorMode(mode: number): ConfigurationConstant.ColorMode {
    if (mode === ThemeMode.LIGHT) {
      return ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
    }
    if (mode === ThemeMode.DARK) {
      return ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    }
    return ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET;
  }

  static label(mode: number): string {
    if (mode === ThemeMode.LIGHT) {
      return '浅色';
    }
    if (mode === ThemeMode.DARK) {
      return '深色';
    }
    return '跟随系统';
  }

  /** 读取持久化偏好并应用；默认跟随系统 */
  static apply(context: Context): void {
    try {
      const p: preferences.Preferences =
        preferences.getPreferencesSync(context, { name: PREF_FILE });
      AppStorage.setOrCreate(KEY_GLASS, p.getSync(KEY_GLASS, false) === true);
      AppStorage.setOrCreate(KEY_FAST_SAVE, p.getSync(KEY_FAST_SAVE, false) === true);
      const mode: number = p.getSync(KEY_THEME, ThemeMode.FOLLOW) as number;
      AppStorage.setOrCreate(KEY_THEME_MODE, mode);
      context.getApplicationContext().setColorMode(ThemeStore.toColorMode(mode));
      hilog.info(DOMAIN, TAG, 'theme applied: %{public}d', mode);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'theme apply failed');
      AppStorage.setOrCreate(KEY_THEME_MODE, ThemeMode.FOLLOW);
    }
  }

  static glass(context: Context, enabled: boolean): void {
    ThemeStore.setFlag(context, KEY_GLASS, enabled);
  }

  static fastSave(context: Context, enabled: boolean): void {
    ThemeStore.setFlag(context, KEY_FAST_SAVE, enabled);
  }

  private static setFlag(context: Context, key: string, enabled: boolean): void {
    AppStorage.setOrCreate(key, enabled);
    try {
      const p = preferences.getPreferencesSync(context, { name: PREF_FILE });
      p.putSync(key, enabled);
      p.flush().catch(() => hilog.warn(DOMAIN, TAG, 'preference flush failed'));
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'preference unavailable');
    }
  }

  /** 切换到指定档位并持久化 */
  static set(context: Context, mode: number): void {
    try {
      context.getApplicationContext().setColorMode(ThemeStore.toColorMode(mode));
      AppStorage.setOrCreate(KEY_THEME_MODE, mode);
      const p: preferences.Preferences =
        preferences.getPreferencesSync(context, { name: PREF_FILE });
      p.putSync(KEY_THEME, mode);
      p.flush();
      hilog.info(DOMAIN, TAG, 'theme set: %{public}d', mode);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'theme set failed');
    }
  }

  /** 在三档之间循环：跟随系统 → 浅色 → 深色 */
  static next(current: number): number {
    return (current + 1) % 3;
  }
}
