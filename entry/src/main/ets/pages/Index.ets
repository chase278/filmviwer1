import { SettingsPanel, SettingsScreen } from '../components/SettingsPanel';
import { FramePicker } from '../components/FramePicker';
import { previewRatio } from '../common/Framing';
import { GlassKey, LensRail, ShutterKey } from '../components/GlassControls';
import { GlassPoint } from '../components/GlassLight';
import { MeterReader } from '../common/MeterReader';
import { FramePlan, GATES, planFrame } from '../common/Meter';
import { MeterPanel, MeterSetup } from '../components/MeterPanel';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { lensCaption, makePresets, ZoomPreset } from '../common/Zoom';
import { image } from '@kit.ImageKit';
import {
  abilityAccessCtrl, common, ConfigurationConstant, PermissionRequestResult
} from '@kit.AbilityKit';
import { curves, display, window, RectShape } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { CameraController, LensEntry } from '../common/CameraController';
import { ImageService } from '../common/ImageService';
import { FilterParams, buildFilterMatrix, identityMatrix } from '../common/FilmFilter';
import { ColorPad, ColorSettings } from '../components/ColorPad';
import { GlassDock, FilmMark } from '../components/GlassPanel';
import {
  Palette, ThemeMode
} from '../common/DesignTokens';
import { KEY_GLASS, KEY_FAST_SAVE, KEY_COLOR_MODE, KEY_THEME_MODE } from '../common/ThemeStore';

const TAG: string = 'FilmViewer';
const DOMAIN: number = 0x0000;

/** 取景框与屏幕的最小留白 */
const VIEW_MARGIN: number = 6;

