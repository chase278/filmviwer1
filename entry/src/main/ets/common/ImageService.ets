import { image } from '@kit.ImageKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { fileIo, fileUri } from '@kit.CoreFileKit';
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
      matrix[12], matrix[14] * 255);

    return image.createPixelMap(out, {
      srcPixelFormat: image.PixelMapFormat.RGBA_8888,
      pixelFormat: image.PixelMapFormat.RGBA_8888,
      size: { width: w, height: h },
      editable: false
    });
  }

  /**
   * 保存到相册：先写沙箱缓存，再经授权弹窗（showAssetsCreationDialog）落到媒体库。
   *
   * 自 API 12 起，保存图片到图库无需申请 ohos.permission.WRITE_IMAGEVIDEO；
   * 在 API 26 真机上该权限已无法在安装时授予（安装报 9568289）。
   * 官方方案为 SaveButton 安全控件或本处使用的授权弹窗。
   */
  async saveToGallery(pm: image.PixelMap): Promise<boolean> {
    const packer: image.ImagePacker = image.createImagePacker();
    const stamp: string = String(Date.now());
    const path: string = this.ctx.cacheDir + '/filmviewer_' + stamp + '.jpg';
    try {
      const f: fileIo.File = fileIo.openSync(path,
        fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
      try {
        await packer.packToFile(pm, f.fd, { format: 'image/jpeg', quality: 95 });
      } finally {
        fileIo.closeSync(f);
      }

      const helper: photoAccessHelper.PhotoAccessHelper = photoAccessHelper.getPhotoAccessHelper(this.ctx);
      const configs: photoAccessHelper.PhotoCreationConfig[] = [{
        title: 'filmviewer_' + stamp,
        fileNameExtension: 'jpg',
        photoType: photoAccessHelper.PhotoType.IMAGE,
        subtype: photoAccessHelper.PhotoSubtype.DEFAULT
      }];
      const desUris: Array<string> = await helper.showAssetsCreationDialog(
        [fileUri.getUriFromPath(path)], configs);
      if (desUris.length === 0) {
        hilog.warn(DOMAIN, TAG, 'save cancelled by user');
        return false;
      }

      // 沙箱文件内容写入媒体库目标 URI
      const src: fileIo.File = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
      try {
        const des: fileIo.File = await fileIo.open(desUris[0], fileIo.OpenMode.WRITE_ONLY);
        try {
          await fileIo.copyFile(src.fd, des.fd);
        } finally {
          fileIo.closeSync(des);
        }
      } finally {
        fileIo.closeSync(src);
      }
      return true;
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      hilog.error(DOMAIN, TAG, 'save failed: %{public}d %{public}s', err.code, err.message);
      throw new Error('gallery save failed');
    } finally {
      packer.release().catch(() => {});
      try {
        fileIo.unlinkSync(path);
      } catch (e) {
        // 缓存清理失败不影响结果
      }
    }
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
