// ArkUI 的颜色矩阵使用归一化偏移，原生成片按相同系数换算到 0–255。
export class ChannelLevels {
  lo: number = 0;
  hi: number = 255;
}

export class FilterParams {
  wbR: number = 1;
  wbG: number = 1;
  wbB: number = 1;
  mono: boolean = false;
  intensity: number = 1;
  colorAdj: number = 0;
  levelsR: ChannelLevels = new ChannelLevels();
  levelsG: ChannelLevels = new ChannelLevels();
  levelsB: ChannelLevels = new ChannelLevels();
}

// 无曝光的透明片基应映射到黑。sampleInverted 返回的是 255 - 片基亮度。
export function wbFromCast(r: number, g: number, b: number): number[] {
  return [255 / Math.max(32, 255 - r), 255 / Math.max(32, 255 - g), 255 / Math.max(32, 255 - b)];
}

function range(levels: ChannelLevels, gain: number): number {
  const span: number = (levels.hi - levels.lo) * gain;
  if (span < 16 || (levels.lo === 0 && levels.hi === 255)) {
    return 0;
  }
  return 255 - levels.lo * gain;
}

export function buildFilterMatrix(p: FilterParams): number[] {
  // 三通道共用有上限的曝光补偿，避免单独拉伸抵消白平衡和色温。
  const span: number = Math.max(range(p.levelsR, p.wbR),
    range(p.levelsG, p.wbG), range(p.levelsB, p.wbB));
  const scale: number = span < 32 ? 1 : Math.min(2.5, 255 / span);
  const k: number = Math.max(0, Math.min(1, p.intensity));
  const warmth: number = Math.max(-1, Math.min(1, p.colorAdj)) * 0.24;
  const red: number = k * scale * (1 + warmth);
  const green: number = k * scale;
  const blue: number = k * scale * (1 - warmth);
  if (p.mono) {
    // Store the three weighted slopes on the diagonal as well, for the native pass.
    const a: number = (1 - k - green * p.wbR) * 0.2126;
    const b: number = (1 - k - green * p.wbG) * 0.7152;
    const c: number = (1 - k - green * p.wbB) * 0.0722;
    return [a,b,c,0,green, a,b,c,0,green, a,b,c,0,green, 0,0,0,1,0];
  }
  return [
    1 - k - red * p.wbR, 0, 0, 0, red,
    0, 1 - k - green * p.wbG, 0, 0, green,
    0, 0, 1 - k - blue * p.wbB, 0, blue,
    0, 0, 0, 1, 0
  ];
}

export function identityMatrix(): number[] {
  return [1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0];
}
