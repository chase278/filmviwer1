import { image } from '@kit.ImageKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { FilterParams, ChannelLevels, identityMatrix, wbFromCast } from './FilmFilter';
import { frameSize } from './Framing';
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

function cropRegion(size: image.Size, guide: number): image.Region | undefined {
  const frame = frameSize(guide, size.width, size.height, true);
  if (frame.width === size.width && frame.height === size.height) return undefined;
  return {
    x: Math.floor((size.width - frame.width) / 2),
    y: Math.floor((size.height - frame.height) / 2),
    size: frame
  };
}

// ImageKit returns the EXIF name on most cameras. A JPEG packed from a
// PixelMap no longer carries this tag, so apply its transform to the pixels.
const ORIENTATIONS: string[] = ['Top-left', 'Top-right', 'Bottom-right', 'Bottom-left',
  'Left-top', 'Right-top', 'Right-bottom', 'Left-bottom'];

async function readOrientation(source: image.ImageSource): Promise<number> {
  try {
    const tag = await source.getImageProperty(image.PropertyKey.ORIENTATION);
    const index = ORIENTATIONS.indexOf(tag);
    return index >= 0 ? index + 1 : Number(tag);
  } catch (e) {
    // Cameras may already have rotated the pixels and omitted the tag.
    return 1;
  }
}

