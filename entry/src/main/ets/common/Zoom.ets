export interface ZoomPreset {
  label: string;
  ratio: number;
  mm: number;
}

export function zoomLabel(ratio: number, minimum: number): string {
  if (minimum < 1 && Math.abs(ratio - minimum) < 0.005) {
    return (Math.round((minimum + 0.000001) * 10) / 10).toFixed(1) + '×';
  }
  return Number(ratio.toFixed(2)).toString() + '×';
}

// Minimum zoom may not be listed as a focal point. Never round the value passed to CameraKit.
export function makePresets(lo: number, hi: number, points: ZoomPreset[]): ZoomPreset[] {
  const list: ZoomPreset[] = [];
  const add = (ratio: number, mm: number): void => {
    if (!Number.isFinite(ratio) || ratio < lo || ratio > hi) return;
    const found = list.find((p: ZoomPreset) => Math.abs(p.ratio - ratio) < 0.005);
    if (found !== undefined) {
      if (mm > 0) found.mm = mm;
      return;
    }
    list.push({ label: zoomLabel(ratio, lo), ratio: ratio, mm: mm });
  };
  add(lo, 0);
  add(1, 0);
  for (const point of points) add(point.ratio, point.mm);
  if (!list.some((p: ZoomPreset) => p.ratio > 1.01)) {
    add(2, 0);
    add(Math.min(3, hi), 0);
  }
  return list.sort((a: ZoomPreset, b: ZoomPreset) => a.ratio - b.ratio);
}
