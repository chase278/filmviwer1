import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';

const source = readFileSync(new URL('../entry/src/main/ets/components/GlassLight.ets', import.meta.url), 'utf8')
  .split('@Component')[0].replace(/^export /gm, '');
const TouchType = { Down: 0, Move: 1, Up: 2, Cancel: 3 };
const GlassPoint = runInNewContext(stripTypeScriptTypes(source + '\n;GlassPoint'), { TouchType });
const touches = [{ windowX: 100, windowY: 200, x: 2, y: 3 }];
const down = new GlassPoint({ type: TouchType.Down, touches });
assert.ok(down.reaches(80, 180, 48, 40));
assert.ok(down.reaches(134, 180, 48, 40));
assert.ok(down.reaches(30, 272, 300, 44));
assert.ok(!down.reaches(30, 366, 300, 44));
assert.ok(!down.reaches(180, 280, 50, 42));
assert.ok(!down.reaches(100, 200, 0, 0));
const moved = new GlassPoint({ type: TouchType.Move, touches: [{ windowX: 270, windowY: 220 }] });
assert.ok(!moved.reaches(80, 180, 48, 40));
assert.ok(moved.reaches(250, 180, 48, 40));
for (const point of [new GlassPoint(), new GlassPoint({ type: TouchType.Cancel, touches }),
  new GlassPoint({ type: TouchType.Up, touches }), new GlassPoint({ type: TouchType.Move, touches: [] }),
  new GlassPoint({ type: TouchType.Move, touches: [...touches, ...touches] })]) {
  assert.ok(!point.reaches(0, 0, 360, 800));
}
console.log('Glass interaction: touch location, neighbouring controls, falloff, release and cancellation OK');
