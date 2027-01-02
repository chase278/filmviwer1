export interface ZoomPreset {
  label: string;
  ratio: number;
  mm: number;
}

// Only a successfully changed preset has a meaningful lens label. Never
// estimate focal length for digital stops without CameraKit metadata.
export function lensCaption(presets: ZoomPreset[], previous: number, requested: number, applied: number): string {
  if (Math.abs(previous - applied) < 0.004 || Math.abs(requested - applied) >= 0.004) return '';
  const stop = presets.find((p: ZoomPreset) => Math.abs(p.ratio - applied) < 0.005);
  if (!stop) return '';
  return stop.label + (stop.mm > 0 ? '  ·  ' + Math.round(stop.mm) + ' mm' : '');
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

// Keep the two 4 vp insets and a 44 vp touch target. Longer rails scroll.
export function railCellWidth(width: number, count: number): number {
  if (width <= 0 || count <= 0) return 50;
  return Math.max(44, Math.min(50, Math.floor((width - 8) / count)));
}

// A pinch halfway between two optical stops should also lie halfway on the rail.
export function railIndex(presets: ZoomPreset[], ratio: number): number {
  if (!presets.length || !Number.isFinite(ratio) || ratio <= presets[0].ratio) return 0;
  for (let i = 1; i < presets.length; i++) {
    const lo = presets[i - 1].ratio;
    const hi = presets[i].ratio;
    if (ratio <= hi) return i - 1 + Math.log(ratio / lo) / Math.log(hi / lo);
  }
  return presets.length - 1;
}
