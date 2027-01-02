import { bundleManager, common } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { curves } from '@kit.ArkUI';
import { image } from '@kit.ImageKit';
import { Palette } from '../common/DesignTokens';
import { KEY_FAST_SAVE, KEY_GLASS, KEY_THEME_MODE, ThemeStore } from '../common/ThemeStore';
import { FilmMark, GlassDock } from './GlassPanel';
import { GlassKey } from './GlassControls';
import { GlassSelector } from './GlassSelector';
import { GlassPoint, GlassReflection } from './GlassLight';

export enum SettingsScreen { Main, Help, About }

const EMAIL = 'chasesunbeam@foxmail.com';

@Component
export struct SettingsPanel {
  @Provide({ allowOverride: 'glassPoint' }) private light: GlassPoint = new GlassPoint();
  @Prop screen: SettingsScreen = SettingsScreen.Main;
  @Prop nativeRatio: string = '4:3';
  @Link guide: number;
  @Link delay: boolean;
  @Prop topInset: number = 0;
  @Prop bottomInset: number = 0;
  @Prop dark: boolean = false;
  @Prop tint: image.PixelMap | null = null;
  @StorageLink(KEY_GLASS) glass: boolean = false;
  @StorageLink(KEY_THEME_MODE) theme: number = 0;
  @StorageLink(KEY_FAST_SAVE) fast: boolean = false;
  goBack: () => void = () => {};
  push: (to: SettingsScreen) => void = () => {};
  private version: string = '';
  @State private drift: number = 0;

