import { image } from '@kit.ImageKit';
import {
  abilityAccessCtrl, common, ConfigurationConstant, PermissionRequestResult
} from '@kit.AbilityKit';
import { curves, display, window } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { camera } from '@kit.CameraKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { CameraController, LensEntry, ZoomPreset } from '../common/CameraController';
import { ImageService } from '../common/ImageService';
import { FilterParams, buildFilterMatrix, identityMatrix } from '../common/FilmFilter';
import { GlassPanel, GlassChip } from '../components/GlassPanel';
import {
  GlassLevel, Palette, Radius, Space, Font, ThemeMode
} from '../common/DesignTokens';
import { KEY_COLOR_MODE, KEY_THEME_MODE, ThemeStore } from '../common/ThemeStore';

const TAG: string = 'FilmViewer';
const DOMAIN: number = 0x0000;

/** 取景框与屏幕的最小留白 */
const VIEW_MARGIN: number = 12;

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
  /** 正在被采样持有的帧：回收队列必须跳过它，否则异步采样会读到已释放的内存 */
  private pinned: image.PixelMap | null = null;

  @State starting: boolean = false;
  /** 镜头切换中：期间禁用拍摄与采样，避免操作已释放的会话 */
  @State switching: boolean = false;
  @State isNeg: boolean = false;
  @State sampling: boolean = false;
  @State capturing: boolean = false;
  @State hasWb: boolean = false;
  @State status: string = '准备就绪';
  @State lenses: Array<LensEntry> = [];
  @State lensIdx: number = -1;
  @State zoomValue: number = 1;
  @State zoomMin: number = 1;
  @State zoomMax: number = 5;
  @State negIntensity: number = 1;
  @State colorAdj: number = 0;
  @State wbR: number = 1;
  @State wbG: number = 1;
  @State wbB: number = 1;
  @State viewW: number = 360;
  @State viewH: number = 480;
  /** 预览需要额外旋转的角度（0/90/180/270），与取景器保持一致 */
  @State viewRot: number = 0;
  /** 取景器容器实际可用尺寸（由 onAreaChange 更新），用于等比计算取景框 */
  @State stageW: number = 360;
  @State stageH: number = 480;
  @State filterMatrix: number[] = identityMatrix();
  /**
   * 调色面板展开进度：0 完全收起 → 1 完全展开。
   *
   * 不用布尔值 + if/else：结构增删只能靠 transition 做「出现/消失」，
   * 面板无法跟随手指连续变化，手感是「点一下弹出来」而不是「推上去」。
   * 改成常驻节点 + 高度连续驱动，拖动时 1:1 跟手，松手后弹簧吸附。
   */
  @State tuneProgress: number = 0;
  /** 手势起点时的进度，用于叠加位移 */
  private tuneStart: number = 0;
  /** 触摸起点（displayY，vp） */
  private tuneStartY: number = 0;
  private tuneDragging: boolean = false;
  /** 最近一次 Move 的时间与位移，用于估算松手速度（vp/s） */
  private tuneLastT: number = 0;
  private tuneLastDy: number = 0;
  private tuneVel: number = 0;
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

    // 每帧：CPU 零像素循环，PixelMap 交给 GPU 着色器按矩阵变色
    this.cam.onFrame = (pm: image.PixelMap): void => {
      // 旧帧不能立刻归还/释放：Image 组件可能仍在渲染它，
      // 必须等新帧真正上屏后再处理，否则悬垂引用会闪退。
      const old: image.PixelMap | null = this.rawFrame;
      this.rawFrame = pm;
      this.framePm = pm;
      if (old !== null) {
        this.retire(old);
      }
    };
    // 拍照：全分辨率原图
    this.cam.onPhoto = (pm: image.PixelMap): void => {
      this.onPhotoReady(pm);
    };
  }

  /**
   * 延迟回收 PixelMap：排队到待回收队列，由后续帧回调或页面销毁时统一处理。
   * 直接 release/复用正在被 Image 渲染的 PixelMap 会造成悬垂引用。
   *
   * 队列长度取 3：Image 组件最多持有当前帧与上一帧，
   * 再留一帧余量覆盖渲染线程的异步提交。
   */
  private retire(pm: image.PixelMap): void {
    this.retired.push(pm);
    // 保留最近若干帧的缓冲，避免回收过快；超出部分才真正归还
    while (this.retired.length > 3) {
      const victim: image.PixelMap | undefined = this.retired.shift();
      // 正在采样的帧不能动：异步采样期间新帧会把它挤进回收队列
      if (victim !== undefined && victim !== this.pinned) {
        this.dispose(victim);
      } else if (victim !== undefined) {
        // 重新排队，等采样结束后再处理
        this.retired.push(victim);
        break;
      }
    }
  }

  /**
   * 处理一个不再被 UI 使用的帧。
   * 优先归还给相机控制器的复用池（省掉下帧的纹理分配），
   * 池满或相机已释放时才真正 release。
   */
  private dispose(pm: image.PixelMap): void {
    if (this.cam !== null) {
      this.cam.recyclePixelMap(pm);
    } else {
      pm.release().catch(() => {
      });
    }
  }

  /** 释放回收队列中已不再被钉住的帧 */
  private drainRetired(): void {
    const keep: Array<image.PixelMap> = [];
    for (const pm of this.retired) {
      if (pm === this.pinned) {
        keep.push(pm);
      } else {
        this.dispose(pm);
      }
    }
    this.retired = keep;
  }

  aboutToDisappear(): void {
    this.teardown();
  }

  onPageShow(): void {
    if (this.surfId.length > 0 && !this.started && !this.starting) {
      this.doStart();
    }
  }

  onPageHide(): void {
    this.teardown();
  }

  onXCompLoad(): void {
    this.surfId = this.xCtl.getXComponentSurfaceId();
    if (this.cam !== null) {
      this.cam.setSurfaceId(this.surfId);
    }
  }

  private teardown(): void {
    if (this.cam !== null) {
      this.cam.release();
    }
    this.started = false;
    // 重置进行中的操作标记：回到前台时不能卡在「切换中/拍摄中」
    this.starting = false;
    this.switching = false;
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
    this.pinned = null;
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
    this.starting = true;
    this.status = '正在请求相机权限…';
    try {
      if (!(await this.ensurePermission())) {
        this.status = '相机权限被拒绝';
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
      this.syncZoom();
      this.resizeViewfinder();
      this.started = true;
      this.status = rear[idx].label + ' · 实时预览';
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      hilog.error(DOMAIN, TAG, 'start failed: %{public}d %{public}s', err.code, err.message);
      this.status = '启动失败，请重试';
    } finally {
      this.starting = false;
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

  /**
   * 按预览在当前屏幕旋转下的真实宽高比，在可用区域内等比计算取景框尺寸。
   *
   * 预览流按传感器朝向产出（横向），竖屏时画面会被旋转 90°，
   * 必须用旋转后的宽高比，否则竖向画面会被压进横向框里（预览被压扁）。
   * 可用区域来自容器的实际布局（onAreaChange），因此折叠屏展开、
   * 横竖屏切换、分屏都能自适应。
   */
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
    // surface 必须与旋转后的显示尺寸一致，否则相机把横向帧铺进竖向 surface 会变形
    this.xCtl.setXComponentSurfaceRect({
      surfaceWidth: size[0],
      surfaceHeight: size[1]
    });
    hilog.info(DOMAIN, TAG,
      'viewfinder: stream=%{public}dx%{public}d display=%{public}dx%{public}d box=%{public}dx%{public}d',
      this.cam.prevW, this.cam.prevH, size[0], size[1], this.viewW, this.viewH);
  }

  // ── 镜头与变焦 ──────────────────────────────────────────
  async switchLens(idx: number): Promise<void> {
    if (this.cam === null || idx < 0 || idx >= this.lenses.length || idx === this.lensIdx) {
      return;
    }
    const prev: number = this.lensIdx;
    this.status = '切换镜头…';
    this.switching = true;
    try {
      await this.cam.buildSession(this.lenses[idx].device);
      // 成功后才提交选中态，避免失败时 UI 显示一个并未生效的镜头
      this.lensIdx = idx;
      this.syncZoom();
      this.resizeViewfinder();
      this.started = true;
      this.status = this.lenses[idx].label + ' · 实时预览';
    } catch (e) {
      this.lensIdx = prev;
      this.status = '镜头切换失败，已恢复原镜头';
    } finally {
      this.switching = false;
    }
  }

  /**
   * 变焦预设。
   *
   * 只给「原生倍率」：要么是探测到的真实物理镜头切换点，
   * 要么探测不到时退回到三个基础档 0.6x / 1x / 3x。
   * 不再提供 10x、100x 这类纯数字变焦 —— 它们只是把画面裁切放大，
   * 对翻拍胶片毫无价值，还会让胶囊挤满面板。
   *
   * 探测原理：逻辑相机把多颗物理镜头包装成连续变焦范围，
   * 但 getFocalLength() 只返回当前物理镜头的真实焦距，跨过切换点会阶跃。
   * 若整段变焦范围焦距恒定（如本机恒为 5.75mm），说明系统未暴露镜头切换，
   * 此时按基础档处理。
   */
  private zoomPresets(): Array<ZoomPreset> {
    const arr: Array<ZoomPreset> = [];
    if (this.lensIdx < 0 || this.lensIdx >= this.lenses.length) {
      arr.push({ label: '1x', ratio: 1 });
      return arr;
    }
    const lo: number = this.zoomMin;
    const hi: number = this.zoomMax;
    const picked: Array<number> = [];

    // 探测到两个及以上焦距阶跃，才认为拿到了真实的原生倍率
    const steps: Array<ZoomPreset> = this.cam !== null ? this.cam.focalSteps : [];
    if (steps.length >= 2) {
      for (const s of steps) {
        if (s.ratio >= lo - 0.01 && s.ratio <= hi + 0.01 &&
          !picked.some((p: number): boolean => Math.abs(p - s.ratio) < 0.05)) {
          picked.push(s.ratio);
        }
      }
    }

    // 探测不到（焦距恒定）或档位太少：退回基础三档
    if (picked.length < 2) {
      picked.length = 0;
      const basic: Array<number> = [0.6, 1, 3];
      for (const r of basic) {
        if (r >= lo - 0.01 && r <= hi + 0.01) {
          picked.push(r);
        }
      }
    }

    // 兜底：基础三档全被范围排除时，至少保证有 1x 可用
    if (picked.length === 0) {
      picked.push(Math.min(Math.max(1, lo), hi));
    }
    picked.sort((a: number, b: number): number => a - b);

    // 探测档位过多时抽稀，但始终保留 1x
    let list: Array<number> = picked;
    const MAX: number = 5;
    if (list.length > MAX) {
      const thinned: Array<number> = [list[0]];
      const step: number = (list.length - 1) / (MAX - 1);
      for (let i = 1; i < MAX - 1; i++) {
        thinned.push(list[Math.round(i * step)]);
      }
      thinned.push(list[list.length - 1]);
      if (lo <= 1 && hi >= 1 && !thinned.some((r: number): boolean => Math.abs(r - 1) < 0.05)) {
        let replaceIdx: number = -1;
        let best: number = Number.MAX_VALUE;
        for (let i = 1; i < thinned.length - 1; i++) {
          const d: number = Math.abs(thinned[i] - 1);
          if (d < best) {
            best = d;
            replaceIdx = i;
          }
        }
        if (replaceIdx >= 0) {
          thinned[replaceIdx] = 1;
        } else {
          thinned.splice(1, 0, 1);
        }
        thinned.sort((a: number, b: number): number => a - b);
      }
      list = thinned;
    }

    for (const r of list) {
      const label: string = Number.isInteger(r) ? r + 'x' : r.toFixed(1) + 'x';
      arr.push({ label: label, ratio: r });
    }
    return arr;
  }

  private applyZoom(ratio: number): void {
    if (this.cam === null) {
      return;
    }
    this.cam.setZoom(ratio);
    this.zoomValue = ratio;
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

  // ── 调色面板：跟手拖拽 + 弹簧吸附 ────────────────────────
  //
  // 官方接口要点（PanGesture / springMotion 文档）：
  //   1. distance 是「识别阈值」，不是手感参数。官方明确建议不要设大，
  //      否则「滑动不跟手、响应时延大」。这里取 5vp（默认档）。
  //   2. onActionUpdate 里必须直接赋值状态，不能套动画 —— 拖动过程一旦
  //      走动画，面板就会滞后于手指。
  //   3. 松手用 springMotion 吸附：新动画会自动继承上一个 springMotion
  //      动画的当前值与速度，所以拖到一半松手不会跳变。
  //   4. 用 velocityY 判方向：轻扫即展开/收起，不必拖过一半。

  /** 调色面板内容高度（两行滑块 + 内边距） */
  private readonly TUNE_H: number = 108;
  /** 展开时额外让出的间距，与外层 Column 的 space 对齐 */
  private readonly TUNE_GAP: number = Space.M;

  /** 拖动中：1:1 跟手，直接赋值，不加任何动画 */
  private onTuneDrag(offsetY: number): void {
    const total: number = this.TUNE_H + this.TUNE_GAP;
    const next: number = this.tuneStart - offsetY / total;
    this.tuneProgress = Math.min(Math.max(next, 0), 1);
  }

  /** 松手：按位置 + 速度决定吸附目标，弹簧补完剩余行程 */
  private onTuneRelease(offsetY: number, velocityY: number): void {
    const total: number = this.TUNE_H + this.TUNE_GAP;
    const current: number = this.tuneStart - offsetY / total;
    let open: boolean;
    if (Math.abs(velocityY) > 250) {
      // 轻扫：方向决定结果（velocityY 向上为负）
      open = velocityY < 0;
    } else {
      open = current > 0.5;
    }
    this.getUIContext().animateTo({ curve: curves.springMotion(0.32, 0.86) }, () => {
      this.tuneProgress = open ? 1 : 0;
    });
  }

  /**
   * 控制栏空白处的上滑/下滑：直接用 onTouch 跟手，不走 PanGesture。
   *
   * 实测结论：这个页面每 ~70ms 就有一帧相机画面驱动重渲染，
   * PanGesture 识别器在渲染时会被替换，触摸始终达不到识别阈值
   * （onActionStart 一次都收不到）；缓存成成员变量又会让整页渲染失败。
   * onTouch 是普通事件回调，不存在识别器生命周期问题，且能 1:1 跟手。
   */
  private onTuneTouch(e: TouchEvent): void {
    const list: TouchObject[] = e.type === TouchType.Down || e.type === TouchType.Move
      ? e.touches : e.changedTouches;
    if (list.length === 0) {
      return;
    }
    const y: number = list[0].displayY;

    if (e.type === TouchType.Down) {
      this.tuneStartY = y;
      this.tuneStart = this.tuneProgress;
      this.tuneDragging = true;
      this.tuneLastT = Date.now();
      this.tuneLastDy = 0;
      this.tuneVel = 0;
    } else if (e.type === TouchType.Move) {
      if (!this.tuneDragging) {
        return;
      }
      const dy: number = y - this.tuneStartY;
      const now: number = Date.now();
      const dt: number = now - this.tuneLastT;
      if (dt > 0) {
        // 指数平滑：单帧抖动不至于让松手方向判断失真
        const v: number = (dy - this.tuneLastDy) / dt * 1000;
        this.tuneVel = this.tuneVel * 0.6 + v * 0.4;
        this.tuneLastT = now;
        this.tuneLastDy = dy;
      }
      this.onTuneDrag(dy);
    } else if (e.type === TouchType.Up || e.type === TouchType.Cancel) {
      if (!this.tuneDragging) {
        return;
      }
      this.tuneDragging = false;
      this.onTuneRelease(y - this.tuneStartY, this.tuneVel);
    }
  }

  // ── 采样与滤镜 ──────────────────────────────────────────
  private refreshMatrix(): void {
    this.filterMatrix = buildFilterMatrix(this.params);
  }

  async doSample(): Promise<void> {
    if (!this.started || this.sampling || this.switching || this.imgSvc === null) {
      return;
    }
    const frame: image.PixelMap | null = this.rawFrame;
    if (frame === null) {
      this.status = '等待画面…';
      return;
    }
    this.sampling = true;
    // 钉住当前帧：采样是异步的，期间新帧到达会把它挤进回收队列
    this.pinned = frame;
    this.status = '正在采样片基…';
    try {
      await this.imgSvc.sampleFilmBase(frame, this.params);
      this.wbR = this.params.wbR;
      this.wbG = this.params.wbG;
      this.wbB = this.params.wbB;
      this.hasWb = true;
      this.refreshMatrix();
      this.status = '片基已校准';
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      hilog.error(DOMAIN, TAG, 'sample failed: %{public}s', err.message);
      this.status = '采样失败，请重试';
    } finally {
      this.sampling = false;
      // 采样结束：解除钉住，该帧此后可被正常回收
      this.pinned = null;
      this.drainRetired();
    }
  }

  private toggleNeg(): void {
    if (!this.hasWb) {
      this.status = '请先采样片基';
      return;
    }
    this.isNeg = !this.isNeg;
    this.refreshMatrix();
    this.status = this.isNeg ? '负片转正 · 实时' : '原始画面';
  }

  private onIntensity(v: number): void {
    this.negIntensity = v;
    this.params.intensity = v;
    this.refreshMatrix();
  }

  /**
   * 在「跟随系统 → 浅色 → 深色」之间循环切换。
   * 颜色全部走资源限定符，setColorMode 生效后系统会重新解析资源，界面自动更新。
   */
  private cycleTheme(): void {
    const c: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    ThemeStore.set(c, ThemeStore.next(this.themeMode));
  }

  /** 直接切到指定主题档位（设置界面用） */
  private setTheme(mode: number): void {
    if (mode === this.themeMode) {
      return;
    }
    const c: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    ThemeStore.set(c, mode);
  }

  private onColorAdj(v: number): void {
    this.colorAdj = v;
    this.params.colorAdj = v;
    this.refreshMatrix();
  }

  // ── 拍照与保存 ──────────────────────────────────────────
  async doCapture(): Promise<void> {
    if (!this.started || this.capturing || this.switching || this.cam === null) {
      return;
    }
    this.capturing = true;
    this.status = '正在拍摄…';
    this.cam.capture();
  }

  private async onPhotoReady(pm: image.PixelMap): Promise<void> {
    if (this.imgSvc === null) {
      pm.release().catch(() => {
      });
      this.capturing = false;
      return;
    }
    try {
      let out: image.PixelMap = pm;
      if (this.isNeg && this.hasWb) {
        this.status = '正在冲印…';
        const matrix: number[] = buildFilterMatrix(this.params);
        out = await this.imgSvc.processFinal(pm, matrix);
        pm.release().catch(() => {
        });
      }
      const ok: boolean = await this.imgSvc.saveToGallery(out);
      out.release().catch(() => {
      });
      this.status = ok ? '已保存到相册' : '保存失败';
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      hilog.error(DOMAIN, TAG, 'capture pipeline failed: %{public}s', err.message);
      this.status = '处理失败';
      pm.release().catch(() => {
      });
    } finally {
      this.capturing = false;
    }
  }

  // ── UI ──────────────────────────────────────────────────
  build() {
    Stack() {
    // ── 背景层：铺满全屏（含状态栏与导航栏区域）──
    // 只有它 expandSafeArea；内容层仍留在安全区内，不会被系统栏遮住。
    // 启动页是固定暗房黑，所以未启动时背景层也用深色，状态栏区域才不会露白。
    Column()
      .width('100%')
      .height('100%')
      .backgroundColor(this.started ? Palette.BG : '#0B0B0E')
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])

    // 用 Column + layoutWeight 自适应布局：取景器占据剩余空间，
    // 面板自然贴底。不用 position 硬编码坐标，折叠屏/平板/横竖屏都不会错位。
    Column() {
      // ═══ 顶部：状态胶囊 + 右上角设置入口 ═══
      if (this.started) {
        Row({ space: Space.S }) {
          Text(this.status)
            .fontSize(Font.FOOTNOTE)
            .fontColor(Palette.TEXT2)
            .layoutWeight(1)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })

          if (this.hasWb) {
            Text('WB ' + this.wbR.toFixed(2) + '·' + this.wbG.toFixed(2) + '·' + this.wbB.toFixed(2))
              .fontSize(Font.CAPTION)
              .fontColor(Palette.ACCENT)
              .padding({ left: 8, right: 8, top: 3, bottom: 3 })
              .borderRadius(Radius.CHIP)
              .backgroundColor(Palette.ACCENT_SOFT)
          }

          // 当前倍率：移到这里显示，避免挤占底部镜头行
          Text(this.zoomValue.toFixed(1) + 'x')
            .fontSize(Font.FOOTNOTE)
            .fontColor(Palette.ACCENT)
            .fontWeight(FontWeight.Medium)
            .padding({ left: 8, right: 8, top: 3, bottom: 3 })
            .borderRadius(Radius.CHIP)
            .backgroundColor(Palette.ACCENT_SOFT)

          // 设置入口：固定在应用右上角，打开二级设置界面
          Stack() {
            // 齿轮图标：用 Canvas 之外最稳的方式——三条横线 + 圆点（滑块造型）
            Column({ space: 4 }) {
              Row({ space: 3 }) {
                Circle().width(3).height(3).fill(Palette.TEXT1)
                Row().width(12).height(2).borderRadius(1).backgroundColor(Palette.TEXT1)
              }
              Row({ space: 3 }) {
                Row().width(12).height(2).borderRadius(1).backgroundColor(Palette.TEXT1)
                Circle().width(3).height(3).fill(Palette.TEXT1)
              }
              Row({ space: 3 }) {
                Circle().width(3).height(3).fill(Palette.TEXT1)
                Row().width(12).height(2).borderRadius(1).backgroundColor(Palette.TEXT1)
              }
            }
            .alignItems(HorizontalAlign.Start)
          }
          .width(36)
          .height(36)
          .borderRadius(Radius.PILL)
          .backgroundColor(Palette.CHIP_BG)
          .border({ width: 1, color: Palette.CHIP_BORDER })
          .onClick(() => {
            this.showSettings = true;
          })
        }
        .width('100%')
        .padding({ left: Space.L, right: Space.M })
        .height(44)
        // 只留上下外边距：横向 margin + width('100%') 会让总宽超出父容器 24vp，
        // 表现为胶囊右侧被屏幕裁掉。横向留白改由内部 padding 承担。
        .margin({ top: Space.M, bottom: Space.S })
        .borderRadius(Radius.PILL)
        .backgroundColor('rgba(255,255,255,0.07)')
        .backgroundBlurStyle(BlurStyle.COMPONENT_THIN)
        .border({ width: 1, color: 'rgba(255,255,255,0.12)' })
      }

      // ═══ 中部：取景器（占据剩余空间）═══
      Stack() {
        Stack() {
          XComponent({ id: 'prev', type: XComponentType.SURFACE, controller: this.xCtl })
            .width(this.viewW)
            .height(this.viewH)
            .onLoad(() => {
              this.onXCompLoad();
            })

          // 负片模式：叠一层带 GPU 颜色矩阵的帧，CPU 不参与逐像素运算
          if (this.isNeg && this.hasWb && this.framePm !== null) {
            // 帧是传感器朝向（横向），必须与取景器做同样的旋转，
            // 否则负片叠加层会与预览差 90°，方向看起来是错的。
            // 先按帧自身宽高比布局，再整体 rotate，旋转后正好占满取景框。
            Image(this.framePm)
              .width(this.viewRot === 90 || this.viewRot === 270 ? this.viewH : this.viewW)
              .height(this.viewRot === 90 || this.viewRot === 270 ? this.viewW : this.viewH)
              .objectFit(ImageFit.Cover)
              .rotate({ angle: this.viewRot })
              .colorFilter(new ColorFilter(this.filterMatrix))
              .interpolation(ImageInterpolation.None)
          }

          // 状态角标
          if (this.started) {
            Row({ space: 6 }) {
              Circle()
                .width(6)
                .height(6)
                .fill(this.isNeg ? Palette.ACCENT : Palette.OK)
              Text(this.isNeg ? 'NEG' : 'RAW')
                .fontSize(Font.CAPTION)
                .fontColor(this.isNeg ? Palette.ACCENT : Palette.TEXT1)
                .fontWeight(FontWeight.Medium)
            }
            .padding({ left: 10, right: 10, top: 5, bottom: 5 })
            .borderRadius(Radius.PILL)
            .backgroundColor('rgba(0,0,0,0.45)')
            .backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THIN)
            .position({ x: 12, y: 12 })
          }
        }
        .width(this.viewW)
        .height(this.viewH)
        .borderRadius(Radius.CARD)
        .clip(true)
        .shadow({ radius: 28, color: 'rgba(0,0,0,0.55)', offsetY: 10 })
      }
      .width('100%')
      .layoutWeight(1)
      .alignContent(Alignment.Center)
      // 容器实际尺寸变化时（折叠屏展开、横竖屏切换、分屏）重算取景框
      .onAreaChange((_old: Area, now: Area) => {
        const w: number = Number(now.width);
        const h: number = Number(now.height);
        if (w > 0 && h > 0 && (Math.abs(w - this.stageW) > 1 || Math.abs(h - this.stageH) > 1)) {
          this.stageW = w;
          this.stageH = h;
          if (this.started) {
            this.resizeViewfinder();
          }
        }
      })

      // ═══ 底部：控制面板（液态玻璃）═══
      if (this.started) {
        Column({ space: Space.M }) {
          // ── 把手 + 上滑手势区 ──
          // 调色不用按钮：上滑控制栏空白处展开，下滑收起。
          // 把手本身也是可触摸的手势区，胶囊两侧的空白同样能触发。
          Column({ space: 4 }) {
            Column()
              .width(36)
              .height(4)
              .borderRadius(2)
              .backgroundColor(this.tuneProgress > 0.5 ? Palette.ACCENT : 'rgba(255,255,255,0.30)')
            Text(this.tuneProgress > 0.5 ? '下滑收起调色' : '上滑调色')
              .fontSize(Font.CAPTION)
              .fontColor(this.tuneProgress > 0.5 ? Palette.ACCENT : Palette.TEXT3)
          }
          .width('100%')
          .height(34)
          .justifyContent(FlexAlign.Center)
          .onTouch((e: TouchEvent) => {
            this.onTuneTouch(e);
          })

          // ── 原生倍率（居中并排）──
          // 物理镜头切换按钮已移除：逻辑相机把多颗镜头包装成连续变焦，
          // 单独切镜头只会拿到同一段画幅，倍率档位已经覆盖了全部可用镜头。
          // 胶囊居中排布，两侧空白同样响应上滑/下滑手势。
          Stack({ alignContent: Alignment.Center }) {
            Row()
              .width('100%')
              .height('100%')
              .onTouch((e: TouchEvent) => {
                this.onTuneTouch(e);
              })

            Row({ space: Space.S }) {
              ForEach(this.zoomPresets(), (p: ZoomPreset) => {
                GlassChip({
                  label: p.label,
                  active: Math.abs(this.zoomValue - p.ratio) < 0.05,
                  solidWhenActive: true,
                  chipHeight: 32,
                  fontSize: Font.FOOTNOTE,
                  onTap: () => {
                    this.applyZoom(p.ratio);
                  }
                })
              }, (p: ZoomPreset) => p.label)
            }
          }
          .width('100%')
          .height(34)

          // ── 调色滑块：常驻节点，高度跟手 ──
          // 不能用 if/else + transition：那样只能「出现/消失」，
          // 面板无法跟随手指连续变化。改成常驻 + 高度/透明度由 tuneProgress 驱动，
          // 内容锚在底部，展开时像是从控制栏底边推上来。
          Stack({ alignContent: Alignment.Bottom }) {
            Column({ space: Space.S }) {
              if (!this.hasWb) {
                Text('先采样片基，再调节强度与色温')
                  .fontSize(Font.FOOTNOTE)
                  .fontColor(Palette.TEXT3)
                  .width('100%')
                  .textAlign(TextAlign.Center)
              } else {
                Row({ space: Space.S }) {
                  Text('强度')
                    .fontSize(Font.FOOTNOTE)
                    .fontColor(Palette.TEXT2)
                    .width(40)
                  Slider({ value: this.negIntensity, min: 0, max: 1, step: 0.05 })
                    .layoutWeight(1)
                    .trackColor('rgba(255,255,255,0.10)')
                    .selectedColor(Palette.ACCENT)
                    .blockColor(Palette.TEXT1)
                    .onChange((v: number) => {
                      this.onIntensity(v);
                    })
                  Text(Math.round(this.negIntensity * 100) + '%')
                    .fontSize(Font.FOOTNOTE)
                    .fontColor(Palette.ACCENT)
                    .width(40)
                    .textAlign(TextAlign.End)
                }
                .width('100%')

                Row({ space: Space.S }) {
                  Text('色温')
                    .fontSize(Font.FOOTNOTE)
                    .fontColor(Palette.TEXT2)
                    .width(40)
                  Slider({ value: this.colorAdj, min: -1, max: 1, step: 0.05 })
                    .layoutWeight(1)
                    .trackColor('rgba(255,255,255,0.10)')
                    .selectedColor(Palette.INFO)
                    .blockColor(Palette.TEXT1)
                    .onChange((v: number) => {
                      this.onColorAdj(v);
                    })
                  Text((this.colorAdj >= 0 ? '+' : '') + Math.round(this.colorAdj * 100))
                    .fontSize(Font.FOOTNOTE)
                    .fontColor(Palette.INFO)
                    .width(40)
                    .textAlign(TextAlign.End)
                }
                .width('100%')
              }
            }
            .width('100%')
            .height(this.TUNE_H)
            .justifyContent(FlexAlign.Center)
            .padding({ left: Space.M, right: Space.M })
            .borderRadius(Radius.CHIP)
            .backgroundColor('rgba(255,255,255,0.05)')
          }
          .width('100%')
          .height(this.tuneProgress * (this.TUNE_H + this.TUNE_GAP))
          .clip(true)
          // 透明度提前到位：高度还在展开时内容已经可见，避免「先撑开再淡入」
          .opacity(Math.min(1, this.tuneProgress * 1.6))
          // 这里故意不绑触摸：Slider 的触摸会冒泡上来，拖滑块会把面板一起拖走。
          // 收起请在把手或倍率行空白处下滑。

          // ── 主操作栏 ──
          // 两侧胶囊用 layoutWeight 平分剩余宽度：文案再长也不会把快门挤出屏幕，
          // 窄屏/折叠屏外屏下同样成立。
          Row({ space: Space.M }) {
            // 采样
            GlassChip({
              label: this.sampling ? '采样中…' : '采样片基',
              active: this.hasWb,
              disabled: this.sampling,
              chipHeight: 48,
              fontSize: Font.BODY,
              onTap: () => {
                this.doSample();
              }
            })
              .layoutWeight(1)

            // 快门
            // 光晕用同心圆而不是 shadow：ArkUI 的 shadow 在 Circle 上仍按组件的
            // 矩形边界裁剪，深色模式下会露出一个方形白色轮廓。
            Stack() {
              // 外层柔光圈
              Circle()
                .width(84)
                .height(84)
                .fill('rgba(255,255,255,0.05)')
              Circle()
                .width(72)
                .height(72)
                .fill('rgba(255,255,255,0.10)')
                .stroke(this.capturing ? Palette.ACCENT : 'rgba(255,255,255,0.85)')
                .strokeWidth(3)
              Circle()
                .width(58)
                .height(58)
                .fill(this.capturing ? Palette.ACCENT : Palette.TEXT1)
                .scale({ x: this.capturing ? 0.82 : 1, y: this.capturing ? 0.82 : 1 })
                .animation({ curve: curves.springMotion(0.28, 0.9) })
            }
            .width(84)
            .height(84)
            .onClick(() => {
              this.doCapture();
            })

            // 负片开关
            GlassChip({
              label: this.isNeg ? '负片 → 正片' : '原始画面',
              active: this.isNeg,
              solidWhenActive: true,
              disabled: !this.hasWb,
              chipHeight: 48,
              fontSize: Font.BODY,
              onTap: () => {
                this.toggleNeg();
              }
            })
              .layoutWeight(1)
          }
          .width('100%')
          .justifyContent(FlexAlign.Center)
          .alignItems(VerticalAlign.Center)
        }
        .width('100%')
        .padding({ left: Space.L, right: Space.L, top: Space.L, bottom: Space.XL })
        .borderRadius({ topLeft: Radius.SHEET, topRight: Radius.SHEET })
        .backgroundColor('rgba(20,20,24,0.50)')
        .backgroundBlurStyle(BlurStyle.COMPONENT_THICK)
        .border({
          width: { top: 1 },
          color: { top: 'rgba(255,255,255,0.22)' }
        })
        .shadow({ radius: 40, color: 'rgba(0,0,0,0.45)', offsetY: -8 })
      }
    }
    .width('100%')
    .height('100%')
    // 全屏布局后内容不再自动避开系统栏，必须自己补偿，否则顶部胶囊会被状态栏压住
    .padding({ top: this.safeTop, bottom: this.safeBottom })

    // ═══ 启动页：覆盖全屏的玻璃遮罩 ═══
    // 遮罩是固定的暗房黑（不跟随主题），所以这里的文字必须成对地写死成浅色。
    // 用 Palette.TEXT1/TEXT3 在浅色系统下会变成深色字压在黑遮罩上，完全看不见。
    if (!this.started) {
      Column() {
        Text('FilmViewer')
          .fontSize(Font.HERO)
          .fontWeight(FontWeight.Bold)
          .fontColor('rgba(255,255,255,0.94)')
          .letterSpacing(1)
        Text('胶片负片 · 实时转正')
          .fontSize(Font.BODY)
          .fontColor('rgba(255,255,255,0.62)')
          .margin({ top: Space.S, bottom: Space.XXL })

        Stack() {
          GlassPanel({
            level: GlassLevel.THIN,
            radius: Radius.PILL,
            contentPadding: 0,
            elevated: true
          }) {
            Row({ space: Space.S }) {
              if (this.starting) {
                LoadingProgress()
                  .width(18)
                  .height(18)
                  .color(Palette.ACCENT)
              }
              Text(this.starting ? '启动中…' : '开启相机')
                .fontSize(Font.SUBTITLE)
                .fontWeight(FontWeight.Medium)
                .fontColor(Palette.ACCENT)
            }
            .padding({ left: Space.XXL, right: Space.XXL })
          }
        }
        .width(200)
        .height(52)
        .onClick(() => {
          this.doStart();
        })

        Text(this.status)
          .fontSize(Font.FOOTNOTE)
          .fontColor('rgba(255,255,255,0.50)')
          .margin({ top: Space.L })
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .alignItems(HorizontalAlign.Center)
      .backgroundColor('rgba(0,0,0,0.86)')
      .backgroundBlurStyle(BlurStyle.BACKGROUND_ULTRA_THICK)
    }

    // ═══ 二级设置界面：从右上角入口打开 ═══
    if (this.showSettings) {
      Column() {
        // 顶部标题栏
        Row() {
          Text('设置')
            .fontSize(Font.TITLE)
            .fontWeight(FontWeight.Medium)
            .fontColor(Palette.TEXT1)
            .layoutWeight(1)

          // 关闭按钮
          Stack() {
            Row()
              .width(16)
              .height(2)
              .borderRadius(1)
              .backgroundColor(Palette.TEXT1)
              .rotate({ angle: 45 })
            Row()
              .width(16)
              .height(2)
              .borderRadius(1)
              .backgroundColor(Palette.TEXT1)
              .rotate({ angle: -45 })
          }
          .width(36)
          .height(36)
          .borderRadius(Radius.PILL)
          .backgroundColor(Palette.CHIP_BG)
          .border({ width: 1, color: Palette.CHIP_BORDER })
          .onClick(() => {
            this.showSettings = false;
          })
        }
        .width('100%')
        .height(52)
        .padding({ left: Space.L, right: Space.M })

        Scroll() {
          Column({ space: Space.M }) {
            // ── 外观分组 ──
            Column({ space: Space.S }) {
              Text('外观')
                .fontSize(Font.FOOTNOTE)
                .fontColor(Palette.TEXT3)
                .width('100%')

              // 三档主题：整行可点，选中态用琥珀色标识
              ForEach([0, 1, 2], (mode: number) => {
                Row({ space: Space.M }) {
                  Column({ space: 2 }) {
                    Text(ThemeStore.label(mode))
                      .fontSize(Font.BODY)
                      .fontColor(this.themeMode === mode ? Palette.ACCENT : Palette.TEXT1)
                      .fontWeight(this.themeMode === mode ? FontWeight.Medium : FontWeight.Normal)
                    Text(mode === 0 ? '随系统深浅色自动切换'
                      : (mode === 1 ? '始终使用浅色外观' : '始终使用深色外观'))
                      .fontSize(Font.CAPTION)
                      .fontColor(Palette.TEXT3)
                  }
                  .alignItems(HorizontalAlign.Start)
                  .layoutWeight(1)

                  // 选中指示
                  Stack() {
                    Circle()
                      .width(20)
                      .height(20)
                      .fill(this.themeMode === mode ? Palette.ACCENT : Color.Transparent)
                      .stroke(this.themeMode === mode ? Palette.ACCENT : Palette.CHIP_BORDER)
                      .strokeWidth(1.5)
                    if (this.themeMode === mode) {
                      Circle()
                        .width(7)
                        .height(7)
                        .fill('#1A1206')
                    }
                  }
                  .width(20)
                  .height(20)
                }
                .width('100%')
                .padding({ left: Space.M, right: Space.M, top: Space.M, bottom: Space.M })
                .borderRadius(Radius.CHIP)
                .backgroundColor(this.themeMode === mode ? Palette.ACCENT_SOFT : Palette.CHIP_BG)
                .border({
                  width: 1,
                  color: this.themeMode === mode ? Palette.ACCENT_GLOW : Palette.CHIP_BORDER
                })
                .onClick(() => {
                  this.setTheme(mode);
                })
              }, (mode: number) => 'theme_' + mode)
            }
            .width('100%')

            // ── 关于分组 ──
            Column({ space: Space.S }) {
              Text('关于')
                .fontSize(Font.FOOTNOTE)
                .fontColor(Palette.TEXT3)
                .width('100%')

              Row() {
                Text('FilmViewer')
                  .fontSize(Font.BODY)
                  .fontColor(Palette.TEXT1)
                  .layoutWeight(1)
                Text('胶片负片 · 实时转正')
                  .fontSize(Font.CAPTION)
                  .fontColor(Palette.TEXT3)
              }
              .width('100%')
              .padding({ left: Space.M, right: Space.M, top: Space.M, bottom: Space.M })
              .borderRadius(Radius.CHIP)
              .backgroundColor(Palette.CHIP_BG)
              .border({ width: 1, color: Palette.CHIP_BORDER })
            }
            .width('100%')
          }
          .width('100%')
          .padding({ left: Space.L, right: Space.L, top: Space.S, bottom: Space.XXL })
        }
        .layoutWeight(1)
        .scrollBar(BarState.Off)
        .align(Alignment.Top)
      }
      .width('100%')
      .height('100%')
      .padding({ top: this.safeTop, bottom: this.safeBottom })
      .backgroundColor(Palette.BG)
      .transition(TransitionEffect.OPACITY.combine(
        TransitionEffect.translate({ y: 24 })))
    }
    }
    .width('100%')
    .height('100%')
  }
}
