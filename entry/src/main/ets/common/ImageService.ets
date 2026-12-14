import { image } from '@kit.ImageKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { FilterParams, ChannelLevels, wbFromCast } from './FilmFilter';
import native from 'libfilmviewer_napi.so';

const TAG: string = 'FilmViewer';
const DOMAIN: number = 0x0000;

/** 色阶百分位：裁掉两端各 0.5%，避免脏点与高光把拉伸区间拉爆 */
const LEVEL_LOW_PCT: number = 0.005;
const LEVEL_HIGH_PCT: number = 0.995;

/** 直方图采样步长：每 3 个像素取 1 个，统计量足够且开销降到 1/3 */
const HIST_STRIDE: number = 3;

/** 片基采样框半边长占比，与取景框的 12% 标线一致 */
const CAST_REGION: number = 0.06;

/** 片基色采样结果 */
interface CastSample {
  r: number;
  g: number;
  b: number;
}

/**
 * 图像处理服务：采样、色阶统计、成片处理与保存。
 * 像素运算全部走 Native 工作线程，UI 线程只做编排。
 */
export class ImageService {
  private ctx: common.UIAbilityContext;

  constructor(context: common.UIAbilityContext) {
    this.ctx = context;
  }

  /**
   * 采样片基色（橙色遮罩）并统计色阶，一次完成。
   * 取画面中心的区域作为片基估计点。
   */
  async sampleFilmBase(pm: image.PixelMap, params: FilterParams): Promise<void> {
    const info: image.ImageInfo = await pm.getImageInfo();
    const w: number = info.size.width;
    const h: number = info.size.height;
    const buf: ArrayBuffer = await this.readRgba(pm, info);

    // ── 片基色：画面中心区域取反均值 ──
    const rw: number = Math.max(8, Math.round(w * CAST_REGION));
    const rh: number = Math.max(8, Math.round(h * CAST_REGION));
    const cx: number = Math.round(w / 2);
    const cy: number = Math.round(h / 2);
    const cast: CastSample = native.sampleInverted(
      buf, w, h, cx - rw, cy - rh, cx + rw - 1, cy + rh - 1);

    if (Math.max(cast.r, cast.g, cast.b) > 223) {
      throw new Error('film base too dark');
    }
    const gains: number[] = wbFromCast(cast.r, cast.g, cast.b);
    params.wbR = gains[0];
    params.wbG = gains[1];
    params.wbB = gains[2];

    // ── 色阶：原生直方图 + 百分位裁剪 ──
    const histBuf: ArrayBuffer = await native.buildHistogram(buf, HIST_STRIDE);
    const hist: Uint32Array = new Uint32Array(histBuf);
    params.levelsR = levelsFromBins(hist, 0);
    params.levelsG = levelsFromBins(hist, 256);
    params.levelsB = levelsFromBins(hist, 512);

    hilog.info(DOMAIN, TAG,
      'sample cast=%{public}d/%{public}d/%{public}d wb=%{public}d/%{public}d/%{public}d',
      Math.round(cast.r), Math.round(cast.g), Math.round(cast.b),
      Math.round(params.wbR * 100), Math.round(params.wbG * 100), Math.round(params.wbB * 100));
  }

  /**
   * 读出 RGBA8888 像素。
   *
   * readPixelsToBuffer 的字节序取决于 PixelMap 的 pixelFormat，
   * 相机解码结果在部分设备上是 BGRA_8888，按 RGBA 处理会红蓝互换。
   * 这里做一次格式检查，非 RGBA 时明确报错而不是静默出错色。
   */
  private async readRgba(pm: image.PixelMap, info: image.ImageInfo): Promise<ArrayBuffer> {
    if (info.pixelFormat !== image.PixelMapFormat.RGBA_8888) {
      throw new Error('unexpected pixel format: ' + info.pixelFormat);
    }
    const buf: ArrayBuffer = new ArrayBuffer(info.size.width * info.size.height * 4);
    await pm.readPixelsToBuffer(buf);
    return buf;
  }

