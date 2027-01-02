// Use the camera stream before the viewfinder is rounded to whole vp.
// Like the 3:2 film guide, ratios are always written long side first.
export function previewRatio(width: number, height: number): string {
  const longSide = Math.max(width, height);
  const shortSide = Math.min(width, height);
  if (!(shortSide > 0) || !Number.isFinite(longSide)) return '4:3';
  const ratio = longSide / shortSide;
  for (let denominator = 1; denominator <= 16; ++denominator) {
    const numerator = Math.round(ratio * denominator);
    if (Math.abs(numerator / denominator - ratio) < 0.002) return numerator + ':' + denominator;
  }
  return Number(ratio.toFixed(2)) + ':1';
}

export const FRAME_PITCH: number = 48;
export const FRAME_LABELS: string[] = ['4:3', '1:1', '3:2'];

export interface FrameSize {
  width: number;
  height: number;
}

// The mask uses fractional vp. For export, round the common unit down so even
// a sensor width not divisible by three produces an exact 3:2 without scaling.
export function frameSize(guide: number, width: number, height: number, pixels: boolean = false): FrameSize {
  if (guide === 0) return { width: width, height: height };
  const x = guide === 1 ? 1 : (width > height ? 3 : 2);
  const y = guide === 1 ? 1 : (width > height ? 2 : 3);
  const fit = Math.min(width / x, height / y);
  const unit = pixels ? Math.floor(fit) : fit;
  return { width: unit * x, height: unit * y };
}

// Match the lens rail's gentle resistance beyond the first and last stops.
export function framePosition(distance: number): number {
  const raw = distance / FRAME_PITCH;
  const clipped = Math.min(FRAME_LABELS.length - 1, Math.max(0, raw));
  return clipped + Math.min(0.06, Math.max(-0.06, (raw - clipped) * 0.12));
}
