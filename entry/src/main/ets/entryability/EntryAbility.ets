import { AbilityConstant, Configuration, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { BusinessError } from '@kit.BasicServicesKit';
import { KEY_COLOR_MODE, ThemeStore } from '../common/ThemeStore';

const TAG = 'FilmViewer';

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    // 主题不再写死深色：默认跟随系统，用户可在应用内三档切换。
    // 颜色全部走资源限定符，切换时由系统重新解析，无需手动刷新。
    ThemeStore.apply(this.context);
    hilog.info(0x0000, TAG, 'onCreate');
  }

  /**
   * 系统配置变化（含深浅色）。
   * 注意：应用手动 setColorMode 后不会再收到深浅色回调，
   * 只有处于「跟随系统」（COLOR_MODE_NOT_SET）时才会被系统推送。
   */
  onConfigurationUpdate(newConfig: Configuration): void {
    AppStorage.setOrCreate(KEY_COLOR_MODE, newConfig.colorMode);
    hilog.info(0x0000, TAG, 'config update: colorMode=%{public}d', newConfig.colorMode);
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    hilog.info(0x0000, TAG, 'onWindowStageCreate');
    // 沉浸式：窗口内容延伸到状态栏/导航栏区域，系统栏本身设为透明，
    // 背景由页面里的背景层铺满（见 Index 的背景层 expandSafeArea）。
    // 不这样做，状态栏会是一条独立的白色/黑色横条，和应用背景割裂。
    try {
      const win: window.Window = windowStage.getMainWindowSync();
      win.setWindowLayoutFullScreen(true);
      win.setWindowSystemBarProperties({
        statusBarColor: '#00000000',
        navigationBarColor: '#00000000',
        isStatusBarLightIcon: true
      });
    } catch (e) {
      hilog.warn(0x0000, TAG, 'immersive setup failed');
    }
    windowStage.loadContent('pages/Index', (err: Error) => {
      if (err) {
        const be: BusinessError = err as BusinessError;
        // 真机实测会回调一个 code=0、message 为空的空错误对象，页面实际渲染正常，
        // 属于误报，降级为警告，避免误判为启动失败。
        if (be.code === 0 && (be.message === undefined || be.message.length === 0)) {
          hilog.warn(0x0000, TAG, 'loadContent returned empty error (benign)');
          return;
        }
        hilog.error(0x0000, TAG, 'loadContent failed: code=%{public}d msg=%{public}s',
          be.code, be.message);
        return;
      }
      hilog.info(0x0000, TAG, 'Page loaded');
    });
  }

  onWindowStageDestroy(): void {
    hilog.info(0x0000, TAG, 'onWindowStageDestroy');
  }

  onForeground(): void {
    hilog.info(0x0000, TAG, 'onForeground');
  }

  onBackground(): void {
    hilog.info(0x0000, TAG, 'onBackground');
  }

  onDestroy(): void {
    hilog.info(0x0000, TAG, 'onDestroy');
  }
}
