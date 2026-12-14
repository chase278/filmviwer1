import { camera } from '@kit.CameraKit';
import { image } from '@kit.ImageKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import native from 'libfilmviewer_napi.so';

const TAG: string = 'FilmViewer';
const DOMAIN: number = 0x0000;

export interface LensEntry {
  device: camera.CameraDevice;
  type: camera.CameraType;
  label: string;
}

export interface ZoomPreset {
  label: string;
  ratio: number;
}

function lensLabel(t: camera.CameraType): string {
  switch (t) {
    case camera.CameraType.CAMERA_TYPE_ULTRA_WIDE:
      return '0.6x';
    case camera.CameraType.CAMERA_TYPE_WIDE_ANGLE:
      return '1x';
    case camera.CameraType.CAMERA_TYPE_TELEPHOTO:
      return '长焦';
    case camera.CameraType.CAMERA_TYPE_TRUE_DEPTH:
      return '景深';
    default:
      return '镜头';
  }
}

const PREVIEW_MAX_PX: number = 2_100_000;
const FILTER_PREVIEW_PX: number = 700_000;

/** 拍照 Profile 目标像素数 */
const PHOTO_TARGET_PX: number = 12_000_000;

/** 预览 PixelMap 复用池上限：够 UI 持有一帧 + 回调在途一帧，多留无益 */
const PM_POOL_MAX: number = 4;

/**
 * 选取最接近目标像素数、且宽高比接近 4:3 / 3:4 的 Profile。
 */
function pickProfile(profiles: Array<camera.Profile>, targetPx: number, maxPx: number): camera.Profile {
  if (profiles.length === 0) {
    throw new Error('No compatible camera profile');
  }
  let best: camera.Profile = profiles[0];
  let bestScore: number = Number.MAX_VALUE;
  for (const p of profiles) {
    const px: number = p.size.width * p.size.height;
    const ratio: number = Math.max(p.size.width, p.size.height) / Math.min(p.size.width, p.size.height);
    const score: number = (px > maxPx ? 100 : 0) + Math.abs(ratio - 4 / 3) * 6 +
      Math.abs(Math.log(px / targetPx));
    if (score < bestScore) {
      bestScore = score;
      best = p;
    }
  }
  return best;
}

/**
 * 相机控制器：封装相机会话生命周期、双路预览与拍照。
 *
 * 相比原实现的关键改进：
 *   - 每帧回调不再做像素运算，只把 NV21 交给原生构建 PixelMap（GPU 负责变色）
 *   - 拍照走 photoAvailable 拿全分辨率原图，而非抓预览 surface
 *   - 拍照监听只注册一次并缓存回调，避免重复注册导致回调叠加
 *   - release 顺序严格化，并用 sessionToken 防止异步回调操作已释放的对象
 */
export class CameraController {
  private camMgr: camera.CameraManager | null = null;
  private camIn: camera.CameraInput | null = null;
  private prevOutDisp: camera.PreviewOutput | null = null;
  private prevOutCap: camera.PreviewOutput | null = null;
  private photoOut: camera.PhotoOutput | null = null;
  private sess: camera.PhotoSession | null = null;
  private imgRcv: image.ImageReceiver | null = null;
  private surfId: string = '';
  private ctx: common.UIAbilityContext;
  filterEnabled: boolean = false;
  sampleRequested: boolean = false;
  onCaptureError: () => void = () => {};
  /** 会话代数：每次 buildSession 自增，回调据此丢弃过期帧 */
  private sessionToken: number = 0;
  private frameBusy: boolean = false;
  private frameSeq: number = 0;
  /** 最近一帧的分阶段耗时（毫秒），仅用于诊断日志 */
  private lastConvMs: number = 0;
  private lastMapMs: number = 0;
  /** 跨帧复用的 RGBA 输出缓冲：尺寸变化时重建 */
  private rgbaBuf: ArrayBuffer | null = null;
  /** 跨帧复用的 PixelMap 池：UI 用完后归还，避免每帧重新分配纹理内存 */
  private pmPool: Array<image.PixelMap> = [];

  prevW: number = 1440;
  prevH: number = 1080;
  /** 滤镜通道的实际分辨率（比取景器小，用于降像素换帧率） */
  filterW: number = 960;
  filterH: number = 720;
  zoomMin: number = 1;
  zoomMax: number = 5;
  zoomValue: number = 1;
  focalSteps: Array<ZoomPreset> = [];
  onFrame: (pm: image.PixelMap) => void = () => {
  };
  /** 拍照结果回调：全分辨率原图 */
  onPhoto: (pm: image.PixelMap) => void = () => {
  };
  constructor(context: common.UIAbilityContext) {
    this.ctx = context;
  }

