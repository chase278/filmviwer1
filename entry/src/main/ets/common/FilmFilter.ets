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
  tone: number = 0;
  color: number = 0;
  tint: number = 0;
  strength: number = 1;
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
  // 先在正片空间调色，最后与原片混合。保留片基黑点，避免增亮时把黑色抬成灰雾。
  const mix = Math.max(0, Math.min(1, p.strength));
  const light = scale * Math.pow(2, mix * Math.max(-1, Math.min(1, p.tone)));
  const warmth = p.mono ? 0 : Math.max(-1, Math.min(1, p.colorAdj)) * 0.24 * mix;
  const tint = p.mono ? 0 : Math.max(-1, Math.min(1, p.tint)) * 0.18 * mix;
  const sat = p.mono ? 0 : 1 + Math.max(-1, Math.min(1, p.color)) * mix;
  const gains = [light * (1 + warmth), light * (1 - tint), light * (1 - warmth)];
  const wb = [p.wbR, p.wbG, p.wbB];
  const luminance = [0.2126, 0.7152, 0.0722];
  const matrix: number[] = [];
  for (let row = 0; row < 3; row++) {
    let bias = 0;
    for (let col = 0; col < 3; col++) {
      const weight = (row === col ? sat : 0) + (1 - sat) * luminance[col];
      const factor = weight * gains[col] * k;
      const raw = p.mono ? luminance[col] : (row === col ? 1 : 0);
      matrix.push((1 - k) * raw - factor * wb[col]);
      bias += factor;
    }
    matrix.push(0, bias);
  }
  matrix.push(0, 0, 0, 1, 0);
  return matrix;
}

export function identityMatrix(): number[] {
  return [1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0];
}