  /**
   * 成片处理：把矩阵系数换算成仿射参数，交给 Native 工作线程。
   * 与 GPU 预览矩阵严格等价，保证「所见即所得」。
   */
  async processFinal(pm: image.PixelMap, matrix: number[]): Promise<image.PixelMap> {
    const info: image.ImageInfo = await pm.getImageInfo();
    const w: number = info.size.width;
    const h: number = info.size.height;
    const src: ArrayBuffer = await this.readRgba(pm, info);

    // 矩阵第 5 列是归一化偏移，换算回 0–255 量纲
    const out: ArrayBuffer = await native.applyAffine(
      src, w, h,
      matrix[0], matrix[4] * 255,
      matrix[6], matrix[9] * 255,
      matrix[12], matrix[14] * 255, matrix[1] !== 0 || matrix[2] !== 0 || matrix[5] !== 0);

    return image.createPixelMap(out, {
      srcPixelFormat: image.PixelMapFormat.RGBA_8888,
      pixelFormat: image.PixelMapFormat.RGBA_8888,
      size: { width: w, height: h },
      editable: false
    });
  }

  // Read only the temporary asset received for this capture.
  private requestSource(asset: photoAccessHelper.PhotoAsset): Promise<image.ImageSource> {
    return new Promise<image.ImageSource>((resolve, reject) => {
      let finished: boolean = false;
      const timeout = setTimeout(() => {
        finished = true;
        reject(new Error('camera image timed out'));
      }, 15000);
      const handler: photoAccessHelper.MediaAssetDataHandler<image.ImageSource> = {
        onDataPrepared: (source: image.ImageSource): void => {
          if (finished) {
            if (source) source.release().catch(() => {});
            return;
          }
          finished = true;
          clearTimeout(timeout);
          if (source) resolve(source);
          else reject(new Error('camera image unavailable'));
        }
      };
      photoAccessHelper.MediaAssetManager.requestImage(this.ctx, asset,
        { deliveryMode: photoAccessHelper.DeliveryMode.HIGH_QUALITY_MODE }, handler)
        .catch((err: BusinessError) => {
          clearTimeout(timeout);
          finished = true;
          reject(new Error('camera image request ' + err.code));
        });
    });
  }

  private async renderPhoto(asset: photoAccessHelper.PhotoAsset, matrix: number[]): Promise<ArrayBuffer> {
    const source = await this.requestSource(asset);
    let processed: image.PixelMap;
    try {
      const pm = await source.createPixelMap({ desiredPixelFormat: image.PixelMapFormat.RGBA_8888 });
      try {
        processed = await this.processFinal(pm, matrix);
      } finally {
        await pm.release();
      }
    } finally {
      await source.release();
    }
    try {
      const packer = image.createImagePacker();
      try {
        return await packer.packToData(processed, { format: 'image/jpeg', quality: 95 });
      } finally {
        await packer.release();
      }
    } finally {
      await processed.release();
    }
  }

  async saveShot(asset: photoAccessHelper.PhotoAsset, matrix: number[] | null): Promise<boolean> {
    const helper = photoAccessHelper.getPhotoAccessHelper(this.ctx);
    const change = new photoAccessHelper.MediaAssetChangeRequest(asset);
    if (matrix !== null) {
      try {
        const jpg = await this.renderPhoto(asset, matrix);
        change.addResource(photoAccessHelper.ResourceType.IMAGE_RESOURCE, jpg);
        change.saveCameraPhoto();
        await helper.applyChanges(change);
        return true;
      } catch (e) {
        const err = e as BusinessError;
        hilog.warn(DOMAIN, TAG, 'filtered save failed %{public}s', err.message);
      }
    }
    // A failed edit must not lose the only copy of a shot.
    const original = new photoAccessHelper.MediaAssetChangeRequest(asset);
    original.saveCameraPhoto();
    await helper.applyChanges(original);
    return matrix === null;
  }
}

/** 从 256 桶直方图求色阶区间 */
function levelsFromBins(hist: Uint32Array, offset: number): ChannelLevels {
  const lv: ChannelLevels = new ChannelLevels();
  let total: number = 0;
  for (let i = 0; i < 256; i++) {
    total += hist[offset + i];
  }
  if (total === 0) {
    return lv;
  }
  const pick = (pct: number): number => {
    const target: number = total * pct;
    let acc: number = 0;
    for (let i = 0; i < 256; i++) {
      acc += hist[offset + i];
      if (acc >= target) {
        return i;
      }
    }
    return 255;
  };
  lv.lo = pick(LEVEL_LOW_PCT);
  lv.hi = pick(LEVEL_HIGH_PCT);
  if (lv.hi - lv.lo < 8) {
    lv.lo = 0;
    lv.hi = 255;
  }
  return lv;
}
