import assert from 'node:assert/strict';
import { FRAME_PITCH, framePosition, previewRatio } from './framing.mjs.ts';

assert.equal(previewRatio(1440, 1080), '4:3');
assert.equal(previewRatio(720, 960), '4:3');
assert.equal(previewRatio(1080, 1920), '16:9');
assert.equal(previewRatio(0, 0), '4:3');
assert.equal(previewRatio(1200, 1800), '3:2');
assert.equal(previewRatio(1000, 1000), '1:1');
for (const index of [0, 1, 2]) assert.equal(framePosition(FRAME_PITCH * index), index);
assert.equal(framePosition(FRAME_PITCH / 2), 0.5);
assert.equal(Math.round(framePosition(FRAME_PITCH / 2 - 1)), 0);
assert.equal(Math.round(framePosition(FRAME_PITCH / 2 + 1)), 1);
assert.equal(Math.round(framePosition(1.51 * FRAME_PITCH)), 2);
assert.ok(framePosition(-100) >= -0.06 && framePosition(-100) < 0);
assert.ok(framePosition(300) <= 2.06 && framePosition(300) > 2);
console.log('Viewfinder ratios, continuous drag, snapping and edge resistance OK');
