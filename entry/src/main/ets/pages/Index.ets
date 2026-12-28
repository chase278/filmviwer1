import { GlassKey, LensRail } from '../components/GlassControls';
import { MeterReader } from '../common/MeterReader';
import { FramePlan, GATES, planFrame } from '../common/Meter';
import { MeterPanel, MeterSetup } from '../components/MeterPanel';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { makePresets, ZoomPreset, zoomLabel } from '../common/Zoom';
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
import { KEY_GLASS, KEY_COLOR_MODE, KEY_THEME_MODE, ThemeStore } from '../common/ThemeStore';

const TAG: string = 'FilmViewer';
const DOMAIN: number = 0x0000;

/** 取景框与屏幕的最小留白 */
const VIEW_MARGIN: number = 6;

@Entry
@Component
struct Index {
  @StorageLink(KEY_GLASS) glass: boolean = false;
  @State meter: boolean = false;
  @State changing: boolean = false;
  @State setup: MeterSetup = new MeterSetup();
  @State fixedEV: number | null = null;
  @State liveEV: number | null = null;
  @State measuring: boolean = false;
  @State meterNote: string = '';
  @State baseMM: number = 0;
  @State styleName: string = '';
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
  private resumeCamera: boolean = false;
  @State wide: boolean = false;
  @State colors: ColorSettings = new ColorSettings();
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

