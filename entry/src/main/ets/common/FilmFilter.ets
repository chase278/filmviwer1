/**
 * 负片转正滤镜 —— GPU 颜色矩阵方案
 *
 * 核心洞察：负片转正的完整链路（取反 → 白平衡 → 强度混合 → 色阶拉伸）
 * 全部是「逐通道仿射变换」，可精确表达为 4×5 颜色矩阵：
 *
 *     out_c = a_c * in_c + b_c
 *
 * 因此实时预览完全交给 GPU 片元着色器，CPU 侧零像素循环，
 * 每帧只需一次原生 PixelMap 构建（原来要跑三轮全图 JS 循环）。
 *
 * 矩阵语义（ArkUI Image.colorFilter）：
 *   - 输入 R/G/B/A 取值 0–255
 *   - 第 5 列（偏移量）为归一化值，实际偏移 = 该值 × 255
 *   - 行优先展开为 20 个 number
 */

/** 颜色矩阵第 5 列偏移量的归一化基准 */
const OFFSET_NORM: number = 255;

/** 最小有效色阶跨度，避免除零与过度拉伸 */
const MIN_LEVEL_SPAN: number = 8;

/** 原始输入通道的色阶区间（百分位裁剪后的 lo/hi） */
export class ChannelLevels {
  lo: number = 0;
  hi: number = 255;
}

/** 滤镜参数：全部可由 UI 滑块驱动，改动后只需重建矩阵，无需重跑像素循环 */
export class FilterParams {
  /** 白平衡增益（由片基色采样得到） */
  wbR: number = 1;
  wbG: number = 1;
  wbB: number = 1;
  /** 转正强度 0–1 */
  intensity: number = 1;
  /** 色彩微调 -1–1（正值偏暖，负值偏冷） */
  colorAdj: number = 0;
  /** 原始输入的色阶（由直方图百分位统计得到） */
  levelsR: ChannelLevels = new ChannelLevels();
  levelsG: ChannelLevels = new ChannelLevels();
  levelsB: ChannelLevels = new ChannelLevels();
}

function clamp(v: number, lo: number, hi: number): number {
  return v < lo ? lo : v > hi ? hi : v;
}

/**
 * 单通道仿射系数求解。
 *
 * 原始 CPU 链路（逐像素）：
 *   1) 取反 + 白平衡：  p = clamp((255 - x) * wb, 0, 255)
 *   2) 强度混合：      q = x + (p - x) * k
 *   3) 色阶拉伸：      out = (q - lo) / (hi - lo) * 255
 *
 * 忽略中间 clamp（GPU 输出阶段统一裁剪，结果等价），展开：
 *   p   = 255*wb - wb*x
 *   q   = x + (255*wb - wb*x - x) * k
 *       = x * (1 - k - k*wb) + 255*wb*k
 *       = gain * x + bias
 *   out = (q - lo_q) / (hi_q - lo_q) * 255
 *
 * 其中 lo_q / hi_q 是 q 的值域端点。因 q 对 x 单调（gain 可正可负），
 * 端点由原始色阶 lo/hi 经 q 映射后取 min/max 得到 —— 这让直方图
 * 只需统计「原始输入」通道，无需先做变换。
 *
 * @returns [a, b] 使得 out = a * x + b（x、out 均为 0–255 量纲）
 */
export function solveChannel(wb: number, intensity: number, levels: ChannelLevels): number[] {
  const k: number = clamp(intensity, 0, 1);
  const gain: number = 1 - k - k * wb;
  const bias: number = OFFSET_NORM * wb * k;

  // q 在原始色阶端点处的取值；gain 为负时 q 单调递减，端点互换
  const q1: number = gain * levels.lo + bias;
  const q2: number = gain * levels.hi + bias;
  const loQ: number = Math.min(q1, q2);
  const hiQ: number = Math.max(q1, q2);

  const span: number = hiQ - loQ;
  // 退化保护：区间过窄（近乎纯色）或 gain≈0 时不做拉伸
  if (span < MIN_LEVEL_SPAN) {
    return [gain, bias];
  }

  const stretch: number = OFFSET_NORM / span;
  return [gain * stretch, (bias - loQ) * stretch];
}

/**
 * 构建 4×5 颜色矩阵。
 * 返回值可直接传给 Image.colorFilter()。
 */
export function buildFilterMatrix(p: FilterParams): number[] {
  // 色彩微调：正值加红减蓝（偏暖），负值反之；绿通道保持不动
  const wbR: number = clamp(p.wbR + p.colorAdj * 0.5, 0.1, 5);
  const wbG: number = clamp(p.wbG, 0.1, 5);
  const wbB: number = clamp(p.wbB - p.colorAdj * 0.3, 0.1, 5);

  const r: number[] = solveChannel(wbR, p.intensity, p.levelsR);
  const g: number[] = solveChannel(wbG, p.intensity, p.levelsG);
  const b: number[] = solveChannel(wbB, p.intensity, p.levelsB);

  return [
    r[0], 0, 0, 0, r[1] / OFFSET_NORM,
    0, g[0], 0, 0, g[1] / OFFSET_NORM,
    0, 0, b[0], 0, b[1] / OFFSET_NORM,
    0, 0, 0, 1, 0
  ];
}

/** 恒等矩阵（不做任何处理） */
export function identityMatrix(): number[] {
  return [
    1, 0, 0, 0, 0,
    0, 1, 0, 0, 0,
    0, 0, 1, 0, 0,
    0, 0, 0, 1, 0
  ];
}

/**
 * 由片基色（负片橙色遮罩）推导白平衡增益。
 * 取反后片基应接近纯白，故各通道增益 = max / 该通道均值。
 */
export function wbFromCast(r: number, g: number, b: number): number[] {
  const m: number = Math.max(r, g, b);
  return [
    m / Math.max(1, r),
    m / Math.max(1, g),
    m / Math.max(1, b)
  ];
}

/**
 * 单通道直方图（256 桶）。
 * 采用百分位裁剪而非 min/max，避免单个脏点或高光把拉伸区间拉爆，
 * 这是相比原实现的画质改进。
 */
export class ChannelHistogram {
  private readonly bins: Uint32Array;
  private count: number = 0;

  constructor() {
    this.bins = new Uint32Array(256);
  }

  add(v: number): void {
    const i: number = v < 0 ? 0 : v > 255 ? 255 : (v | 0);
    this.bins[i]++;
    this.count++;
  }

  /** 取指定百分位对应的像素值（percent 取 0–1） */
  percentile(percent: number): number {
    if (this.count === 0) {
      return percent <= 0.5 ? 0 : 255;
    }
    const target: number = this.count * percent;
    let acc: number = 0;
    for (let i = 0; i < 256; i++) {
      acc += this.bins[i];
      if (acc >= target) {
        return i;
      }
    }
    return 255;
  }

  toLevels(lowPercent: number, highPercent: number): ChannelLevels {
    const lv: ChannelLevels = new ChannelLevels();
    lv.lo = this.percentile(lowPercent);
    lv.hi = this.percentile(highPercent);
    // 区间过窄说明画面近乎纯色，退回全范围避免噪点被放大
    if (lv.hi - lv.lo < MIN_LEVEL_SPAN) {
      lv.lo = 0;
      lv.hi = 255;
    }
    return lv;
  }
}
