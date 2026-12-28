import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';

const source = ['Meter', 'RulerHaptics'].map(name =>
  readFileSync(new URL('../entry/src/main/ets/common/' + name + '.ets', import.meta.url), 'utf8')
).join('\n').replace(/^import .*$/gm, '').replace(/^export /gm, '');
const js = stripTypeScriptTypes(source + '\n;({RulerHaptics, CORRECTIONS, STOPS, SPEEDS, FOCALS, TIMES})');
const pulses = [];
const vibrator = {
  HapticFeedback: { EFFECT_SOFT: 'soft', EFFECT_HARD: 'hard' },
  EffectId: { EFFECT_CLOCK_TIMER: 'timer' },
  isSupportEffectSync: () => true,
  startVibration: async (effect, attr) => {
    pulses.push([effect.type, attr.usage, effect.effectId, effect.intensity]);
  }
};
const { RulerHaptics, CORRECTIONS, STOPS, SPEEDS, FOCALS, TIMES } =
  runInNewContext(js, { vibrator, canIUse: () => true });
const h = new RulerHaptics();
h.prepare();
const light = ['preset', 'touch', 'soft', 30];
const strong = ['preset', 'touch', 'hard', 48];

// Third stops in both directions, repeated positions and one fast crossing through zero.
for (const [a, b] of [[9, 10], [10, 10], [10, 11], [11, 12], [12, 11], [11, 8], [8, 9]]) {
  h.cross(CORRECTIONS, a, b);
}
assert.deepEqual(pulses.splice(0), [light, light, strong, light, strong, strong]);
for (const [scale, a, b] of [[SPEEDS, 160, 200], [STOPS, 4.5, 5.6], [FOCALS, 45, 50]]) {
  h.cross(scale, scale.indexOf(a), scale.indexOf(b));
  h.cross(scale, scale.indexOf(b), scale.indexOf(a));
  assert.deepEqual(pulses.splice(0), [strong, light]);
}
for (let i = 1; i < TIMES.length; i++) h.cross(TIMES, i - 1, i);
assert.deepEqual(pulses.splice(0), Array(TIMES.length - 1).fill(strong));

vibrator.isSupportEffectSync = id => id === 'soft';
const single = new RulerHaptics();
single.prepare();
single.cross(CORRECTIONS, 8, 9);
assert.deepEqual(pulses.splice(0), [['preset', 'touch', 'soft', 48]]);
vibrator.isSupportEffectSync = () => false;
const none = new RulerHaptics();
none.prepare();
none.cross(STOPS, 0, 1);
assert.equal(pulses.length, 0);
vibrator.startVibration = () => { throw new Error('Motor unavailable'); };
assert.doesNotThrow(() => h.cross(SPEEDS, 3, 4));
console.log('Ruler haptics: full stops, reverse, coalescing, repeat suppression and motor fallback OK');
