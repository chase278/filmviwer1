import { image } from '@kit.ImageKit';

/**
 * Native 负片处理模块（libfilmviewer_napi.so）
 *
 * - applyAffine / buildHistogram 在工作线程执行，不阻塞 UI 线程
 * - sampleInverted 为同步调用（采样区域很小，耗时可忽略）
 */

/** 在工作线程应用与预览一致的 ArkUI 4×5 颜色矩阵，保留原始 alpha。 */
export function applyAffine(buffer: ArrayBuffer, width: number, height: number,
  matrix: number[]): Promise<ArrayBuffer>;

/** Only for an exclusively owned, editable decode. False leaves the image untouched. */
export function tryApplyPixelMap(pm: image.PixelMap, matrix: number[]): Promise<boolean>;

/**
 * 统计 RGBA8888 缓冲区各通道直方图。
 *
 * @param buffer RGBA8888 像素数据
 * @param stride 采样步长（>=1），预览帧建议 2–4
 * @returns ArrayBuffer，内容为 3×256 个 uint32（红/绿/蓝各 256 桶）
 */
export function buildHistogram(buffer: ArrayBuffer, stride: number): Promise<ArrayBuffer>;

/**
 * 统计指定矩形区域内 255 - 原值 的均值，用于片基色（橙色遮罩）采样。
 *
 * @param buffer RGBA8888 像素数据
 * @param width 图像宽度
 * @param height 图像高度
 * @param x0 区域左边界
 * @param y0 区域上边界
 * @param x1 区域右边界
 * @param y1 区域下边界
 * @returns 取反后的 RGB 均值
 */
export function sampleInverted(buffer: ArrayBuffer, width: number, height: number,
  x0: number, y0: number, x1: number, y1: number): { r: number; g: number; b: number };

/**
 * NV21（YUV_420_SP）→ RGBA8888 转换，同步返回。
 *
 * 预览帧的像素开销集中在这一步：系统 image.createPixelMap 的格式转换
 * 在主线程同步执行，实测 960×720 需 59–83ms，把负片预览压到约 8fps；
 * Native 查表实现同分辨率仅需 2–3ms。
 *
 * @param buffer NV21 数据（前 width*height 为 Y 平面，其后为 VU 交替色度平面）
 * @param width 图像宽度
 * @param height 图像高度
 * @param rowStride Y 平面行步长（>= width）
 * @param chromaStride 色度平面行步长（传 0 表示与 rowStride 相同）
 * @returns RGBA8888 ArrayBuffer，长度 width*height*4
 */
export function nv21ToRgba(buffer: ArrayBuffer, width: number, height: number,
  rowStride: number, chromaStride: number): ArrayBuffer;

/**
 * NV21（YUV_420_SP）→ RGBA8888 转换，写入调用方提供的目标缓冲区。
 *
 * 与 nv21ToRgba 等价，但不分配新内存。预览链路每帧要产出约 2.76MB
 * （960×720×4），每帧重新申请匿名内存会触发缺页中断，实测占每帧耗时的
 * 相当一部分；复用同一块缓冲后这部分开销归零。
 *
 * @param src NV21 数据（前 width*height 为 Y 平面，其后为 VU 交替色度平面）
 * @param dst 目标 RGBA8888 缓冲区，长度必须 >= width*height*4，ambient 模式仅需 120*90*4
 * @param width 图像宽度
 * @param height 图像高度
 * @param rowStride Y 平面行步长（>= width）
 * @param chromaStride 色度平面行步长（传 0 表示与 rowStride 相同）
 */
export function nv21ToRgbaInto(src: ArrayBuffer, dst: ArrayBuffer, width: number, height: number,
  rowStride: number, chromaStride: number, ambient?: boolean): void;

/** Popup bounds relative to the viewfinder, in vp. */
export interface RimGeometry {
  left: number;
  top: number;
  width: number;
  height: number;
  guideW: number;
  guideH: number;
  rotation: number;
  menuW: number;
  menuH: number;
  grid: boolean;
}

/** Refract the NV21 preview at the menu edge into a reusable straight-alpha RGBA buffer. */
export function menuRim(src: ArrayBuffer, dst: ArrayBuffer, width: number, height: number,
  stride: number, area: RimGeometry): boolean;
