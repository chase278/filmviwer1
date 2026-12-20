import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { makePresets, ZoomPreset, zoomLabel } from '../common/Zoom';
import { image } from '@kit.ImageKit';
import {
  abilityAccessCtrl, common, ConfigurationConstant, PermissionRequestResult
} from '@kit.AbilityKit';
import { curves, display, window } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { CameraController, LensEntry } from '../common/CameraController';
import { ImageService } from '../common/ImageService';
import { FilterParams, buildFilterMatrix, identityMatrix } from '../common/FilmFilter';
import { GlassDock, FilmMark } from '../components/GlassPanel';
import {
  Palette, ThemeMode
} from '../common/DesignTokens';
import { KEY_COLOR_MODE, KEY_THEME_MODE, ThemeStore } from '../common/ThemeStore';

const TAG: string = 'FilmViewer';
const DOMAIN: number = 0x0000;

/** 取景框与屏幕的最小留白 */
const VIEW_MARGIN: number = 6;

@Entry
@Component
struct Index {
  private xCtl: XComponentController = new XComponentController();
  private cam: CameraController | null = null;
  private imgSvc: ImageService | null = null;
  private params: FilterParams = new FilterParams();
  private surfId: string = '';
  /** 当前预览帧：供 Image 绑定，变化时驱动重绘 */
  @State framePm: image.PixelMap | null = null;
  /** 当前帧的原始引用：供原生调用与释放，避免经由状态代理操作原生对象 */
  private rawFrame: image.PixelMap | null = null;
  /** 待回收的旧帧：延迟释放，避免 Image 组件渲染时引用已释放的 PixelMap */
  private retired: Array<image.PixelMap> = [];
  private epoch: number = 0;
  private sampleTimer: number = -1;
  private photoTimer: number = -1;
  private shotMatrix: number[] | null = null;
  private resumeCamera: boolean = false;
  @State wide: boolean = false;
  @State mono: boolean = false;
  @State guide: number = 0;
  @State guideChoice: number = 0;
  private zoomTimer: number = -1;
  private zoomReadback: number = -1;
  private queuedRatio: number = 1;
  @State delay: boolean = false;
  @State countdown: number = 0;
  @State pending: number = 0;
  private saving: Promise<void> = Promise.resolve();
  private delayTimer: number = -1;
  private shotStart: number = 0;
  private pinchStart: number = 1;
  @State grid: boolean = false;
  @State presets: ZoomPreset[] = [];
  @State starting: boolean = false;
  @State isNeg: boolean = false;
  @State sampling: boolean = false;
  @State capturing: boolean = false;
  @State hasWb: boolean = false;
  @State status: string = '相机仅在取景时使用';
  @State lenses: Array<LensEntry> = [];
  @State lensIdx: number = -1;
  @State zoomValue: number = 1;
  @State zoomMin: number = 1;
  @State zoomMax: number = 5;
  @State negIntensity: number = 1;
  @State colorAdj: number = 0;
  @State viewW: number = 360;
  @State viewH: number = 480;
  /** 预览需要额外旋转的角度（0/90/180/270），与取景器保持一致 */
  @State viewRot: number = 0;
  /** 取景器容器实际可用尺寸（由 onAreaChange 更新），用于等比计算取景框 */
  @State stageW: number = 360;
  @State stageH: number = 480;
  @State filterMatrix: number[] = identityMatrix();
  @State tuning: boolean = false;
  @State warmthSelected: boolean = false;
  private dialStart: number = 0;
  private readonly ticks: number[] = Array.from({ length: 51 }, (_v: number, i: number) => i - 25);
  /** 二级设置界面是否打开 */
  @State showSettings: boolean = false;
  /** 主题档位：0 跟随系统 / 1 浅色 / 2 深色（与 AppStorage 双向同步） */
  @StorageLink(KEY_THEME_MODE) @Watch('onThemeChanged') themeMode: number = 0;
  /** 系统推送的实际深浅色（仅「跟随系统」时有效） */
  @StorageLink(KEY_COLOR_MODE) @Watch('onThemeChanged') colorMode: number = -1;
  /** 相机是否已启动：决定状态栏图标用深色还是浅色 */
  @State @Watch('onThemeChanged') started: boolean = false;
  /** 系统栏安全区高度（vp）：全屏布局后内容必须自己避让，否则会被状态栏压住 */
  @State safeTop: number = 0;
  @State safeBottom: number = 0;

  aboutToAppear(): void {
    const ui: UIContext = this.getUIContext();
    this.onThemeChanged();
    this.readSafeArea();
    // 初始用屏幕尺寸估算，取景器容器 onAreaChange 后会被实际值覆盖
    try {
      const d: display.Display = display.getDefaultDisplaySync();
      this.stageW = ui.px2vp(d.width);
      this.stageH = ui.px2vp(d.height) * 0.5;
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'display unavailable');
    }
    const c: common.UIAbilityContext = ui.getHostContext() as common.UIAbilityContext;
    this.cam = new CameraController(c);
    this.imgSvc = new ImageService(c);

