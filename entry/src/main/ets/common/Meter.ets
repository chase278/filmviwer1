/** Film dimensions in mm, nominal camera settings and reflected light calculations. */
export interface FilmGate {
  label: string;
  short: number;
  long: number;
}

export const GATES: FilmGate[] = [
  { label: '135', short: 24, long: 36 },
  { label: '120 · 6×4.5', short: 41.5, long: 56 },
  { label: '120 · 6×6', short: 56, long: 56 },
  { label: '120 · 6×7', short: 56, long: 69 },
  { label: '120 · 6×9', short: 56, long: 84 }
];
export const FOCALS: number[] = [20, 24, 28, 35, 40, 45, 50, 55, 60, 65, 75, 80, 85, 90, 100, 105, 110, 127, 135, 150, 180, 200, 250];
export const SPEEDS: number[] = [12, 25, 32, 50, 64, 80, 100, 125, 160, 200, 250, 320, 400, 500, 640, 800, 1000, 1250, 1600, 3200, 6400];
export const STOPS: number[] = [1, 1.2, 1.4, 1.7, 1.8, 2, 2.4, 2.8, 3.5, 4, 4.5, 5.6, 6.3, 8, 11, 16, 22, 32, 45, 64];
export const TIMES: number[] = [1/8000, 1/4000, 1/2000, 1/1000, 1/500, 1/250, 1/125, 1/60, 1/30, 1/15, 1/8, 1/4, 1/2, 1, 2, 4, 8, 15, 30, 60];
export const CORRECTIONS: number[] = [-3, -8/3, -7/3, -2, -5/3, -4/3, -1, -2/3, -1/3, 0, 1/3, 2/3, 1, 4/3, 5/3, 2, 7/3, 8/3, 3];

// Keep a fractional index while dragging. A stop is one preset, even for irregular focal lengths.
export function rulerPosition(start: number, dx: number, pitch: number, count: number): number {
  return Math.max(0, Math.min(count - 1, start - dx / pitch));
}

export function exifNumber(text: string): number {
  // The platform may return a rational, "f/1.4", "1/100 sec." or "0.00 EV".
  const match = text.trim().match(/^(?:f\s*\/?\s*|iso\s*)?([+-]?\d+(?:[.,]\d+)?)(?:\s*\/\s*(\d+(?:[.,]\d+)?))?\s*(?:sec\.?|s|ev)?$/i);
  if (!match) return Number.NaN;
  const divisor = match[2] ? Number(match[2].replace(',', '.')) : 1;
  return divisor > 0 ? Number(match[1].replace(',', '.')) / divisor : Number.NaN;
}

export function ev100(f: number, seconds: number, iso: number, bias: number = 0): number {
  if (!(f >= 0.5 && f <= 64 && seconds > 0 && seconds <= 3600 && iso > 0 && iso <= 10000000 &&
    Math.abs(bias) <= 10)) return Number.NaN;
  return Math.log2((f * f * 100) / (seconds * iso)) + bias;
}

// Film size and focal length change framing, never the exposure at a given f-number.
export function recommend(ev: number, iso: number, correction: number, aperture: number,
  seconds: number, aperturePriority: boolean): number {
  const ratio = Math.pow(2, ev - correction) * iso / 100;
  return aperturePriority ? aperture * aperture / ratio : Math.sqrt(seconds * ratio);
}

export function nearest(values: number[], target: number): number {
  let best = values[0];
  for (const v of values) {
    if (Math.abs(Math.log2(v / target)) < Math.abs(Math.log2(best / target))) best = v;
  }
  return best;
}

export function timeLabel(seconds: number): string {
  if (seconds <= 0.5) return '1/' + String(Math.round(1 / seconds));
  if (seconds >= 60) {
    const whole = Math.round(seconds);
    return String(Math.floor(whole / 60)) + '分' + (whole % 60 ? String(whole % 60) + '秒' : '');
  }
  return String(Number(seconds.toFixed(1))) + '秒';
}

export function signedStop(stops: number): string {
  return (stops > 0 ? '+' : '') + String(Number(stops.toFixed(1)));
}

export interface FramePlan {
  equivalent: number;
  zoom: number;
  width: number;
  height: number;
  limited: boolean;
}

// Phone equivalent mm describe a diagonal. Fit *both* edges of the gate, not just its diagonal.
export function planFrame(gate: FilmGate, focal: number, base: number, min: number, max: number,
  width: number, height: number, actual: number = 0): FramePlan {
  const diagonal35 = Math.hypot(36, 24);
  const equivalent = focal * diagonal35 / Math.hypot(gate.long, gate.short);
  const scale = Math.hypot(width, height) * base / (diagonal35 * focal);
  const w = scale * (width > height ? gate.long : gate.short);
  const h = scale * (width > height ? gate.short : gate.long);
  const fit = Math.min(width / w, height / h);
  const zoom = Math.max(min, Math.min(max, fit * 0.985));
  const used = actual > 0 ? actual : zoom;
  const factor = Math.min(used, fit);
  return { equivalent: equivalent, zoom: zoom, width: w * factor, height: h * factor, limited: used > fit * 1.01 };
}