@Entry
@Component
struct Index {
  @Provide('glassPoint') private light: GlassPoint = new GlassPoint();
  @StorageLink(KEY_GLASS) glass: boolean = false;
  @StorageLink(KEY_FAST_SAVE) fastSave: boolean = false;
  @State meter: boolean = false;
  @State changing: boolean = false;
  @State setup: MeterSetup = new MeterSetup();
  @State fixedEV: number | null = null;
  @State liveEV: number | null = null;
  @State measuring: boolean = false;
  @State meterNote: string = '';
  @State baseMM: number = 0;
  @State styleName: string = '';
  @State private lensNotice: string = '';
  private lensTimer: number = -1;
  @State ambient: image.PixelMap | null = null;
  private tintQueue: image.PixelMap[] = [];
  private editingColor: boolean = false;
  private allowPanelSwipe: boolean = false;
  private styleTimer: number = -1;
  private filmZoom: number = 1;
  private reader: MeterReader | null = null;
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
  private shotFastPixels: number = 0;
  private resumeCamera: boolean = false;
  @State wide: boolean = false;
  @State colors: ColorSettings = new ColorSettings();
  @State guide: number = 0;
  @State guideChoice: number = 0;
  @State nativeRatio: string = '4:3';
  private zoomTimer: number = -1;
  private zoomReadback: number = -1;
  private queuedRatio: number = 1;
  @State delay: boolean = false;
  @State countdown: number = 0;
  @State pending: number = 0;
  private saveIssue: string = '';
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
  @State viewW: number = 360;
  @State viewH: number = 480;
  /** 预览需要额外旋转的角度（0/90/180/270），与取景器保持一致 */
  @State viewRot: number = 0;
  /** 取景器容器实际可用尺寸（由 onAreaChange 更新），用于等比计算取景框 */
  @State stageW: number = 360;
  @State stageH: number = 480;
  @State filterMatrix: number[] = identityMatrix();
  @State tuning: boolean = false;
  /** 二级设置界面是否打开 */
  @State showSettings: boolean = false;
  @State settingsScreen: SettingsScreen = SettingsScreen.Main;
  // Continuous stack depth: camera 0, settings 1, help/about 2.
  @State private pageDepth: number = 0;
  @State private pageWidth: number = 360;
  private sliding: boolean = false;
  private edgeDrag: boolean = false;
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
    this.cam.onAmbient = (tint: image.PixelMap): void => {
      this.tintQueue.push(tint);
      this.ambient = tint;
      if (this.tintQueue.length > 4) this.tintQueue.shift()?.release().catch(() => {});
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
    this.light = new GlassPoint();
    this.endBack(0, true);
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
    this.hideLensNotice();
    this.epoch++;
    this.changing = false;
    this.clearMeter();
    this.reader = null;
    clearTimeout(this.styleTimer);
    this.styleName = '';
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
    this.clearTint();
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

      this.reader = this.meter ? this.makeReader() : null;
      await this.cam.buildSession(rear[idx].device, this.reader);
      if (id !== this.epoch) return;
      this.cam.filterEnabled = this.isNeg && !this.showSettings && !this.meter;
      this.cam.ambientEnabled = this.glass && !this.showSettings;
      this.syncZoom();
      this.presets = makePresets(this.zoomMin, this.zoomMax, this.cam.focalSteps);
      this.resizeViewfinder();
      this.started = true;
      if (this.meter) this.reframe();
      this.status = this.hasWb ? '片基已校准' : '将透明片基对准中央方框';
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      hilog.error(DOMAIN, TAG, 'start failed: %{public}d %{public}s', err.code, err.message);
      if (id === this.epoch) this.status = '启动失败，请重试';
    } finally {
      if (id === this.epoch) this.starting = false;
    }
  }

  private clearMeter(): void {
    this.liveEV = null;
    this.fixedEV = null;
    this.measuring = false;
    this.meterNote = '';
  }

  private makeReader(): MeterReader {
    const source = new MeterReader();
    source.onLive = (ev: number | null) => {
      if (source === this.reader && !this.changing) this.liveEV = ev;
    };
    source.onShot = (ev: number) => {
      if (source !== this.reader) return;
      this.measuring = false;
      this.fixedEV = ev;
      this.meterNote = '';
    };
    source.onFailure = () => {
      if (source !== this.reader) return;
      this.measuring = false;
      this.meterNote = '没有读到完整的曝光参数，请重测';
    };
    source.onTimeout = () => {
      if (source !== this.reader) return;
      this.teardown();
      this.status = '测光超时，请重新开启相机';
    };
    return source;
  }

  private readLight(): void {
    if (this.reader === null || this.measuring || this.changing) return;
    this.meterNote = '';
    this.measuring = true;
    this.reader.measure();
  }

  private exposureLabel(): string {
    const ev = this.fixedEV ?? this.liveEV;
    if (this.measuring) return '正在测光…';
    if (ev === null) return '反射式测光 · 仅供参考';
    return 'EV100  ' + ev.toFixed(1) + (this.fixedEV === null ? '  ·  实时' : '  ·  已锁定');
  }

  private framePlan(includeReadback: boolean = true): FramePlan {
    return planFrame(GATES[this.setup.gate], this.setup.focal, this.baseMM > 0 ? this.baseMM : 24,
      this.zoomMin, this.zoomMax, this.viewW, this.viewH, includeReadback ? this.zoomValue : 0);
  }

  private reframe(notify: boolean = false): void {
    if (this.cam === null || this.reader === null || !this.meter || this.measuring) return;
    this.clearMeter();
    this.reader.reframe();
    const normal = this.cam.focalSteps.find((z: ZoomPreset) => Math.abs(z.ratio - 1) < 0.01 && z.mm > 0);
    this.baseMM = normal ? normal.mm : 0;
    const requested = this.framePlan(false).zoom;
    if (Math.abs(this.applyZoom(requested, false) - requested) >= 0.004) {
      this.meterNote = '当前镜头无法切换倍率，已按实际视角取景';
    }
    const plan = this.framePlan();
    if (plan.limited && !this.meterNote) this.meterNote = '超出最广视角，取景范围比胶片画幅小';
    if (notify) {
      this.showLensNotice('等效约 ' + Math.round(plan.equivalent) + ' mm' +
        (this.baseMM > 0 ? '' : '  ·  视角估算'));
    } else this.hideLensNotice();
  }

  private async switchMode(toMeter: boolean): Promise<void> {
    if (!this.started || this.cam === null || this.changing || this.capturing || this.sampling ||
      this.pending > 0 || toMeter === this.meter) return;
    const id = ++this.epoch;
    clearTimeout(this.zoomTimer);
    clearTimeout(this.zoomReadback);
    clearTimeout(this.styleTimer);
    this.styleName = '';
    this.zoomTimer = -1;
    this.changing = true;
    this.tuning = false;
    this.hideLensNotice();
    if (toMeter) this.filmZoom = this.zoomValue;
    this.clearMeter();
    this.reader = toMeter ? this.makeReader() : null;
    this.framePm = null;
    if (this.rawFrame !== null) this.retire(this.rawFrame);
    this.rawFrame = null;
    try {
      await this.cam.buildSession(this.lenses[this.lensIdx].device, this.reader);
      if (id !== this.epoch) return;
      this.meter = toMeter;
      this.cam.filterEnabled = this.isNeg && !toMeter;
      this.cam.ambientEnabled = this.glass;
      this.syncZoom();
      this.presets = makePresets(this.zoomMin, this.zoomMax, this.cam.focalSteps);
      this.resizeViewfinder();
      if (toMeter) this.reframe();
      else this.applyZoom(this.filmZoom, false);
    } catch (e) {
      if (id !== this.epoch) return;
      this.teardown();
      this.meter = false;
      this.status = '模式切换失败，请重新开启相机';
    } finally {
      if (id === this.epoch) this.changing = false;
    }
  }

  private swipeStyle(offset: number): void {
    if (!this.tuning || this.meter || this.changing || Math.abs(offset) < 28) return;
    this.colors.cycle(offset < 0 ? 1 : -1);
    this.adjust();
    clearTimeout(this.styleTimer);
    this.styleName = this.colors.name();
    this.styleTimer = setTimeout(() => {
      this.getUIContext().animateTo({ duration: 180 }, () => { this.styleName = ''; });
    }, 850);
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
    this.nativeRatio = previewRatio(size[0], size[1]);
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
  private hideLensNotice(): void {
    clearTimeout(this.lensTimer);
    this.lensTimer = -1;
    this.lensNotice = '';
  }

  private showLensNotice(caption: string): void {
    clearTimeout(this.lensTimer);
    this.getUIContext().animateTo({ duration: 110, curve: Curve.EaseOut }, () => { this.lensNotice = caption; });
    this.lensTimer = setTimeout(() => {
      this.getUIContext().animateTo({ duration: 180, curve: Curve.EaseOut }, () => this.hideLensNotice());
    }, 1200);
  }

  // User-selected focal stops only. Neither a pinch nor the asynchronous
  // CameraKit readback should restart the notice.
  private selectLens(ratio: number): number {
    const previous = this.zoomValue;
    const applied = this.applyZoom(ratio);
    const label = lensCaption(this.presets, previous, ratio, applied);
    if (label) {
      const mode = this.isNeg ? (this.colors.isMono() ? '黑白' : '转正') : '原片';
      this.showLensNotice(mode + '   ' + label);
    }
    return applied;
  }

  private applyZoom(ratio: number, smooth: boolean = true): number {
    clearTimeout(this.zoomTimer);
    this.zoomTimer = -1;
    if (this.cam === null || !this.started || this.capturing) return this.zoomValue;
    const target = Math.max(this.zoomMin, Math.min(this.zoomMax, ratio));
    if (Math.abs(target - this.zoomValue) < 0.004) return this.zoomValue;
    if (!this.cam.setZoom(target, smooth)) {
      this.status = '当前镜头不支持该倍率';
      this.zoomValue = this.cam.readZoom();
      return this.zoomValue;
    }
    this.zoomValue = target;
    clearTimeout(this.zoomReadback);
    this.zoomReadback = setTimeout(() => {
      if (this.cam !== null && this.started) this.zoomValue = this.cam.readZoom();
    }, smooth ? 800 : 150);
    return this.zoomValue;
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

  private clearTint(): void {
    this.ambient = null;
    for (const pm of this.tintQueue) pm.release().catch(() => {});
    this.tintQueue = [];
  }

  private openSettings(screen: SettingsScreen): void {
    if (this.sliding || this.edgeDrag) return;
    this.hideLensNotice();
    if (screen === SettingsScreen.Main) {
      if (this.showSettings) return;
      this.showSettings = true;
      // Keep the last tiny color texture to avoid a flash in the departing viewfinder.
      if (this.cam !== null) {
        this.cam.filterEnabled = false;
        this.cam.ambientEnabled = false;
      }
    } else if (!this.showSettings || this.settingsScreen !== SettingsScreen.Main) {
      return;
    }
    this.settingsScreen = screen;
    this.slideTo(this.stackDepth());
  }

  private stackDepth(): number {
    return this.settingsScreen === SettingsScreen.Main ? 1 : 2;
  }

  private popSettings(): void {
    if (this.showSettings && !this.sliding && !this.edgeDrag) this.slideTo(this.stackDepth() - 1);
  }

  private slideTo(target: number): void {
    this.sliding = true;
    const distance = Math.abs(target - this.pageDepth);
    if (target === 0 && this.guideChoice !== this.guide) this.setGuide(this.guideChoice);
    // Keep both pages and their scroll positions alive until the outgoing page
    // is fully off-screen. One progress value drives the headers, dimming and content.
    this.getUIContext().animateTo({
      duration: Math.round(135 + 205 * distance),
      curve: curves.cubicBezierCurve(0.24, 0.78, 0.24, 1),
      onFinish: () => {
        this.sliding = false;
        if (target < 2) this.settingsScreen = SettingsScreen.Main;
        if (target !== 0) return;
        this.showSettings = false;
        if (!this.glass) this.clearTint();
        if (this.cam !== null) {
          this.cam.filterEnabled = this.isNeg && !this.meter;
          this.cam.ambientEnabled = this.glass;
        }
      }
    }, () => { this.pageDepth = target; });
  }

  private dragBack(dx: number): void {
    if (this.edgeDrag) {
      this.pageDepth = this.stackDepth() - Math.max(0, Math.min(1, dx / this.pageWidth));
    }
  }

  private endBack(velocity: number, cancel: boolean): void {
    if (!this.edgeDrag) return;
    this.edgeDrag = false;
    const depth = this.stackDepth();
    const progress = depth - this.pageDepth;
    const pop = !cancel && velocity > -450 && (progress > 0.38 || (progress > 0.06 && velocity > 650));
    this.slideTo(pop ? depth - 1 : depth);
  }

  onBackPress(): boolean {
    if (this.changing) return true;
    if (this.meter && this.started) {
      this.switchMode(false);
      return true;
    }
    if (this.showSettings) {
      this.popSettings();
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
      this.adjust();
      this.setNegative(true);
      this.status = '片基已校准，已转正';
    } catch (e) {
      if (id === this.epoch) this.status = '请对准透光的空白片基重试';
    } finally {
      pm.release().catch(() => {});
      if (id === this.epoch) this.sampling = false;
    }
  }

  private adjust(): void {
    this.params.mono = this.colors.isMono();
    this.params.intensity = this.colors.intensity / 100;
    this.params.colorAdj = this.colors.warmth / 100;
    this.params.tone = this.colors.tone / 100;
    this.params.tint = this.colors.tint / 100;
    this.params.color = this.colors.color / 100;
    this.params.strength = this.colors.strength / 100;
    this.filterMatrix = buildFilterMatrix(this.params);
  }

  private setNegative(enabled: boolean): void {
    if (!this.hasWb || this.cam === null) return;
    this.hideLensNotice();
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
    if (this.changing || this.meter) return;
    this.styleName = '';
    clearTimeout(this.styleTimer);
    if (!this.hasWb) {
      this.status = '请先采样透明片基';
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
    this.shotFastPixels = this.fastSave ? this.cam.photoPixels : 0;
    this.status = '正在拍摄…';
    this.photoTimer = setTimeout(() => {
      // This output has no request ID. Retire it so a late asset cannot fulfill a retry.
      this.teardown();
      this.status = '拍摄超时，请重新开启相机';
    }, 12000);
    this.cam.capture();
  }

  private async onPhotoReady(asset: photoAccessHelper.PhotoAsset): Promise<void> {
    if (this.imgSvc === null || this.photoTimer === -1) return;
    clearTimeout(this.photoTimer);
    this.photoTimer = -1;
    const id: number = this.epoch;
    const service: ImageService = this.imgSvc;
    const matrix: number[] | null = this.shotMatrix;
    const start: number = this.shotStart;
    const ready: number = Date.now();
    if (this.pending === 0) this.saveIssue = '';
    this.pending++;
    this.capturing = false;
    this.status = this.pending > 1 ? '正在保存 2 张照片…' : '保存中，可继续拍摄';
    try {
      const ok = await service.saveShot(asset, matrix, this.shotFastPixels);
      hilog.info(DOMAIN, TAG, 'saved filter=%{public}d capture=%{public}d total=%{public}d ms',
        matrix === null ? 0 : 1, ready - start, Date.now() - start);
      if (id === this.epoch && !ok && !this.saveIssue) this.saveIssue = '转正失败，已保留原片';
    } catch (e) {
      const error = e as BusinessError;
      hilog.error(DOMAIN, TAG, 'gallery save failed %{public}d', error.code);
      if (id === this.epoch) this.saveIssue = '保存失败，请检查相册授权和存储空间';
    } finally {
      this.pending--;
      if (id === this.epoch && !this.capturing) {
        this.status = this.saveIssue || (this.pending > 0 ? '保存中，可继续拍摄' : '已保存到相册');
      }
    }
  }

  @Builder
  welcome() {
    Scroll() {
      Column() {
        FilmMark({ illuminated: this.glass })
        Text('FilmViewer').fontSize(38).fontWeight(FontWeight.Bold).letterSpacing(-1)
          .fontColor('#FFF9F0').margin({ top: 30 })
        Text('胶片取景器').fontSize(16).fontColor('#E5D8C8').letterSpacing(4)
          .margin({ top: 6, bottom: 44 })
        if (this.glass) {
          GlassKey({ label: this.starting ? '正在启动…' : '开启相机', primary: true, available: !this.starting,
            textSize: 17, keyHeight: 54, action: () => this.doStart() }).width(208)
        } else {
          Button(this.starting ? '正在启动…' : '开启相机')
            .width(208).height(54).fontSize(17).fontWeight(FontWeight.Medium)
            .backgroundColor('#FFC07C').fontColor('#311B06').enabled(!this.starting)
            .onClick(() => this.doStart())
        }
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
    Row({ space: 6 }) {
      Column({ space: 2 }) {
        Text(this.meter ? '胶片测光' : 'FilmViewer').fontSize(19).fontWeight(FontWeight.Bold).fontColor(Palette.TEXT1)
        Text(this.meter ? this.exposureLabel() : this.status).fontSize(12).fontColor(Palette.TEXT2).maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      GlassKey({ label: this.meter ? '翻拍' : '测光', accent: true, isToolbarKey: true,
        available: !this.sampling && !this.capturing && this.pending === 0,
        action: () => this.switchMode(!this.meter) }).width(50)
      GlassKey({ label: '网格', isToolbarKey: true, accent: this.grid, action: () => { this.grid = !this.grid; } }).width(50)
      if (!this.meter) {
        GlassKey({ label: '设置', isToolbarKey: true, action: () => this.openSettings(SettingsScreen.Main) }).width(50)
      }
    }.width('100%').height(56).padding({ left: 16, right: 12 })
      .onTouch((event: TouchEvent) => { if (this.glass) this.light = new GlassPoint(event); })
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
    if (this.meter) return this.framePlan().width;
    return Math.min(this.viewW, this.viewH * this.guideRatio());
  }

  private guideHeight(): number {
    if (this.meter) return this.framePlan().height;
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
          .onLoad(() => this.onXCompLoad())
        if (!this.meter && this.isNeg && this.framePm !== null) {
          Image(this.framePm)
            .width(this.viewRot === 90 || this.viewRot === 270 ? this.viewH : this.viewW)
            .height(this.viewRot === 90 || this.viewRot === 270 ? this.viewW : this.viewH)
            .objectFit(ImageFit.Cover).rotate({ angle: this.viewRot })
            .colorFilter(new ColorFilter(this.filterMatrix)).interpolation(ImageInterpolation.None)
        }
        if (this.started) {
          this.frameMask()
          if (this.lensNotice.length > 0) {
            Text(this.lensNotice).fontSize(12).fontColor('#FFFFFF').fontWeight(FontWeight.Medium)
              .maxLines(1).minFontSize(10).maxFontSize(12)
              .constraintSize({ maxWidth: Math.max(1, this.viewW - (this.meter ? 20 : 98)) })
              .padding({ top: 6, bottom: 6, left: 12, right: 12 })
              .backgroundColor('#AC111416').borderRadius(16).position({ x: 10, y: 12 })
              .hitTestBehavior(HitTestMode.None).transition(TransitionEffect.OPACITY)
          }
          if (!this.meter) {
            FramePicker({ selected: this.guideChoice, nativeRatio: this.nativeRatio,
              camera: this.cam, viewW: this.viewW, viewH: this.viewH,
              guideW: this.guideWidth(), guideH: this.guideHeight(), rotation: this.viewRot, grid: this.grid,
              filter: this.isNeg ? this.filterMatrix : identityMatrix(), opening: () => this.hideLensNotice(),
              selectFrame: (mode: number) => this.setGuide(mode) })
              .position({ x: Math.max(0, this.viewW - 78), y: 6 })
            if (this.countdown > 0) {
              Text(String(this.countdown)).fontSize(52).fontWeight(FontWeight.Bold).fontColor('#FFFFFF')
                .backgroundColor('#80000000').borderRadius(40).width(80).height(80).textAlign(TextAlign.Center)
            }
            if (!this.hasWb || !this.isNeg || this.sampling) {
              Row().width('12%').height('12%').borderRadius(4)
                .border({ width: 1.5, color: '#FFD799' }).outline({ width: 1, color: '#80000000' })
            }
            if (this.tuning && this.styleName.length > 0) {
              Text(this.styleName).fontSize(16).fontWeight(FontWeight.Medium).fontColor(Color.White)
                .padding({ left: 18, right: 18, top: 10, bottom: 10 }).borderRadius(24)
                .backgroundColor('#B00C1014').hitTestBehavior(HitTestMode.None)
                .transition(TransitionEffect.OPACITY)
            }
          }
        }
      }.width(this.viewW).height(this.viewH)
        .clipShape(new RectShape({ width: this.viewW, height: this.viewH, radius: 14 }))
        .parallelGesture(PanGesture({ direction: PanDirection.Vertical, distance: 18 })
          .onActionEnd((e: GestureEvent) => {
            if (this.meter || !this.hasWb || Math.abs(e.offsetY) < Math.abs(e.offsetX)) return;
            if (this.tuning && e.offsetY > 26) this.setTuning(false);
            else if (!this.tuning && e.offsetY < -26) this.setTuning(true);
          }))
        .parallelGesture(PanGesture({ direction: PanDirection.Horizontal, fingers: 1, distance: 18 })
          .onActionEnd((e: GestureEvent) => this.swipeStyle(e.offsetX)))
        .gesture(PinchGesture().onActionStart(() => {
          this.hideLensNotice();
          this.pinchStart = this.zoomValue;
        }).onActionUpdate((e: GestureEvent) => {
          if (this.started && !this.meter && !this.capturing) this.pinchZoom(e.scale);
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

  @Builder
  controls() {
    GlassDock() {
      Row({ space: 6 }) {
        LensRail({ steps: this.presets, ratio: this.zoomValue, available: !this.capturing && !this.sampling,
          selectLens: (z: number) => this.selectLens(z) }).layoutWeight(1)
        if (this.tuning) {
          GlassKey({ label: '重置', keyHeight: 40, action: () => {
            this.colors = new ColorSettings();
            this.styleName = '';
            this.adjust();
          } }).width(48)
        }
        GlassKey({ label: this.tuning ? '收起' : '调色', accent: this.tuning, keyHeight: 40, textSize: 14,
          action: () => this.setTuning(!this.tuning) }).width(62)
      }.width('100%')
      if (this.tuning) {
        ColorPad({ model: this.colors, changed: () => this.adjust(), swipe: (dx: number) => this.swipeStyle(dx),
          editing: (active: boolean) => { this.editingColor = active; } })
      }
      Divider().color(Palette.CHIP_BORDER).margin({ top: 8, bottom: 10 })
      Row({ space: 8 }) {
        GlassKey({ label: this.sampling ? '采样中' : (this.hasWb ? '重采样' : '采样'),
          keyHeight: 48, textSize: 15, primary: !this.hasWb, available: !this.sampling && !this.capturing,
          hint: '采样中央片基', action: () => this.requestSample() }).layoutWeight(1)
        ShutterKey({ capturing: this.capturing, available: !this.sampling && this.pending < 2,
          action: () => this.doCapture() })
        GlassKey({ label: this.isNeg ? '看原片' : '转正', keyHeight: 48, textSize: 15, accent: this.isNeg,
          available: this.hasWb && !this.sampling, action: () => this.setNegative(!this.isNeg) }).layoutWeight(1)
      }.width('100%')
    }
  }

  @Builder
  cameraPage() {
    Stack() {
      if (this.glass && this.started && this.ambient !== null) {
        // Same center, size, rotation and field of view as the finder. Only edge colors
        // are extended into the margins. A second cropped view would break alignment.
        Stack() {
          Image(this.ambient)
            .width(this.viewRot === 90 || this.viewRot === 270 ? this.viewH : this.viewW)
            .height(this.viewRot === 90 || this.viewRot === 270 ? this.viewW : this.viewH)
            .rotate({ angle: this.viewRot }).objectFit(ImageFit.Fill).interpolation(ImageInterpolation.Low)
            .colorFilter(new ColorFilter(this.isNeg && !this.meter ? this.filterMatrix : identityMatrix()))
        }.width(this.viewW).height(this.viewH)
          .scale({ x: 5, y: 5 })
          .position({ x: (this.stageW - this.viewW) / 2, y: this.safeTop + 56 + (this.stageH - this.viewH) / 2 })
          .opacity(this.isDarkTheme() ? 0.36 : 0.34).hitTestBehavior(HitTestMode.None)
      }
      if (this.glass && this.started) {
        // Keep the warm and cool reflections behind the camera texture and outside the filter.
        Row().width(230).height(170).position({ x: -34, y: this.safeTop - 60 })
          .radialGradient({ center: ['50%', '50%'], radius: 85,
            colors: [[this.isDarkTheme() ? '#4FC06A24' : '#77FFB668', 0], ['#00FFB668', 1]] })
          .hitTestBehavior(HitTestMode.None)
        Row().width(204).height(204).align(Alignment.BottomEnd)
          .markAnchor({ x: '75%', y: '76%' }).position({ x: '100%', y: '100%' })
          .radialGradient({ center: ['50%', '50%'], radius: 100,
            colors: [[this.isDarkTheme() ? '#6E16879A' : '#9661CDDA', 0], ['#0061CDDA', 1]] })
          .hitTestBehavior(HitTestMode.None)
      }
      Column() {
        if (this.started) {
          this.header()
        }
        Flex({ direction: this.wide ? FlexDirection.Row : FlexDirection.Column,
          alignItems: ItemAlign.Center }) {
          this.finder()
          if (this.started) {
            Scroll() {
              Column() {
                if (this.meter) {
                  MeterPanel({ setup: this.setup, reading: this.fixedEV ?? this.liveEV,
                    live: this.liveEV !== null, locked: this.fixedEV !== null, busy: this.measuring,
                    note: this.meterNote, reframe: (lens: boolean) => this.reframe(lens), measure: () => this.readLight(),
                    toggle: () => { this.fixedEV = this.fixedEV === null ? this.liveEV : null; } })
                } else {
                  this.controls()
                }
              }.width('100%')
            }.scrollBar(BarState.Off).constraintSize({ maxHeight: this.wide ? '100%' : '68%', maxWidth: 520 })
            .width(this.wide ? 310 : '100%')
            .padding({ left: 10, right: 10, top: 4, bottom: 10 })
            .flexShrink(0)
            .onTouch((event: TouchEvent) => { if (this.glass) this.light = new GlassPoint(event); })
            .parallelGesture(PanGesture({ direction: PanDirection.Vertical, distance: 18 })
              .onActionStart(() => { this.allowPanelSwipe = !this.editingColor && !this.meter && !this.changing; })
              .onActionEnd((e: GestureEvent) => {
                if (!this.allowPanelSwipe || this.editingColor || this.meter ||
                  Math.abs(e.offsetY) < Math.abs(e.offsetX)) return;
                if (!this.tuning && e.offsetY < -26) this.setTuning(true);
                else if (this.tuning && e.offsetY > 26) this.setTuning(false);
              }))
          }
        }.width('100%').layoutWeight(1)
      }.width('100%').height('100%').padding({ top: this.safeTop, bottom: this.safeBottom })
      .enabled(!this.changing)
      .accessibilityLevel(this.showSettings ? 'no-hide-descendants' : 'auto')
      if (this.changing) {
        LoadingProgress().width(38).height(38).color('#FFFFFF').backgroundColor('#80101519').borderRadius(20)
      }
      if (!this.started) {
        this.welcome()
      }
    }.width('100%').height('100%').backgroundColor(Palette.BG).clip(true)
      .translate({ x: -0.27 * this.pageWidth * Math.min(1, this.pageDepth) })
      .hitTestBehavior(this.showSettings ? HitTestMode.Block : HitTestMode.Default)
  }

  @Builder
  settingsLayer(screen: SettingsScreen, level: number) {
    // The previous page travels a shorter distance, with a restrained edge shadow.
    Row().width('100%').height('100%').backgroundColor('#27000000')
      .opacity(Math.max(0, Math.min(1, this.pageDepth - level + 1)))
      .hitTestBehavior(HitTestMode.Block)
    Stack() {
      SettingsPanel({ screen: screen, nativeRatio: this.nativeRatio, guide: $guideChoice, delay: $delay, topInset: this.safeTop,
        bottomInset: this.safeBottom, dark: this.isDarkTheme(), tint: this.ambient,
        push: (to: SettingsScreen) => this.openSettings(to), goBack: () => this.popSettings() })
    }.width('100%').height('100%').backgroundColor(Palette.BG)
      .shadow({ radius: 12, color: '#21000000', offsetX: -3 })
      .translate({ x: this.pageWidth * (level - this.pageDepth) * (this.pageDepth > level ? 0.27 : 1) })
      .accessibilityLevel(this.stackDepth() === level ? 'auto' : 'no-hide-descendants')
  }

  build() {
    Stack() {
      this.cameraPage()
      if (this.showSettings) {
        Stack() {
          this.settingsLayer(SettingsScreen.Main, 1)
          if (this.settingsScreen !== SettingsScreen.Main) {
            this.settingsLayer(this.settingsScreen, 2)
          }
        }.width('100%').height('100%')
          .parallelGesture(PanGesture({ direction: PanDirection.Horizontal, distance: 5 })
            .onActionStart((e: GestureEvent) => {
              const finger = e.fingerList[0];
              // The selector tracks begin further in. Scrolling and scrubbing never pop the page.
              this.edgeDrag = !this.sliding && !!finger && finger.localX - e.offsetX <= 30 && e.offsetX > 0;
              this.dragBack(e.offsetX);
            })
            .onActionUpdate((e: GestureEvent) => this.dragBack(e.offsetX))
            .onActionEnd((e: GestureEvent) => this.endBack(e.velocityX, false))
            .onActionCancel(() => this.endBack(0, true)))
      }
    }.width('100%').height('100%').backgroundColor(Palette.BG).clip(true)
    .onAreaChange((_old: Area, now: Area) => {
      this.pageWidth = Math.max(1, Number(now.width));
      this.wide = Number(now.width) > Number(now.height) && Number(now.width) >= 540;
      this.readSafeArea();
    })
  }
}