    this.cam.onCaptureError = (): void => {
      if (this.capturing && this.photoTimer !== -1) {
        clearTimeout(this.photoTimer);
        this.photoTimer = -1;
        this.capturing = false;
        this.status = '拍摄失败，请重试';
      }
    };
    this.cam.onFrame = (pm: image.PixelMap): void => {
      if (this.sampling && this.sampleTimer !== -1) {
        clearTimeout(this.sampleTimer);
        this.sampleTimer = -1;
        this.sampleFrame(pm);
        return;
      }
      const old: image.PixelMap | null = this.rawFrame;
      this.rawFrame = pm;
      this.framePm = pm;
      if (old !== null) {
        this.retire(old);
      }
    };
    // 拍照：全分辨率原图
    this.cam.onPhoto = (asset: photoAccessHelper.PhotoAsset): void => {
      this.onPhotoReady(asset);
    };
  }

  private retire(pm: image.PixelMap): void {
    this.retired.push(pm);
    if (this.retired.length > 3) {
      const victim: image.PixelMap | undefined = this.retired.shift();
      if (victim !== undefined && this.cam !== null) this.cam.recyclePixelMap(victim);
    }
  }

  aboutToDisappear(): void {
    this.teardown();
  }

  onPageShow(): void {
    if (this.resumeCamera && this.surfId.length > 0 && !this.started && !this.starting) {
      this.doStart();
    }
  }

  onPageHide(): void {
    this.resumeCamera = this.started;
    this.teardown();
  }

  onXCompLoad(): void {
    this.surfId = this.xCtl.getXComponentSurfaceId();
    if (this.cam !== null) {
      this.cam.setSurfaceId(this.surfId);
    }
  }

  private teardown(): void {
    this.epoch++;
    clearInterval(this.delayTimer);
    clearTimeout(this.zoomTimer);
    clearTimeout(this.zoomReadback);
    this.zoomTimer = -1;
    this.countdown = 0;
    clearTimeout(this.sampleTimer);
    clearTimeout(this.photoTimer);
    this.sampleTimer = -1;
    this.photoTimer = -1;
    if (this.cam !== null) {
      this.cam.release();
    }
    this.started = false;
    // 重置进行中的操作标记：回到前台时不能卡在「切换中/拍摄中」
    this.starting = false;
    this.sampling = false;
    this.capturing = false;
    // 页面销毁时统一释放所有帧缓冲（含延迟回收队列）
    this.framePm = null;
    if (this.rawFrame !== null) {
      this.rawFrame.release().catch(() => {
      });
      this.rawFrame = null;
    }
    for (const pm of this.retired) {
      pm.release().catch(() => {
      });
    }
    this.retired = [];
  }

  // ── 权限 ────────────────────────────────────────────────
  private async ensurePermission(): Promise<boolean> {
    try {
      const c: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const m: abilityAccessCtrl.AtManager = abilityAccessCtrl.createAtManager();
      const s: abilityAccessCtrl.GrantStatus =
        await m.checkAccessToken(c.applicationInfo.accessTokenId, 'ohos.permission.CAMERA');
      if (s === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED) {
        return true;
      }
      const r: PermissionRequestResult =
        await m.requestPermissionsFromUser(c, ['ohos.permission.CAMERA']);
      return r.authResults[0] === 0;
    } catch (e) {
      return false;
    }
  }

  // ── 启动 ────────────────────────────────────────────────
  async doStart(): Promise<void> {
    if (this.starting || this.cam === null) {
      return;
    }
    // XComponent 的 onLoad 早于用户点击，但极端情况下可能尚未就绪
    if (this.surfId.length === 0) {
      this.status = '取景器尚未就绪，请稍候重试';
      return;
    }
    const id: number = ++this.epoch;
    this.starting = true;
    this.status = '正在请求相机权限…';
    try {
      const granted: boolean = await this.ensurePermission();
      if (id !== this.epoch) return;
      if (!granted) {
        this.status = '请在系统设置中允许相机权限后重试';
        return;
      }
      if (!this.cam.initManager()) {
        this.status = '相机不可用';
        return;
      }
      const rear: Array<LensEntry> = this.cam.listLenses();
      if (rear.length === 0) {
        this.status = '未检测到摄像头';
        return;
      }
      this.lenses = rear;
      const idx: number = CameraController.defaultLensIndex(rear);
      this.lensIdx = idx;
      this.cam.setSurfaceId(this.surfId);

      await this.cam.buildSession(rear[idx].device);
      if (id !== this.epoch) return;
      this.cam.filterEnabled = this.isNeg && !this.showSettings;
      this.syncZoom();
      this.presets = makePresets(this.zoomMin, this.zoomMax, this.cam.focalSteps);
      this.resizeViewfinder();
      this.started = true;
      this.status = this.hasWb ? '片基已校准' : '将透明片基对准中央方框';
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      hilog.error(DOMAIN, TAG, 'start failed: %{public}d %{public}s', err.code, err.message);
      if (id === this.epoch) this.status = '启动失败，请重试';
    } finally {
      if (id === this.epoch) this.starting = false;
    }
  }

  private syncZoom(): void {
    if (this.cam === null) {
      return;
    }
    this.zoomMin = this.cam.zoomMin;
    this.zoomMax = this.cam.zoomMax;
    this.zoomValue = this.cam.zoomValue;
  }

  private resizeViewfinder(): void {
    if (this.cam === null) {
      return;
    }
    let rot: number = 0;
    try {
      rot = display.getDefaultDisplaySync().rotation;
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'display rotation unavailable');
    }
    const size: number[] = this.cam.previewDisplaySize(rot);
    this.viewRot = this.cam.previewRotation(rot);
    const ratio: number = size[0] / Math.max(1, size[1]);
    const availW: number = Math.max(1, this.stageW - VIEW_MARGIN * 2);
    const availH: number = Math.max(1, this.stageH - VIEW_MARGIN * 2);
    let w: number = availW;
    let h: number = w / ratio;
    if (h > availH) {
      h = availH;
      w = h * ratio;
    }
    this.viewW = Math.round(w);
    this.viewH = Math.round(h);
    // Let ArkUI size the surface from the actual view bounds in physical pixels.
    hilog.info(DOMAIN, TAG,
      'viewfinder: stream=%{public}dx%{public}d display=%{public}dx%{public}d box=%{public}dx%{public}d',
      this.cam.prevW, this.cam.prevH, size[0], size[1], this.viewW, this.viewH);
  }

  // ── 镜头与变焦 ──────────────────────────────────────────
  private zoomCaption(): string {
    const active = this.presets.find((p: ZoomPreset) => Math.abs(p.ratio - this.zoomValue) < 0.005);
    return zoomLabel(this.zoomValue, this.zoomMin) + (active && active.mm > 0 ? '  ·  ' + Math.round(active.mm) + ' mm' : '');
  }

  private applyZoom(ratio: number, smooth: boolean = true): void {
    clearTimeout(this.zoomTimer);
    this.zoomTimer = -1;
    if (this.cam === null || !this.started || this.capturing) return;
    const target = Math.max(this.zoomMin, Math.min(this.zoomMax, ratio));
    if (Math.abs(target - this.zoomValue) < 0.004) return;
    if (!this.cam.setZoom(target, smooth)) {
      this.status = '当前镜头不支持该倍率';
      return;
    }
    this.zoomValue = target;
    clearTimeout(this.zoomReadback);
    this.zoomReadback = setTimeout(() => {
      if (this.cam !== null && this.started) this.zoomValue = this.cam.readZoom();
    }, smooth ? 800 : 150);
  }

  private pinchZoom(scale: number): void {
    this.queuedRatio = this.pinchStart * scale;
    if (this.zoomTimer !== -1) return;
    this.zoomTimer = setTimeout(() => this.applyZoom(this.queuedRatio, false), 16);
  }

  // ── 沉浸式：状态栏透明 + 图标颜色跟随背景 ──────────────
  /** 当前实际生效的是深色底 */
  private isDarkTheme(): boolean {
    if (this.themeMode === ThemeMode.DARK) {
      return true;
    }
    if (this.themeMode === ThemeMode.LIGHT) {
      return false;
    }
    return this.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  /** 读取系统栏占位高度，供内容层避让 */
  private readSafeArea(): void {
    try {
      const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      window.getLastWindow(ctx).then((win: window.Window) => {
        const area: window.AvoidArea = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
        const ui: UIContext = this.getUIContext();
        this.safeTop = ui.px2vp(area.topRect.height);
        this.safeBottom = ui.px2vp(area.bottomRect.height);
      }).catch(() => {
        hilog.warn(DOMAIN, TAG, 'safe area read failed');
      });
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'safe area read failed');
    }
  }

  /** 主题或启动状态变化时重设系统栏图标颜色（背景始终透明） */
  onThemeChanged(): void {
    // 启动页是固定的暗房黑遮罩，图标必须用浅色；进入相机后才按主题走
    const dark: boolean = !this.started || this.isDarkTheme();
    try {
      const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      window.getLastWindow(ctx).then((win: window.Window) => {
        win.setWindowSystemBarProperties({
          statusBarColor: '#00000000',
          navigationBarColor: '#00000000',
          // 深色底用浅色图标，浅色底用深色图标
          isStatusBarLightIcon: dark
        });
      }).catch(() => {
        hilog.warn(DOMAIN, TAG, 'system bar update failed');
      });
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'system bar update failed');
    }
  }

  private settings(open: boolean): void {
    this.showSettings = open;
    if (!open) this.setGuide(this.guideChoice);
    if (this.cam !== null) this.cam.filterEnabled = this.isNeg && !open;
  }

  onBackPress(): boolean {
    if (this.showSettings) {
      this.settings(false);
      return true;
    }
    if (this.tuning) {
      this.tuning = false;
      return true;
    }
    return false;
  }

  private requestSample(): void {
    if (!this.started || this.sampling || this.capturing || this.cam === null) return;
    this.sampling = true;
    this.status = '正在采样片基…';
    this.cam.sampleRequested = true;
    this.sampleTimer = setTimeout(() => {
      if (this.cam !== null) this.cam.sampleRequested = false;
      this.sampleTimer = -1;
      this.sampling = false;
      this.status = '未收到画面，请重试';
    }, 2500);
  }

  // This frame is owned solely by the sampler, never by Image or the recycle pool.
  private async sampleFrame(pm: image.PixelMap): Promise<void> {
    const id: number = this.epoch;
    const next: FilterParams = new FilterParams();
    try {
      if (this.imgSvc === null) return;
      await this.imgSvc.sampleFilmBase(pm, next);
      if (id !== this.epoch) return;
      this.params = next;
      this.hasWb = true;
      this.adjust(this.negIntensity, this.colorAdj);
      this.setNegative(true);
      this.status = '片基已校准，已转正';
    } catch (e) {
      if (id === this.epoch) this.status = '请对准透光的空白片基重试';
    } finally {
      pm.release().catch(() => {});
      if (id === this.epoch) this.sampling = false;
    }
  }

  private adjust(intensity: number, warmth: number): void {
    this.params.mono = this.mono;
    this.params.intensity = this.negIntensity = intensity;
    this.params.colorAdj = this.colorAdj = warmth;
    this.filterMatrix = buildFilterMatrix(this.params);
  }

  private setNegative(enabled: boolean): void {
    if (!this.hasWb || this.cam === null) return;
    this.isNeg = enabled;
    this.cam.filterEnabled = enabled && !this.showSettings;
    if (!enabled) {
      this.tuning = false;
      this.framePm = null;
      if (this.rawFrame !== null) this.retire(this.rawFrame);
      this.rawFrame = null;
    }
    this.status = enabled ? '转正预览' : '原片预览';
  }

  private setTuning(open: boolean): void {
    if (!this.hasWb) {
      this.status = '先对准透明片基，轻点「采样」';
      return;
    }
    if (open && !this.isNeg) this.setNegative(true);
    this.getUIContext().animateTo({ curve: curves.springMotion(0.32, 0.9) }, () => {
      this.tuning = open;
    });
  }

  private doCapture(): void {
    if (!this.started || this.capturing || this.sampling || this.pending >= 2 || this.cam === null) return;
    this.capturing = true;
    if (this.delay) {
      this.countdown = 2;
      this.delayTimer = setInterval(() => {
        this.countdown--;
        if (this.countdown === 0) {
          clearInterval(this.delayTimer);
          this.shoot();
        }
      }, 1000);
    } else {
      this.shoot();
    }
  }

  private shoot(): void {
    if (this.cam === null || !this.started) {
      this.capturing = false;
      return;
    }
    this.shotStart = Date.now();
    this.shotMatrix = this.isNeg ? buildFilterMatrix(this.params) : null;
    this.status = '正在拍摄…';
    this.photoTimer = setTimeout(() => {
      if (this.cam !== null) this.cam.onCaptureError();
    }, 12000);
    this.cam.capture();
  }

  private onPhotoReady(asset: photoAccessHelper.PhotoAsset): void {
    if (this.imgSvc === null || this.photoTimer === -1) return;
    clearTimeout(this.photoTimer);
    this.photoTimer = -1;
    const id: number = this.epoch;
    const service: ImageService = this.imgSvc;
    const matrix: number[] | null = this.shotMatrix;
    const start: number = this.shotStart;
    const ready: number = Date.now();
    this.pending++;
    this.capturing = false;
    this.status = '正在保存…';
    // Serialize large decodes, allowing another shutter event while the first shot saves.
    this.saving = this.saving.then(async () => {
      try {
        const ok = await service.saveShot(asset, matrix);
        hilog.info(DOMAIN, TAG, 'saved filter=%{public}d capture=%{public}d total=%{public}d ms',
          matrix === null ? 0 : 1, ready - start, Date.now() - start);
        if (id === this.epoch && !this.capturing) {
          this.status = !ok ? '转正失败，已保留原片' : (this.pending > 1 ? '正在保存…' : '已保存到相册');
        }
      } catch (e) {
        const error = e as BusinessError;
        hilog.error(DOMAIN, TAG, 'gallery save failed %{public}d', error.code);
        if (id === this.epoch) this.status = '保存失败，请检查相册授权和存储空间';
      } finally {
        this.pending--;
      }
    });
  }

  @Builder
  welcome() {
    Scroll() {
      Column() {
        FilmMark()
        Text('FilmViewer').fontSize(38).fontWeight(FontWeight.Bold).letterSpacing(-1)
          .fontColor('#FFF9F0').margin({ top: 30 })
        Text('胶片取景器').fontSize(16).fontColor('#E5D8C8').letterSpacing(4)
          .margin({ top: 6, bottom: 44 })
        Button(this.starting ? '正在启动…' : '开启相机')
          .width(208).height(54).fontSize(17).fontWeight(FontWeight.Medium)
          .backgroundColor('#FFC07C').fontColor('#311B06').enabled(!this.starting)
          .onClick(() => this.doStart())
        Text(this.status).fontSize(13).fontColor('#CCD0D2').textAlign(TextAlign.Center)
          .margin({ top: 16 })
      }.width('100%').padding({ top: 36, bottom: 36, left: 20, right: 20 })
    }.width('100%').height('100%').scrollBar(BarState.Off)
    .padding({ top: this.safeTop, bottom: this.safeBottom })
    .radialGradient({ center: ['42%', '38%'], radius: '78%', colors: [
      ['#362A22', 0], ['#171A1C', 0.52], ['#0C0E10', 1]
    ] })
  }

  @Builder
  header() {
    Row({ space: 10 }) {
      Column({ space: 2 }) {
        Text('FilmViewer').fontSize(19).fontWeight(FontWeight.Bold).fontColor(Palette.TEXT1)
        Text(this.status).fontSize(12).fontColor(Palette.TEXT2).maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      Button('网格')
        .height(44).fontSize(13).fontColor(this.grid ? Palette.ACCENT : Palette.TEXT2)
        .backgroundColor(this.grid ? Palette.ACCENT_SOFT : Color.Transparent)
        .onClick(() => { this.grid = !this.grid; })
      Button('设置').height(44).fontSize(13).backgroundColor(Palette.CHIP_BG).fontColor(Palette.TEXT1)
        .onClick(() => this.settings(true))
    }.width('100%').height(56).padding({ left: 16, right: 12 })
  }

  private setGuide(mode: number): void {
    this.guideChoice = mode;
    this.getUIContext().animateTo({ duration: 300, curve: Curve.EaseInOut }, () => {
      this.guide = mode;
    });
  }

  private guideRatio(): number {
    if (this.guide === 0) return this.viewW / Math.max(1, this.viewH);
    if (this.guide === 1) return 1;
    return this.viewW > this.viewH ? 1.5 : 2 / 3;
  }

  private guideWidth(): number {
    return Math.min(this.viewW, this.viewH * this.guideRatio());
  }

  private guideHeight(): number {
    return Math.min(this.viewH, this.viewW / this.guideRatio());
  }

  @Builder
  frameMask() {
    // Keep the same four opaque panels mounted. Only their dimensions animate.
    Column() {
      Row().width('100%').layoutWeight(1).backgroundColor(Color.Black)
      Row() {
        Column().height('100%').layoutWeight(1).backgroundColor(Color.Black)
        Stack() {
          if (this.grid) {
            Row().height('100%').width(1).backgroundColor('#88FFFFFF').position({ x: '33.33%', y: 0 })
            Row().height('100%').width(1).backgroundColor('#88FFFFFF').position({ x: '66.67%', y: 0 })
            Row().width('100%').height(1).backgroundColor('#88FFFFFF').position({ x: 0, y: '33.33%' })
            Row().width('100%').height(1).backgroundColor('#88FFFFFF').position({ x: 0, y: '66.67%' })
          }
        }.width(this.guideWidth()).height('100%').clip(true)
        Column().height('100%').layoutWeight(1).backgroundColor(Color.Black)
      }.width('100%').height(this.guideHeight())
      Row().width('100%').layoutWeight(1).backgroundColor(Color.Black)
    }.width('100%').height('100%').clip(true).hitTestBehavior(HitTestMode.None)
  }

  @Builder
  finder() {
    Stack() {
      Stack() {
        XComponent({ id: 'prev', type: XComponentType.TEXTURE, controller: this.xCtl })
          .width(this.viewW).height(this.viewH)
          .borderRadius(14).clip(true)
          .onLoad(() => this.onXCompLoad())
        if (this.isNeg && this.framePm !== null) {
          Image(this.framePm)
            .width(this.viewRot === 90 || this.viewRot === 270 ? this.viewH : this.viewW)
            .height(this.viewRot === 90 || this.viewRot === 270 ? this.viewW : this.viewH)
            .objectFit(ImageFit.Cover).rotate({ angle: this.viewRot })
            .colorFilter(new ColorFilter(this.filterMatrix)).interpolation(ImageInterpolation.None)
        }
        if (this.started) {
          this.frameMask()
          Button(this.guide === 0 ? '全幅' : (this.guide === 1 ? '1:1' : '3:2'))
            .height(40).width(56).fontSize(13).padding(0).fontColor('#FFFFFF')
            .backgroundColor('#A0121416').position({ x: Math.max(0, this.viewW - 64), y: 6 })
            .accessibilityText('切换取景画幅')
            .onClick(() => this.setGuide((this.guideChoice + 1) % 3))
          if (this.countdown > 0) {
            Text(String(this.countdown)).fontSize(52).fontWeight(FontWeight.Bold).fontColor('#FFFFFF')
              .backgroundColor('#80000000').borderRadius(40).width(80).height(80).textAlign(TextAlign.Center)
          }
          if (!this.hasWb || !this.isNeg || this.sampling) {
            Row().width('12%').height('12%').borderRadius(4)
              .border({ width: 1.5, color: '#FFD799' }).outline({ width: 1, color: '#80000000' })
          }
          Text((this.isNeg ? (this.mono ? '黑白' : '转正') : '原片') + '   ' + this.zoomCaption())
            .fontSize(12).fontWeight(FontWeight.Medium).fontColor('#FFFFFF')
            .padding({ top: 6, bottom: 6, left: 12, right: 12 })
            .backgroundColor('#A0121416').borderRadius(16).position({ x: 10, y: 10 })
        }
      }.width(this.viewW).height(this.viewH).borderRadius(14).clip(true)
        .gesture(PinchGesture().onActionStart(() => {
          this.pinchStart = this.zoomValue;
        }).onActionUpdate((e: GestureEvent) => {
          if (this.started && !this.capturing) this.pinchZoom(e.scale);
        }))
    }.layoutWeight(1).clip(true)
    .width(this.wide ? undefined : '100%').height(this.wide ? '100%' : undefined)
    .onAreaChange((_old: Area, now: Area) => {
      const w: number = Number(now.width);
      const h: number = Number(now.height);
      if (w > 0 && h > 0 && (Math.abs(w - this.stageW) > 1 || Math.abs(h - this.stageH) > 1)) {
        this.stageW = w;
        this.stageH = h;
        if (this.started) this.resizeViewfinder();
      }
    })
  }

  private dialValue(): number {
    return Math.round(100 * (this.warmthSelected ? this.colorAdj : this.negIntensity));
  }

  private dialLabel(): string {
    const value = this.dialValue();
    return (this.warmthSelected && value > 0 ? '+' : '') + value.toString() + (this.warmthSelected ? '' : '%');
  }

  private moveDial(offset: number): void {
    const next = Math.max(this.warmthSelected ? -100 : 0, Math.min(100,
      Math.round(this.dialStart - offset * 5 / 12)));
    if (next === this.dialValue()) return;
    this.adjust(this.warmthSelected ? this.negIntensity : next / 100,
      this.warmthSelected ? next / 100 : this.colorAdj);
  }

  @Builder
  dialTool(warm: boolean) {
    Button({ type: ButtonType.Circle }) {
      if (this.warmthSelected === warm) {
        Text(this.dialLabel()).fontSize(13).fontWeight(FontWeight.Bold).fontColor(Palette.ACCENT)
      } else {
        Image(warm ? $r('app.media.fv_warmth') : $r('app.media.fv_strength'))
          .width(24).height(24).fillColor(Palette.TEXT1)
      }
    }.width(46).height(46).padding(0)
    .backgroundColor(this.warmthSelected === warm ? Palette.ACCENT_SOFT : Palette.CHIP_BG)
    .border({ width: 1.5, color: this.warmthSelected === warm ? Palette.ACCENT : Palette.CHIP_BORDER })
    .enabled(!warm || !this.mono).opacity(warm && this.mono ? 0.28 : 1)
    .scale({ x: this.warmthSelected === warm ? 1.08 : 1, y: this.warmthSelected === warm ? 1.08 : 1 })
    .animation({ curve: curves.springMotion(0.24, 0.85) })
    .accessibilityText(warm ? '色温' : '转正强度')
    .onClick(() => { this.warmthSelected = warm; })
  }

  @Builder
  adjustment() {
    Column() {
      Text(this.warmthSelected ? '色温' : '转正强度')
        .fontSize(12).fontWeight(FontWeight.Medium).fontColor(Palette.TEXT2).height(22)
      Row({ space: 18 }) {
        this.dialTool(false)
        this.dialTool(true)
        Button(this.mono ? '黑白' : '彩色').width(46).height(46).padding(0).fontSize(13)
          .fontColor(this.mono ? Palette.ON : Palette.TEXT1)
          .backgroundColor(this.mono ? Palette.TEXT1 : Palette.CHIP_BG)
          .accessibilityText(this.mono ? '切换到彩色负片' : '切换到黑白负片')
          .onClick(() => {
            this.mono = !this.mono;
            if (this.mono) this.warmthSelected = false;
            this.adjust(this.negIntensity, this.colorAdj);
          })
      }.height(58)
      Stack() {
        ForEach(this.ticks, (tick: number) => {
          Row().width(1.5).height(tick % 5 === 0 ? 17 : 9).borderRadius(1)
            .backgroundColor(tick === 0 ? Palette.ACCENT : Palette.TEXT2)
            .opacity((!this.warmthSelected && tick < 0) || Math.abs(tick) > 20 ? 0 :
              (tick % 5 === 0 ? 0.9 : 0.4))
            .translate({ x: tick * 12 - this.dialValue() * 12 / 5 })
        }, (tick: number) => tick.toString())
        Row().width(3).height(28).borderRadius(2).backgroundColor(Palette.ACCENT)
      }.width('100%').height(44).clip(true)
      .accessibilityText((this.warmthSelected ? '色温' : '转正强度') + this.dialLabel())
      .gesture(GestureGroup(GestureMode.Exclusive,
        PanGesture({ direction: PanDirection.Horizontal, distance: 2 })
          .onActionStart(() => { this.dialStart = this.dialValue(); })
          .onActionUpdate((e: GestureEvent) => this.moveDial(e.offsetX)),
        TapGesture({ count: 2 }).onAction(() => {
          this.adjust(this.warmthSelected ? this.negIntensity : 1, this.warmthSelected ? 0 : this.colorAdj);
        })
      ))
    }.width('100%')
  }

  @Builder
  controls() {
    GlassDock() {
      Row() {
        Scroll() {
          Row() {
            ForEach(this.presets, (preset: ZoomPreset) => {
              Button(preset.label).height(44).constraintSize({ minWidth: 44 })
                .padding({ left: 10, right: 10 }).fontSize(14).fontWeight(FontWeight.Medium)
                .backgroundColor(Math.abs(this.zoomValue - preset.ratio) < 0.005 ?
                  Palette.ACCENT_SOFT : Color.Transparent)
                .fontColor(Math.abs(this.zoomValue - preset.ratio) < 0.005 ? Palette.ACCENT : Palette.TEXT2)
                .onClick(() => this.applyZoom(preset.ratio))
            }, (preset: ZoomPreset) => preset.ratio.toString())
          }
        }.layoutWeight(1).scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off)
        .align(Alignment.Start).height(44)
        if (this.tuning) {
          Button('重置').height(44).fontSize(13).padding(8)
            .backgroundColor(Color.Transparent).fontColor(Palette.TEXT2)
            .onClick(() => this.adjust(1, 0))
        }
        Button(this.tuning ? '收起' : '调色').height(44).fontSize(14)
          .backgroundColor(Palette.CHIP_BG).fontColor(Palette.TEXT1)
          .onClick(() => this.setTuning(!this.tuning))
      }.width('100%')
      if (this.tuning) {
        this.adjustment()
      }
      Divider().color(Palette.CHIP_BORDER).margin({ top: 8, bottom: 10 })
      Row({ space: 8 }) {
        Button(this.sampling ? '采样中' : (this.hasWb ? '重采样' : '采样'))
          .height(48).layoutWeight(1).padding(4).fontSize(15)
          .fontColor(this.hasWb ? Palette.TEXT1 : Palette.ON)
          .backgroundColor(this.hasWb ? Palette.CHIP_BG : Palette.ACCENT)
          .enabled(!this.sampling && !this.capturing)
          .accessibilityText('采样中央片基').onClick(() => this.requestSample())
        Button({ type: ButtonType.Circle }) {
          Row().width(56).height(56).borderRadius(28)
            .backgroundColor(this.capturing ? Palette.ACCENT : Palette.TEXT1)
            .scale({ x: this.capturing ? 0.78 : 1, y: this.capturing ? 0.78 : 1 })
            .animation({ curve: curves.springMotion(0.25, 0.86) })
        }.width(70).height(70).padding(0).backgroundColor(Color.Transparent)
          .border({ width: 3, color: Palette.TEXT1 })
          .accessibilityText('拍照并保存到相册')
          .enabled(!this.sampling && !this.capturing && this.pending < 2)
          .onClick(() => this.doCapture())
        Button(this.isNeg ? '看原片' : '转正').height(48).layoutWeight(1).padding(4).fontSize(15)
          .backgroundColor(this.isNeg ? Palette.ACCENT_SOFT : Palette.CHIP_BG)
          .fontColor(this.isNeg ? Palette.ACCENT : Palette.TEXT1)
          .enabled(this.hasWb && !this.sampling)
          .onClick(() => this.setNegative(!this.isNeg))
      }.width('100%')
    }
  }

  @Builder
  preferencesPage() {
    Column() {
      Row() {
        Text('设置').fontSize(24).fontWeight(FontWeight.Bold).fontColor(Palette.TEXT1).layoutWeight(1)
        Button('完成').height(44).fontSize(15).backgroundColor(Palette.ACCENT_SOFT)
          .fontColor(Palette.ACCENT).onClick(() => this.settings(false))
      }.width('100%').height(64)
      Scroll() {
        Column({ space: 12 }) {
          Text('外观').fontSize(14).fontColor(Palette.TEXT2)
          Row({ space: 4 }) {
            ForEach([0, 1, 2], (mode: number) => {
              Button(ThemeStore.label(mode)).height(46).fontSize(14).layoutWeight(1).padding(4)
                .backgroundColor(this.themeMode === mode ? Palette.ACCENT : Color.Transparent)
                .fontColor(this.themeMode === mode ? Palette.ON : Palette.TEXT1)
                .onClick(() => {
                  ThemeStore.set(this.getUIContext().getHostContext() as common.UIAbilityContext, mode);
                })
            })
          }.width('100%').padding(4).backgroundColor(Palette.CHIP_BG).borderRadius(28)
          Text('画幅遮罩 · 仅影响取景，保留完整照片').fontSize(14).fontColor(Palette.TEXT2).margin({ top: 12 })
          Row() {
            ForEach(['关闭', '方形 1:1', '135 · 3:2'], (label: string, index: number) => {
              Button(label).height(44).fontSize(13).layoutWeight(1).padding(4)
                .backgroundColor(this.guideChoice === index ? Palette.ACCENT : Color.Transparent)
                .fontColor(this.guideChoice === index ? Palette.ON : Palette.TEXT1)
                .onClick(() => { this.guideChoice = index; })
            })
          }.width('100%').padding(4).backgroundColor(Palette.CHIP_BG).borderRadius(26)
          Text('快门定时').fontSize(14).fontColor(Palette.TEXT2).margin({ top: 12 })
          Row({ space: 4 }) {
            ForEach(['即时', '延时 2 秒'], (label: string, index: number) => {
              Button(label).height(44).fontSize(14).layoutWeight(1).padding(4)
                .backgroundColor(this.delay === (index === 1) ? Palette.ACCENT : Color.Transparent)
                .fontColor(this.delay === (index === 1) ? Palette.ON : Palette.TEXT1)
                .onClick(() => { this.delay = index === 1; })
            })
          }.width('100%').padding(4).backgroundColor(Palette.CHIP_BG).borderRadius(26)
          Text('翻拍提示').fontSize(14).fontColor(Palette.TEXT2).margin({ top: 16 })
          Column({ space: 12 }) {
            Text('把胶片放在均匀的背光上，保持镜头与胶片平行。').fontSize(15).fontColor(Palette.TEXT1).lineHeight(24)
            Text('将画面之间透明的片基对准中央方框，轻点「采样」。更换胶卷或光源后，请重新采样。').fontSize(15).fontColor(Palette.TEXT1).lineHeight(24)
            Text('双指捏合可连续变焦。调色中可切换黑白负片。轻点中央快门拍照并保存。点取景器右上角可直接切换画幅。').fontSize(15).fontColor(Palette.TEXT1).lineHeight(24)
          }.width('100%').alignItems(HorizontalAlign.Start).padding(20).borderRadius(22)
          .backgroundColor(Palette.CHIP_BG)
          Text('FilmViewer   /   2.1.0').fontSize(12).fontColor(Palette.TEXT2).margin({ top: 12 })
        }.width('100%').alignItems(HorizontalAlign.Start).padding({ top: 16, bottom: 30 })
      }.layoutWeight(1).scrollBar(BarState.Off).align(Alignment.Top)
    }.width('100%').height('100%').padding({ left: 20, right: 20, top: this.safeTop, bottom: this.safeBottom })
    .backgroundColor(Palette.BG)
  }

  build() {
    Stack() {
      Column() {
        if (this.started) {
          this.header()
        }
        Flex({ direction: this.wide ? FlexDirection.Row : FlexDirection.Column,
          alignItems: ItemAlign.Center }) {
          this.finder()
          if (this.started) {
            Column() {
              this.controls()
            }.width(this.wide ? 282 : '100%').constraintSize({ maxWidth: 520 })
            .padding({ left: 10, right: 10, top: 4, bottom: 10 })
            .flexShrink(0)
            .gesture(PanGesture({ direction: PanDirection.Vertical, distance: 18 })
              .onActionEnd((e: GestureEvent) => this.setTuning(e.offsetY < 0)))
          }
        }.width('100%').layoutWeight(1)
      }.width('100%').height('100%').padding({ top: this.safeTop, bottom: this.safeBottom })
      .backgroundColor(Palette.BG)
      if (!this.started) {
        this.welcome()
      }
      if (this.showSettings) {
        this.preferencesPage()
      }
    }.width('100%').height('100%')
    .onAreaChange((_old: Area, now: Area) => {
      this.wide = Number(now.width) > Number(now.height) && Number(now.width) >= 540;
      this.readSafeArea();
    })
  }
}