  setSurfaceId(id: string): void {
    this.surfId = id;
  }

  /** 列出后置镜头，默认选中广角 */
  listLenses(): Array<LensEntry> {
    if (this.camMgr === null) {
      return [];
    }
    const cams: Array<camera.CameraDevice> = this.camMgr.getSupportedCameras();
    const rear: Array<LensEntry> = [];
    for (const c of cams) {
      if (c.cameraPosition === camera.CameraPosition.CAMERA_POSITION_BACK) {
        rear.push({ device: c, type: c.cameraType, label: lensLabel(c.cameraType) });
      }
    }
    if (rear.length === 0 && cams.length > 0) {
      rear.push({ device: cams[0], type: cams[0].cameraType, label: lensLabel(cams[0].cameraType) });
    }
    return rear;
  }

  static defaultLensIndex(lenses: Array<LensEntry>): number {
    const i: number = lenses.findIndex(l => l.type === camera.CameraType.CAMERA_TYPE_WIDE_ANGLE);
    return i >= 0 ? i : 0;
  }

  /**
   * 建立会话：XComponent 一路直接上屏，ImageReceiver 一路供 GPU 滤镜。
   * 任何环节失败都会整体回滚，避免相机句柄泄漏导致后续无法重新打开。
   */
  async buildSession(dev: camera.CameraDevice): Promise<void> {
    if (this.surfId.length === 0 || this.camMgr === null) {
      throw new Error('camera not ready');
    }
    this.release();
    const token: number = ++this.sessionToken;

    try {
      await this.buildSessionInner(dev, token);
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      hilog.error(DOMAIN, TAG, 'buildSession failed: %{public}d %{public}s', err.code, err.message);
      if (token === this.sessionToken) this.release();
      throw new Error('buildSession failed');
    }
  }

