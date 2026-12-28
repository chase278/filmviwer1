import { vibrator } from '@kit.SensorServiceKit';
import { CORRECTIONS, FOCALS, SPEEDS, STOPS, TIMES } from './Meter';

// Nominal full exposure stops. Focal lengths have no EV spacing, so use lens landmarks.
const LENSES: number[] = [24, 35, 40, 50, 80, 85, 105, 135, 200];
const FULL_ISO: number[] = [12, 25, 50, 100, 200, 400, 800, 1600, 3200, 6400];
const FULL_APERTURES: number[] = [1, 1.4, 2, 2.8, 4, 5.6, 8, 11, 16, 22, 32, 45, 64];

function isMajor(scale: number[], value: number): boolean {
  if (scale === CORRECTIONS) return Number.isInteger(value);
  if (scale === FOCALS) return LENSES.includes(value);
  if (scale === SPEEDS) return FULL_ISO.includes(value);
  if (scale === STOPS) return FULL_APERTURES.includes(value);
  return scale === TIMES;
}

// Only the drag handler calls this. Taps, spring settling and changing fields stay silent.
export class RulerHaptics {
  private light: string = '';
  private accent: string = '';

  prepare(): void {
    try {
      if (!canIUse('SystemCapability.Sensors.MiscDevice')) return;
      const soft = vibrator.HapticFeedback.EFFECT_SOFT;
      const hard = vibrator.HapticFeedback.EFFECT_HARD;
      const timer = vibrator.EffectId.EFFECT_CLOCK_TIMER;
      if (vibrator.isSupportEffectSync(soft)) this.light = soft;
      else if (vibrator.isSupportEffectSync(timer)) this.light = timer;
      this.accent = vibrator.isSupportEffectSync(hard) ? hard : this.light;
      if (!this.light) this.light = this.accent;
    } catch (e) {
      this.accent = this.light;
    }
  }

  cross(scale: number[], from: number, to: number): void {
    if (!this.light || from === to) return;
    // A fast swipe may cross several stops in a single frame. Keep its strongest
    // landmark and never enqueue pulses that would play after the finger lifts.
    const step = to > from ? 1 : -1;
    let major = false;
    for (let i = 1; i <= Math.abs(to - from); i++) {
      if (isMajor(scale, scale[from + i * step])) {
        major = true;
        break;
      }
    }
    try {
      vibrator.startVibration({
        type: 'preset', effectId: major ? this.accent : this.light, intensity: major ? 48 : 30
      }, { usage: 'touch' }).catch(() => {});
    } catch (e) {
      // Some devices expose the service without an available motor.
      this.light = '';
    }
  }
}