  aboutToAppear(): void {
    try {
      this.version = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT).versionName;
    } catch (e) {
      this.version = '';
    }
  }

  private context(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private notify(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: message });
    } catch (e) {
      // The user may already have closed the settings page.
    }
  }

  private async sendFeedback(): Promise<void> {
    try {
      const subject = encodeURIComponent('FilmViewer ' + this.version + ' 使用反馈');
      await this.context().startAbility({ uri: 'mailto:' + EMAIL + '?subject=' + subject });
    } catch (e) {
      this.notify('无法打开邮件应用，请复制邮箱地址');
    }
  }

  private async copyEmail(): Promise<void> {
    try {
      await pasteboard.getSystemPasteboard().setData(pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, EMAIL));
      this.notify('已复制邮箱地址');
    } catch (e) {
      this.notify('复制失败，请长按邮箱地址复制');
    }
  }

  private scrollLight(dy: number): void {
    if (this.glass) this.drift = Math.max(-18, Math.min(18, this.drift - dy * 0.09));
  }

  private settleLight(): void {
    if (!this.glass || this.drift === 0) return;
    this.getUIContext().animateTo({ curve: curves.springMotion(0.58, 0.74) }, () => { this.drift = 0; });
  }

  @Builder
  backdrop() {
    Stack() {
      if (this.tint !== null) {
        Image(this.tint).width('100%').height('100%').objectFit(ImageFit.Cover)
          .interpolation(ImageInterpolation.Medium).opacity(this.dark ? 0.16 : 0.14)
      }
      Row().width('100%').height('100%').radialGradient({
        center: ['6%', '21%'], radius: '65%',
        colors: [[this.dark ? '#8057270D' : '#93FFBC7B', 0], ['#00FFBC7B', 1]]
      }).scale({ y: 1.14 }).translate({ y: this.drift })
      Row().width('100%').height('100%').radialGradient({
        center: ['96%', '74%'], radius: '74%',
        colors: [[this.dark ? '#88175568' : '#927DD1D2', 0], ['#007DD1D2', 1]]
      }).scale({ y: 1.14 }).translate({ y: -this.drift })
    }.width('100%').height('100%').hitTestBehavior(HitTestMode.None)
  }

  @Builder
  caption(label: string) {
    Text(label).fontSize(14).fontWeight(FontWeight.Medium).fontColor(Palette.TEXT2)
      .margin({ left: 15, top: 7, bottom: 8 })
  }

  @Builder
  label(title: string, detail: string) {
    Row({ space: 8 }) {
      Text(title).fontSize(16).fontWeight(FontWeight.Medium).fontColor(Palette.TEXT1)
      if (detail.length > 0) {
        Text(detail).fontSize(12).fontColor(Palette.TEXT2).layoutWeight(1).textAlign(TextAlign.End)
      }
    }.width('100%').padding({ left: 6, right: 6, top: 6, bottom: 8 })
  }

  @Builder
  separator() {
    Divider().color(Palette.CHIP_BORDER).margin({ top: 9, bottom: 6, left: 4, right: 4 })
  }

  @Builder
  appearance() {
    this.caption('外观')
    GlassDock({ card: true }) {
      Row({ space: 12 }) {
        Text('液态玻璃').fontSize(16).fontWeight(FontWeight.Medium).fontColor(Palette.TEXT1).layoutWeight(1)
        Stack() {
          Toggle({ type: ToggleType.Switch, isOn: this.glass })
            .selectedColor(Palette.ACCENT).accessibilityText('液态玻璃')
            .onChange((value: boolean) => {
              this.drift = 0;
              this.light = new GlassPoint();
              ThemeStore.glass(this.context(), value);
            })
          if (this.glass) {
            // Setting a size adds a wrapper above the switch. The Canvas
            // inside GlassReflection already ignores touches, the wrapper must too.
            GlassReflection().width(40).height(26)
              .hitTestBehavior(HitTestMode.None).accessibilityLevel('no')
          }
        }
      }.width('100%').height(48).padding({ left: 6, right: 4 }).margin({ bottom: 3 })
      GlassSelector({ labels: [ThemeStore.label(0), ThemeStore.label(1), ThemeStore.label(2)],
        selected: this.theme, change: (mode: number) => ThemeStore.set(this.context(), mode) })
    }
  }

  @Builder
  captureOptions() {
    this.caption('拍摄')
    GlassDock({ card: true }) {
      this.label('拍摄画幅', '原片和转正片均按所选画幅保存')
      GlassSelector({ labels: [this.nativeRatio, '方形 1:1', '135 · 3:2'], selected: this.guide,
        change: (index: number) => { this.guide = index; } })
      this.separator()
      this.label('快门定时', '')
      GlassSelector({ labels: ['即时', '延时 2 秒'], selected: this.delay ? 1 : 0,
        change: (index: number) => { this.delay = index === 1; } })
      this.separator()
      this.label('转正保存', '')
      GlassSelector({ labels: ['画质优先', '快速保存'], selected: this.fast ? 1 : 0,
        change: (index: number) => ThemeStore.fastSave(this.context(), index === 1) })
      Text(this.fast ? '优先用全尺寸首帧转正，暗部噪点可能增多。' : '等待相机完成降噪和细节增强，保存稍慢。')
        .fontSize(12).lineHeight(18).fontColor(Palette.TEXT2).width('100%')
        .padding({ left: 6, right: 6, top: 7, bottom: 3 })
    }
  }

  @Builder
  destination(icon: Resource, title: string, screen: SettingsScreen) {
    Button({ type: ButtonType.Normal }) {
      Stack() {
        if (this.glass) {
          GlassReflection({ corner: 16 })
        }
        Row({ space: 12 }) {
          SymbolGlyph(icon).fontSize(22).fontColor([Palette.ACCENT])
          Text(title).fontSize(16).fontColor(Palette.TEXT1).layoutWeight(1)
          if (screen === SettingsScreen.About && this.version.length > 0) {
            Text(this.version).fontSize(14).fontColor(Palette.TEXT2)
          }
          SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([Palette.TEXT2])
        }.width('100%')
      }.width('100%').height('100%')
    }.backgroundColor(Color.Transparent).borderRadius(18).width('100%').height(48)
      .padding({ left: 6, right: 6 }).accessibilityText(title).onClick(() => this.push(screen))
  }

  @Builder
  overview() {
    this.appearance()
    Blank().height(10)
    this.captureOptions()
    Blank().height(18)
    GlassDock({ card: true }) {
      this.destination($r('sys.symbol.questionmark_circle'), '帮助与反馈', SettingsScreen.Help)
      Divider().color(Palette.CHIP_BORDER)
      this.destination($r('sys.symbol.info_circle'), '关于', SettingsScreen.About)
    }
  }

  @Builder
  tip(title: string, body: string) {
    Column({ space: 4 }) {
      Text(title).fontWeight(FontWeight.Medium).fontColor(Palette.TEXT1).fontSize(16)
      Text(body).fontSize(14).lineHeight(23).fontColor(Palette.TEXT2).width('100%')
    }.width('100%').alignItems(HorizontalAlign.Start).padding({ left: 6, right: 6, top: 9, bottom: 7 })
  }

  @Builder
  help() {
    this.caption('意见反馈')
    GlassDock({ card: true }) {
      Text(EMAIL).fontSize(16).fontWeight(FontWeight.Medium).fontColor(Palette.TEXT1)
        .copyOption(CopyOptions.LocalDevice).padding({ top: 10, bottom: 14 }).maxLines(1).minFontSize(12).maxFontSize(16)
      Row({ space: 10 }) {
        GlassKey({ label: '写邮件', textSize: 15, primary: true, keyHeight: 44,
          action: () => this.sendFeedback() }).layoutWeight(1)
        GlassKey({ label: '复制邮箱', textSize: 15, keyHeight: 44,
          action: () => this.copyEmail() }).layoutWeight(1)
      }.width('100%')
    }
    Blank().height(12)
    this.caption('翻拍提示')
    GlassDock({ card: true }) {
      this.tip('布光与采样', '把胶片放在均匀的背光上，让镜头与胶片平行。将画格之间的透明片基对准中央方框，轻点「采样」。更换胶卷或光源后，请重新采样。')
      this.tip('构图与调色', '点右上角的画幅按钮，在菜单中点选或上下滑动，松手选定 ' + this.nativeRatio + '、1:1 或 3:2。点倍率切换镜头，双指捏合连续变焦。打开「调色」，左右滑动点阵调色彩，上下调明暗。点「浓度」可切换到色温或转正强度。在取景画面或点阵两侧左右滑动，可切换风格。')
      this.tip('拍照与保存', '轻点中央快门，按所选画幅保存照片。1:1 和 3:2 只保留取景框内的画面。想保存完整底片，请选 ' + this.nativeRatio + ' 并切到「看原片」。上一张还在保存时，可以再拍一张。')
    }
    Blank().height(12)
    this.caption('胶片测光')
    GlassDock({ card: true }) {
      this.tip('选择画幅和镜头', '点取景器上方的「测光」，选择胶片画幅。按镜头标注的实际毫米数设置焦距，松手后取景范围随之改变。画幅遮罩只辅助构图。')
      this.tip('设置曝光', '点选焦距、ISO、光圈或补偿，左右滑动刻度尺或轻点刻度选档。点「光圈优先」可切换为快门优先。')
      this.tip('读取测光结果', '对准主体，轻点「测光」锁定读数。支持实时数据时可切换到实时测光。读数来自手机自动曝光，测光照片不会保存。长曝光请查阅胶卷说明书中的倒易律失效补偿表。')
    }
  }

  @Builder
  about() {
    Column({ space: 8 }) {
      FilmMark().margin({ bottom: 18 })
      Text('FilmViewer').fontSize(28).fontWeight(FontWeight.Bold).fontColor(Palette.TEXT1)
      if (this.version.length > 0) {
        Text('版本 ' + this.version).fontSize(14).fontColor(Palette.TEXT2)
      }
    }.width('100%').padding({ top: 34, bottom: 30 })
    GlassDock({ card: true }) {
      this.tip('胶片取景器', '拍摄前，为 135 和 120 胶片相机测光。冲洗后，翻拍底片，实时预览转正效果并调色。')
      this.separator()
      this.tip('相机与相册', '相机用于取景、测光和翻拍。转正在本机完成，拍摄的照片保存到系统相册。测光只在内存中取样。')
    }
  }

  @Builder
  header() {
    Row({ space: 12 }) {
      if (this.screen === SettingsScreen.Main) {
        Text('设置').fontSize(28).fontWeight(FontWeight.Bold).fontColor(Palette.TEXT1).layoutWeight(1)
        GlassKey({ label: '完成', accent: true, keyHeight: 44, textSize: 15, action: () => this.goBack() }).width(60)
      } else {
        GlassKey({ label: '设置', back: true, hint: '返回设置', keyHeight: 44, textSize: 15,
          action: () => this.goBack() }).width(72)
        Text(this.screen === SettingsScreen.Help ? '帮助与反馈' : '关于')
          .fontSize(20).fontWeight(FontWeight.Bold).fontColor(Palette.TEXT1).layoutWeight(1).textAlign(TextAlign.Center)
        Row().width(72)
      }
    }.height(62).width('100%').padding({ left: 18, right: 18 })
  }

  @Builder
  page() {
    Scroll() {
      Column() {
        if (this.screen === SettingsScreen.Main) {
          this.overview()
        } else if (this.screen === SettingsScreen.Help) {
          this.help()
        } else {
          this.about()
        }
      }.alignItems(HorizontalAlign.Start).width('100%')
        .padding({ left: 16, right: 16, top: 4, bottom: 24 })
    }.width('100%').layoutWeight(1).scrollBar(BarState.Off).align(Alignment.Top)
      .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
      .onDidScroll((_x: number, y: number) => this.scrollLight(y))
      .onScrollStop(() => this.settleLight())
  }

  build() {
    Stack() {
      if (this.glass) {
        this.backdrop()
      }
      Column() {
        this.header()
        this.page()
      }.constraintSize({ maxWidth: 560 }).width('100%').height('100%')
        .padding({ top: this.topInset, bottom: this.bottomInset })
    }.width('100%').height('100%').backgroundColor(Palette.BG).clip(true)
      .onTouch((event: TouchEvent) => { if (this.glass) this.light = new GlassPoint(event); })
  }
}
