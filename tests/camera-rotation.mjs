import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { test } from 'node:test';
import { runInNewContext } from 'node:vm';

const source = readFileSync(new URL('../entry/src/main/ets/common/CameraController.ets', import.meta.url), 'utf8')
  .replace(/^import .*$/gm, '').replace(/^export /gm, '');
const code = stripTypeScriptTypes(source + '\nCameraController');

test('preview selection follows the photo aspect on a device with multiple preview formats', () => {
  const pick = runInNewContext(stripTypeScriptTypes(source + '\npickProfile'));
  const wide = { size: { width: 1920, height: 1080 } };
  const standard = { size: { width: 1440, height: 1080 } };
  const options = [wide, standard];
  assert.equal(pick(options, 2100000, 2100000, 16 / 9), wide);
  assert.equal(pick(options, 2100000, 2100000, 4 / 3), standard);
});

function setup(sensor, foldable = false) {
  const listeners = new Map();
  const display = {
    rotation: 0,
    getDefaultDisplaySync() { return this; },
    isFoldable: () => foldable,
    on(name, fn) { listeners.set(name, fn); },
    off(name, fn) { if (listeners.get(name) === fn) listeners.delete(name); }
  };
  const Controller = runInNewContext(code, { display, hilog: { info() {}, warn() {} } });
  const cam = new Controller({});
  const device = { cameraOrientation: sensor };
  const queries = [], surface = [], overlays = [], captures = [];
  const output = {
    getPreviewRotation(degrees) {
      queries.push(degrees);
      return (sensor + degrees) % 360;
    },
    setPreviewRotation(angle, locked) { surface.push([angle, locked]); },
    async release() {}
  };
  cam.prevOutDisp = output;
  cam.photoOut = {
    getPhotoRotation: degrees => degrees === undefined ? 270 : (sensor + degrees) % 360,
    async capture(options) { captures.push(options?.rotation); },
    async release() {}
  };
  cam.onPreviewRotation = angle => overlays.push(angle);
  cam.followDisplay(device, output);
  function rotate(rotation) {
    display.rotation = rotation;
    listeners.get('change')(0);
  }
  return { cam, listeners, output, rotate, queries, surface, overlays, captures };
}

test('tablet and phone previews follow all rotations, including 180 degrees without a resize', () => {
  for (const sensor of [0, 90, 180, 270]) {
    const { cam, listeners, rotate, queries, surface, overlays } = setup(sensor);
    for (const rotation of [2, 1, 3, 0]) rotate(rotation);
    const degrees = [0, 180, 90, 270, 0];
    const expected = degrees.map(d => (d + sensor) % 360);
    assert.deepEqual(queries, degrees);
    assert.deepEqual(surface, expected.map(angle => [angle, false]));
    assert.deepEqual(overlays, expected);
    assert.equal(listeners.size, 1);
    cam.release();
    assert.equal(listeners.size, 0);
  }
});

test('switching foldable screens re-queries the camera even at the same display angle', () => {
  const { cam, listeners, output, overlays, surface } = setup(90, true);
  const fold = listeners.get('foldDisplayModeChange');
  output.getPreviewRotation = () => 270;
  fold(1);
  assert.deepEqual(overlays, [90, 270]);
  assert.deepEqual(surface, [[90, false], [270, false]]);
  cam.release();
  assert.equal(listeners.size, 0);
  fold(2);
  assert.equal(overlays.length, 2);
});

test('an unavailable rotation query falls back to sensor plus screen and still updates both views', () => {
  const { rotate, output, overlays, surface } = setup(270);
  output.getPreviewRotation = () => undefined;
  rotate(1);
  output.getPreviewRotation = () => { throw Error('camera service'); };
  rotate(2);
  assert.deepEqual(overlays, [270, 0, 90]);
  assert.deepEqual(surface, [[270, false], [0, false], [90, false]]);
});

test('capture follows the displayed frame even if automatic gravity detection disagrees', async () => {
  const { rotate, cam, captures } = setup(90);
  rotate(1);
  await cam.capture();
  rotate(3);
  await cam.capture();
  cam.photoOut.getPhotoRotation = () => { throw Error('no orientation'); };
  await cam.capture();
  assert.deepEqual(captures, [180, 0, undefined]);
});