async function orientPhoto(pm: image.PixelMap, orientation: number): Promise<void> {
  if (orientation === 2 || orientation === 5 || orientation === 7) await pm.flip(true, false);
  if (orientation === 4) await pm.flip(false, true);
  if (orientation === 3) await pm.rotate(180);
  if (orientation === 6 || orientation === 7) await pm.rotate(90);
  if (orientation === 5 || orientation === 8) await pm.rotate(270);
}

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
  // Only full-size decodes share the queue. Camera processing and gallery writes may overlap.
  private rendering: Promise<void> = Promise.resolve();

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
  private async processFinal(pm: image.PixelMap, matrix: number[]): Promise<image.PixelMap> {
    if (pm.isEditable && await native.tryApplyPixelMap(pm, matrix)) return pm;
    // Older systems and decoders that cannot expose writable RGBA pixels.
    const info: image.ImageInfo = await pm.getImageInfo();
    const w: number = info.size.width;
    const h: number = info.size.height;
    const src: ArrayBuffer = await this.readRgba(pm, info);

    // 传入完整的 RGB 混色矩阵，避免把低饱和度与黑白混淆。
    const out: ArrayBuffer = await native.applyAffine(src, w, h, matrix);

    return image.createPixelMap(out, {
      srcPixelFormat: image.PixelMapFormat.RGBA_8888,
      pixelFormat: image.PixelMapFormat.RGBA_8888,
      size: { width: w, height: h },
      editable: false
    });
  }

  // Only the temporary asset for this shutter event is read.
  private requestSource(asset: photoAccessHelper.PhotoAsset, mode: photoAccessHelper.DeliveryMode):
    Promise<image.ImageSource> {
    return new Promise<image.ImageSource>((resolve, reject) => {
      let finished = false;
      let expired = false;
      let requestId = '';
      const cancel = async (): Promise<void> => {
        if (!expired || !requestId) return;
        try {
          await photoAccessHelper.MediaAssetManager.cancelRequest(this.ctx, requestId);
        } catch (e) {
          // The request may already have finished. Late callbacks release their own source.
        }
      };
      const timeout = setTimeout(() => {
        finished = true;
        expired = true;
        reject(new Error('camera image timed out'));
        cancel();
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
      try {
        photoAccessHelper.MediaAssetManager.requestImage(this.ctx, asset, { deliveryMode: mode }, handler)
          .then((id: string) => {
            requestId = id;
            cancel();
          }).catch((err: BusinessError) => {
            clearTimeout(timeout);
            finished = true;
            reject(new Error('camera image request ' + err.code));
          });
      } catch (e) {
        clearTimeout(timeout);
        finished = true;
        reject(e as Error);
      }
    });
  }

  private async photoSource(asset: photoAccessHelper.PhotoAsset, fastPixels: number): Promise<image.ImageSource> {
    if (fastPixels > 0) {
      let first: image.ImageSource | null = null;
      try {
        first = await this.requestSource(asset, photoAccessHelper.DeliveryMode.FAST_MODE);
        const size = (await first.getImageInfo()).size;
        hilog.info(DOMAIN, TAG, 'fast source=%{public}dx%{public}d expected=%{public}d',
          size.width, size.height, fastPixels);
        if (size.width * size.height >= fastPixels) return first;
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'fast image unavailable, requesting full quality');
      }
      // Some devices only return a thumbnail in stage one. Never enlarge it for export.
      if (first !== null) await first.release().catch(() => {});
    }
    return this.requestSource(asset, photoAccessHelper.DeliveryMode.HIGH_QUALITY_MODE);
  }

  private async renderPhoto(source: image.ImageSource, matrix: number[] | null, guide: number,
    started: number, ready: number): Promise<ArrayBuffer> {
    const decoding = Date.now();
    let pm: image.PixelMap;
    let orientation: number;
    try {
      const options: image.DecodingOptions = { desiredPixelFormat: image.PixelMapFormat.RGBA_8888, editable: true };
      if (guide !== 0) {
        // Crop in the JPEG's own coordinates before rotating. The long side
        // follows the photo, independent of subsequent screen rotations.
        const region = cropRegion((await source.getImageInfo()).size, guide);
        if (region) options.desiredRegion = region;
      }
      orientation = await readOrientation(source);
      pm = await source.createPixelMap(options);
    } finally {
      await source.release().catch(() => {});
    }
    const decoded = Date.now();
    let processed: image.PixelMap = pm;
    try {
      // A decoder may return the entire frame or round to a block boundary.
      if (guide !== 0) {
        const remaining = cropRegion((await pm.getImageInfo()).size, guide);
        if (remaining) await pm.crop(remaining);
      }
      await orientPhoto(pm, orientation);
      if (matrix !== null) processed = await this.processFinal(pm, matrix);
      const transformed = Date.now();
      const packer = image.createImagePacker();
      try {
        const jpg = await packer.packToData(processed, { format: 'image/jpeg', quality: 95 });
        hilog.info(DOMAIN, TAG,
          'timings source=%{public}d queue=%{public}d decode=%{public}d transform=%{public}d jpeg=%{public}d ' +
          'direct=%{public}d bytes=%{public}d', ready - started, decoding - ready, decoded - decoding,
          transformed - decoded, Date.now() - transformed, pm === processed ? 1 : 0, jpg.byteLength);
        return jpg;
      } finally {
        await packer.release().catch(() => {});
      }
    } finally {
      if (processed !== pm) await processed.release().catch(() => {});
      await pm.release().catch(() => {});
    }
  }

  async saveShot(asset: photoAccessHelper.PhotoAsset, matrix: number[] | null, fastPixels: number = 0, guide: number = 0):
    Promise<boolean> {
    const helper = photoAccessHelper.getPhotoAccessHelper(this.ctx);
    const identity = identityMatrix();
    if (matrix !== null && matrix.length === identity.length && matrix.every((v: number, i: number) => v === identity[i])) {
      matrix = null;
    }
    if (matrix !== null || guide !== 0) {
      const filter = matrix;
      try {
        const started = Date.now();
        const source = await this.photoSource(asset, filter === null ? 0 : fastPixels);
        const ready = Date.now();
        const job = this.rendering.then(() => this.renderPhoto(source, filter, guide, started, ready));
        // Do not retain JPEG data in the tail or let a failure block subsequent photos.
        this.rendering = job.then(() => {}, () => {});
        const jpg = await job;
        const writing = Date.now();
        const change = new photoAccessHelper.MediaAssetChangeRequest(asset);
        change.addResource(photoAccessHelper.ResourceType.IMAGE_RESOURCE, jpg);
        change.saveCameraPhoto();
        await helper.applyChanges(change);
        hilog.info(DOMAIN, TAG, 'timings commit=%{public}d', Date.now() - writing);
        return true;
      } catch (e) {
        const err = e as BusinessError;
        hilog.warn(DOMAIN, TAG, 'photo processing failed %{public}s', err.message);
      }
    }
    // The system can save an unmodified capture directly. Use a fresh request after a failed edit.
    const original = new photoAccessHelper.MediaAssetChangeRequest(asset);
    original.saveCameraPhoto();
    await helper.applyChanges(original);
    return matrix === null && guide === 0;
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