  private reframe(): void {
    if (this.cam === null || this.reader === null || !this.meter || this.measuring) return;
    this.clearMeter();
    this.reader.reframe();
    const normal = this.cam.focalSteps.find((z: ZoomPreset) => Math.abs(z.ratio - 1) < 0.01 && z.mm > 0);
    this.baseMM = normal ? normal.mm : 0;
    const requested = this.framePlan(false).zoom;
    if (Math.abs(this.applyZoom(requested, false) - requested) >= 0.004) {
      this.meterNote = '当前镜头无法切换倍率，已按实际视角取景';
    }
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

  private settings(open: boolean): void {
    this.showSettings = open;
    if (open) this.clearTint();
    if (!open) this.setGuide(this.guideChoice);
    if (this.cam !== null) {
      this.cam.filterEnabled = this.isNeg && !open && !this.meter;
      this.cam.ambientEnabled = this.glass && !open;
    }
  }

  onBackPress(): boolean {
    if (this.changing) return true;
    if (this.meter && this.started) {
      this.switchMode(false);
      return true;
    }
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
    this.status = '正在拍摄…';
    this.photoTimer = setTimeout(() => {
      // This output has no request ID. Retire it so a late asset cannot fulfill a retry.
      this.teardown();
      this.status = '拍摄超时，请重新开启相机';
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
    Row({ space: 6 }) {
      Column({ space: 2 }) {
        Text(this.meter ? '胶片测光' : 'FilmViewer').fontSize(19).fontWeight(FontWeight.Bold).fontColor(Palette.TEXT1)
        Text(this.meter ? this.exposureLabel() : this.status).fontSize(12).fontColor(Palette.TEXT2).maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      GlassKey({ label: this.meter ? '翻拍' : '测光', accent: true,
        available: !this.sampling && !this.capturing && this.pending === 0,
        action: () => this.switchMode(!this.meter) }).width(50)
      GlassKey({ label: '网格', accent: this.grid, action: () => { this.grid = !this.grid; } }).width(50)
      if (!this.meter) {
        GlassKey({ label: '设置', action: () => this.settings(true) }).width(50)
      }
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
          if (this.meter) {
            Text('等效约 ' + Math.round(this.framePlan().equivalent) + ' mm' +
              (this.framePlan().limited ? '  ·  超出最广视角' : (this.baseMM > 0 ? '' : '  ·  视角估算')))
              .fontSize(12).fontColor('#FFFFFF').fontWeight(FontWeight.Medium)
              .padding({ top: 6, bottom: 6, left: 12, right: 12 })
              .backgroundColor('#AC111416').borderRadius(16).position({ x: 10, y: 10 })
          } else {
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
            Text((this.isNeg ? (this.colors.isMono() ? '黑白' : '转正') : '原片') + '   ' + this.zoomCaption())
              .fontSize(12).fontWeight(FontWeight.Medium).fontColor('#FFFFFF')
              .padding({ top: 6, bottom: 6, left: 12, right: 12 })
              .backgroundColor('#A0121416').borderRadius(16).position({ x: 10, y: 10 })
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
          selectLens: (z: number) => this.applyZoom(z) }).layoutWeight(1)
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
        GlassKey({ label: this.isNeg ? '看原片' : '转正', keyHeight: 48, textSize: 15, accent: this.isNeg,
          available: this.hasWb && !this.sampling, action: () => this.setNegative(!this.isNeg) }).layoutWeight(1)
      }.width('100%')
    }
  }

  @Builder
  preferencesPage() {
    Column() {
      Row() {
        Text('设置').fontSize(24).fontWeight(FontWeight.Bold).fontColor(Palette.TEXT1).layoutWeight(1)
        GlassKey({ label: '完成', accent: true, keyHeight: 44, textSize: 15, action: () => this.settings(false) }).width(62)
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
          Row({ space: 12 }) {
            Column({ space: 3 }) {
              Text('液态玻璃').fontSize(16).fontWeight(FontWeight.Medium).fontColor(Palette.TEXT1)
              Text(this.glass ? '已开启 · 取景色彩透入面板' : '已关闭 · 优先保证取景流畅')
                .fontSize(12).fontColor(Palette.TEXT2)
            }.layoutWeight(1).alignItems(HorizontalAlign.Start)
            Toggle({ type: ToggleType.Switch, isOn: this.glass })
              .selectedColor(Palette.ACCENT).accessibilityText('液态玻璃')
              .onChange((value: boolean) => {
                ThemeStore.glass(this.getUIContext().getHostContext() as common.UIAbilityContext, value);
              })
          }.width('100%').padding(16).borderRadius(22).backgroundColor(Palette.CHIP_BG)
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
            Text('双指捏合可连续变焦。调色盘左右调色彩，上下调明暗。轻点「浓度」可改调色温或转正强度，左右滑动取景画面或调色盘两侧可切换风格。轻点中央快门拍照并保存。点取景器右上角可直接切换画幅。').fontSize(15).fontColor(Palette.TEXT1).lineHeight(24)
          }.width('100%').alignItems(HorizontalAlign.Start).padding(20).borderRadius(22)
          .backgroundColor(Palette.CHIP_BG)
          Text('胶片测光').fontSize(14).fontColor(Palette.TEXT2).margin({ top: 12 })
          Text('在顶部进入「测光」，先选画幅。点选焦距、ISO、光圈或补偿，左右滑动刻度尺或轻点刻度选档。焦距按镜头上的实际毫米数设置，松手后改变取景。点「光圈优先」可改用快门优先。轻点「测光」在内存中取样并锁定读数，不保存照片。支持实时数据时可切到实时测光。读数来自手机自动曝光，画幅遮罩仅辅助构图。长曝光请查阅胶卷说明。')
            .fontSize(15).fontColor(Palette.TEXT1).lineHeight(24).width('100%')
            .padding(20).borderRadius(22).backgroundColor(Palette.CHIP_BG)
          Text('FilmViewer   /   2.1.0').fontSize(12).fontColor(Palette.TEXT2).margin({ top: 12 })
        }.width('100%').alignItems(HorizontalAlign.Start).padding({ top: 16, bottom: 30 })
      }.layoutWeight(1).scrollBar(BarState.Off).align(Alignment.Top)
    }.width('100%').height('100%').padding({ left: 20, right: 20, top: this.safeTop, bottom: this.safeBottom })
    .backgroundColor(Palette.BG)
  }

  build() {
    Stack() {
      if (this.glass && this.started && this.ambient !== null && !this.showSettings) {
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
                    note: this.meterNote, reframe: () => this.reframe(), measure: () => this.readLight(),
                    toggle: () => { this.fixedEV = this.fixedEV === null ? this.liveEV : null; } })
                } else {
                  this.controls()
                }
              }.width('100%')
            }.scrollBar(BarState.Off).constraintSize({ maxHeight: this.wide ? '100%' : '68%', maxWidth: 520 })
            .width(this.wide ? 310 : '100%')
            .padding({ left: 10, right: 10, top: 4, bottom: 10 })
            .flexShrink(0)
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
      if (this.changing) {
        LoadingProgress().width(38).height(38).color('#FFFFFF').backgroundColor('#80101519').borderRadius(20)
      }
      if (!this.started) {
        this.welcome()
      }
      if (this.showSettings) {
        this.preferencesPage()
      }
    }.width('100%').height('100%').backgroundColor(Palette.BG).clip(true)
    .onAreaChange((_old: Area, now: Area) => {
      this.wide = Number(now.width) > Number(now.height) && Number(now.width) >= 540;
      this.readSafeArea();
    })
  }
}