  private async buildSessionInner(dev: camera.CameraDevice, token: number): Promise<void> {
    const mgr: camera.CameraManager = this.camMgr!;
    try {
      this.camIn = mgr.createCameraInput(dev);
      await this.camIn.open();

      if (token !== this.sessionToken) return;
      const mode: camera.SceneMode = camera.SceneMode.NORMAL_PHOTO;
      const cap: camera.CameraOutputCapability = mgr.getSupportedOutputCapability(dev, mode);
      const preview: camera.Profile[] = cap.previewProfiles.filter((p: camera.Profile) =>
        p.format === camera.CameraFormat.CAMERA_FORMAT_YUV_420_SP);
      const photos: camera.Profile[] = cap.photoProfiles.filter((p: camera.Profile) =>
        p.format === camera.CameraFormat.CAMERA_FORMAT_JPEG);
      const pp: camera.Profile = pickProfile(preview, PREVIEW_MAX_PX, PREVIEW_MAX_PX);
      const fp: camera.Profile = pickProfile(photos, PHOTO_TARGET_PX, 64_000_000);
      const fpp: camera.Profile = pickProfile(preview, FILTER_PREVIEW_PX, PREVIEW_MAX_PX);
      this.prevW = pp.size.width;
      this.prevH = pp.size.height;
      this.filterW = fpp.size.width;
      this.filterH = fpp.size.height;

      this.prevOutDisp = mgr.createPreviewOutput(pp, this.surfId);

      this.imgRcv = image.createImageReceiver(
        { width: fpp.size.width, height: fpp.size.height },
        image.ImageFormat.JPEG, 4
      );
      const rcv: image.ImageReceiver = this.imgRcv;
      rcv.on('imageArrival', () => {
        this.handleFrameArrival(rcv, token);
      });
      const rcvSurfId: string = await rcv.getReceivingSurfaceId();
      if (token !== this.sessionToken) {
        // 期间已被 release，直接放弃
        return;
      }
      this.prevOutCap = mgr.createPreviewOutput(fpp, rcvSurfId);
      this.photoOut = mgr.createPhotoOutput(fp);

      const sess: camera.PhotoSession = mgr.createSession(mode) as camera.PhotoSession;
      this.sess = sess;
      sess.beginConfig();
      sess.addInput(this.camIn);
      sess.addOutput(this.prevOutDisp);
      sess.addOutput(this.prevOutCap);
      sess.addOutput(this.photoOut);
      await sess.commitConfig();
      if (token !== this.sessionToken) return;
      await sess.start();

      if (token !== this.sessionToken) {
        return;
      }

      try {
        const zr: Array<number> = sess.getZoomRatioRange();
        this.zoomMin = zr[0];
        this.zoomMax = zr[1];
        this.zoomValue = sess.getZoomRatio();
      } catch (e) {
        this.zoomMin = 1;
        this.zoomMax = 1;
        this.zoomValue = 1;
      }

      // ── 原生镜头倍率探测 ──
      // 不同机型的物理长焦倍率差异很大（nova14 Ultra 约 3.7x、Mate80 Pro 约 4x），
      // 硬编码 2x/3x 在部分机型上会越界或落空。
      // getFocalLength() 返回当前物理焦距（mm）：变焦跨过物理镜头切换点时它会阶跃，
      // 沿变焦范围采样一圈就能读出这台设备真实的原生倍率档位。
      // Read advertised zoom points without moving the lens on startup.
      this.focalSteps = [];
      if (canIUse('SystemCapability.Multimedia.Camera.Core') && typeof sess.getZoomPointInfos === 'function') {
        try {
          const points: camera.ZoomPointInfo[] = sess.getZoomPointInfos();
          for (const point of points) {
            this.focalSteps.push({ label: point.zoomRatio.toFixed(1) + '×', ratio: point.zoomRatio });
          }
        } catch (e) {
          hilog.warn(DOMAIN, TAG, 'zoom points unavailable');
        }
      }
      try {
        sess.setFocusMode(camera.FocusMode.FOCUS_MODE_CONTINUOUS_AUTO);
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'continuous AF unsupported');
      }

      // 拍照监听：只注册一次，回调通过 onPhoto 派发
      this.photoOut.on('photoAvailable', (err: BusinessError, photo: camera.Photo) => {
        if (err || !photo) {
          if (token === this.sessionToken) this.onCaptureError();
          hilog.error(DOMAIN, TAG, 'photoAvailable error');
          return;
        }
        this.handlePhoto(photo, token);
      });
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      hilog.error(DOMAIN, TAG, 'session setup failed: %{public}d %{public}s', err.code, err.message);
      throw new Error('session setup failed');
    }
  }

  /**
   * 帧到达：只做「取 buffer → 原生建 PixelMap」，不做任何逐像素运算。
   * 忙时直接丢弃本帧，保证 BufferQueue 正常轮转。
   */
  private async handleFrameArrival(rcv: image.ImageReceiver, token: number): Promise<void> {
    if (this.frameBusy || token !== this.sessionToken) {
      return;
    }
    this.frameBusy = true;
    const seq: number = ++this.frameSeq;
    const t0: number = Date.now();
    let tRead: number = t0;
    let tComp: number = t0;
    let tMap: number = t0;
    let img: image.Image | null = null;
    try {
      img = await rcv.readLatestImage();
      tRead = Date.now();
      if (token !== this.sessionToken) {
        return;
      }
      // Drain ImageReceiver even when displaying the original XComponent only.
      if (!this.filterEnabled && !this.sampleRequested) return;
      const w: number = img.size.width;
      const h: number = img.size.height;
      const fmt: number = img.format;
      const comp: image.Component = await img.getComponent(image.ComponentType.JPEG);
      tComp = Date.now();
      if (token !== this.sessionToken) return;
      if (!comp || !comp.byteBuffer) {
        hilog.warn(DOMAIN, TAG, 'frame %{public}d: empty component', seq);
        return;
      }
      // 预览流通常是 YUV_420_SP（NV21）；个别设备可能给 JPEG，按实际格式分流，
      // 避免把压缩数据当裸 NV21 解析导致花屏或崩溃。
      // Some receivers wrap preview data as JPEG. Inspect its signature before decoding.
      const bytes: Uint8Array = new Uint8Array(comp.byteBuffer, 0, 3);
      const isJpeg: boolean = fmt === image.ImageFormat.JPEG &&
        bytes[0] === 255 && bytes[1] === 216 && bytes[2] === 255;
      const pm: image.PixelMap = isJpeg
        ? await this.jpegToPixelMap(comp.byteBuffer)
        : await this.toPixelMap(comp.byteBuffer, w, h, Math.max(w, comp.rowStride));
      tMap = Date.now();
      if (token !== this.sessionToken || (!this.filterEnabled && !this.sampleRequested)) {
        pm.release().catch(() => {});
        return;
      }
      this.sampleRequested = false;
      this.onFrame(pm);
      const tFrame: number = Date.now();
      if (seq <= 3 || seq % 60 === 0) {
        hilog.info(DOMAIN, TAG,
          'frame %{public}d ok: %{public}dx%{public}d fmt=%{public}d stride=%{public}d ' +
            'read=%{public}d comp=%{public}d map=%{public}d(conv=%{public}d mk=%{public}d) ' +
            'emit=%{public}d ms',
          seq, w, h, fmt, comp.rowStride,
          tRead - t0, tComp - tRead, tMap - tComp, this.lastConvMs, this.lastMapMs, tFrame - tMap);
      }
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      hilog.warn(DOMAIN, TAG, 'frame %{public}d drop: %{public}d %{public}s',
        seq, err.code, err.message);
    } finally {
      // 无论成败都必须归还 buffer：ImageReceiver 只有 8 个槽位，
      // 泄漏一次就少一个，耗尽后预览会永久冻结
      // （真机表现为 RequestBufferDebugInfoLocked: all buffer are using）。
      // release() 是 Promise，必须 await 并捕获异常，否则失败会静默吞掉。
      if (img !== null) {
        try {
          await img.release();
        } catch (e) {
          const re: BusinessError = e as BusinessError;
          hilog.warn(DOMAIN, TAG, 'frame %{public}d release failed: %{public}d %{public}s',
            seq, re.code, re.message);
        }
      }
      if (token === this.sessionToken) this.frameBusy = false;
    }
  }

  /**
   * 预览在当前屏幕旋转下需要额外旋转的角度（0/90/180/270）。
   *
   * 预览流按传感器朝向产出（横向），竖屏时画面会被旋转 90°。
   * 取景器与负片叠加层都必须按这个角度旋转，否则两者方向不一致。
   */
  previewRotation(displayRotation: number): number {
    if (this.prevOutDisp === null) {
      return 0;
    }
    try {
      return this.prevOutDisp.getPreviewRotation(displayRotation);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'getPreviewRotation unavailable');
      return 0;
    }
  }

  /**
   * 预览旋转后的显示宽高。
   * 旋转 90/270 时宽高交换；surface 必须按这个尺寸设置，
   * 否则相机把横向帧铺进竖向 surface 会变形（预览被压扁）。
   */
  previewDisplaySize(displayRotation: number): number[] {
    const r: number = this.previewRotation(displayRotation);
    if (r === 90 || r === 270) {
      return [this.prevH, this.prevW];
    }
    return [this.prevW, this.prevH];
  }

  // A frame is eligible for reuse only after the view has retired it.
  private async toPixelMap(src: ArrayBuffer, w: number, h: number, stride: number): Promise<image.PixelMap> {
    const t0: number = Date.now();
    const need: number = w * h * 4;
    if (this.rgbaBuf === null || this.rgbaBuf.byteLength !== need) {
      this.rgbaBuf = new ArrayBuffer(need);
    }
    native.nv21ToRgbaInto(src, this.rgbaBuf, w, h, stride, stride);
    const t1: number = Date.now();

    // 池里取一个尺寸匹配的 PixelMap 原地覆写，避免每帧新建
    let pm: image.PixelMap | null = null;
    for (let i = 0; i < this.pmPool.length; i++) {
      const c: image.PixelMap = this.pmPool[i];
      try {
        const info: image.ImageInfo = c.getImageInfoSync();
        if (info.pixelFormat === image.PixelMapFormat.RGBA_8888 &&
          info.size.width === w && info.size.height === h) {
          pm = c;
          this.pmPool.splice(i, 1);
          break;
        }
      } catch (e) {
        // 池内对象已失效：剔除并继续找下一个
        this.pmPool.splice(i, 1);
        i--;
      }
    }
    if (pm !== null) {
      try {
        pm.writeBufferToPixelsSync(this.rgbaBuf);
      } catch (e) {
        // 覆写失败（对象被系统回收）：丢弃它，回退到新建
        pm.release().catch(() => {
        });
        pm = null;
      }
    }
    if (pm === null) {
      pm = image.createPixelMapSync(this.rgbaBuf, {
        size: { width: w, height: h },
        srcPixelFormat: image.PixelMapFormat.RGBA_8888,
        pixelFormat: image.PixelMapFormat.RGBA_8888,
        editable: true
      });
    }
    const t2: number = Date.now();
    this.lastConvMs = t1 - t0;
    this.lastMapMs = t2 - t1;
    return pm;
  }

  /** UI 用完一帧后归还，供后续帧复用（替代 release） */
  recyclePixelMap(pm: image.PixelMap): void {
    if (this.pmPool.length < PM_POOL_MAX) {
      this.pmPool.push(pm);
    } else {
      pm.release().catch(() => {
      });
    }
  }

  /**
   * 拍照流 JPEG buffer → PixelMap（解码为 RGBA_8888）。
   *
   * 拍照流产出的是压缩 JPEG，绝不能按 NV21 解析（会花屏或 SIGSEGV，
   * 官方 FAQ 有明确案例）。这里走 ImageSource 解码，并显式指定
   * desiredPixelFormat 为 RGBA_8888，避免设备默认给 BGRA 导致红蓝互换。
   */
  private async jpegToPixelMap(src: ArrayBuffer): Promise<image.PixelMap> {
    const source: image.ImageSource = image.createImageSource(src);
    try {
      const opts: image.DecodingOptions = {
        desiredPixelFormat: image.PixelMapFormat.RGBA_8888
      };
      return await source.createPixelMap(opts);
    } finally {
      await source.release();
    }
  }

  private async handlePhoto(photo: camera.Photo, token: number): Promise<void> {
    const main: image.Image = photo.main;
    try {
      const comp: image.Component = await main.getComponent(image.ComponentType.JPEG);
      if (token !== this.sessionToken) return;
      const pm: image.PixelMap = await this.jpegToPixelMap(comp.byteBuffer);
      if (token === this.sessionToken) {
        this.onPhoto(pm);
      } else {
        pm.release().catch(() => {});
      }
    } catch (e) {
      if (token === this.sessionToken) this.onCaptureError();
    } finally {
      main.release().catch(() => {});
      photo.release().catch(() => {});
    }
  }

  async capture(): Promise<void> {
    const token: number = this.sessionToken;
    try {
      if (this.photoOut === null) throw new Error('camera closed');
      await this.photoOut.capture();
    } catch (e) {
      if (token === this.sessionToken) this.onCaptureError();
    }
  }

  setZoom(ratio: number): void {
    if (this.sess === null) {
      return;
    }
    try {
      this.sess.setZoomRatio(ratio);
      this.zoomValue = ratio;
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'setZoom failed');
    }
  }

  isRunning(): boolean {
    return this.sess !== null;
  }

  /** 释放全部资源。顺序：停会话 → 释放输出 → 关输入 → 释放接收器 */
  release(): void {
    this.sessionToken++;
    this.frameBusy = false;
    this.sampleRequested = false;
    this.filterEnabled = false;
    if (this.imgRcv !== null) {
      try {
        this.imgRcv.off('imageArrival');
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'off imageArrival failed');
      }
    }
    try {
      if (this.sess !== null) {
        this.sess.stop().catch(() => {});
        this.sess.release().catch(() => {});
        this.sess = null;
      }
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'session release failed');
    }
    try {
      if (this.photoOut !== null) {
        this.photoOut.release().catch(() => {});
        this.photoOut = null;
      }
      if (this.prevOutCap !== null) {
        this.prevOutCap.release().catch(() => {});
        this.prevOutCap = null;
      }
      if (this.prevOutDisp !== null) {
        this.prevOutDisp.release().catch(() => {});
        this.prevOutDisp = null;
      }
      if (this.camIn !== null) {
        this.camIn.close().catch(() => {});
        this.camIn = null;
      }
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'output release failed');
    }
    if (this.imgRcv !== null) {
      this.imgRcv.release().catch(() => {
      });
      this.imgRcv = null;
    }
    // 会话重建后分辨率可能变化，旧缓冲与池内 PixelMap 一并释放
    this.rgbaBuf = null;
    for (const pm of this.pmPool) {
      pm.release().catch(() => {
      });
    }
    this.pmPool = [];
  }

  /** 初始化相机管理器（需在权限授予后调用） */
  initManager(): boolean {
    try {
      this.camMgr = camera.getCameraManager(this.ctx);
      return true;
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'getCameraManager failed');
      return false;
    }
  }
}
