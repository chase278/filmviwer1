import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';
import { test } from 'node:test';
import { setImmediate } from 'node:timers/promises';

// Exercise the real reader and EV calculation without CameraKit or a physical camera.
const source = ['Meter', 'MeterReader'].map(name =>
  readFileSync(new URL('../entry/src/main/ets/common/' + name + '.ets', import.meta.url), 'utf8')
).join('\n').replace(/^import .*$/gm, '').replace(/^export /gm, '');
const js = stripTypeScriptTypes(source + '\nMeterReader');

function setup(t) {
  t.mock.timers.enable({ apis: ['Date', 'setTimeout'] });
  const image = {
    ComponentType: { JPEG: 1 },
    PropertyKey: { F_NUMBER: 'f', EXPOSURE_TIME: 'time', ISO_SPEED_RATINGS: 'iso', EXPOSURE_BIAS_VALUE: 'bias' },
    createImageSource: tags => ({ getImageProperty: async key => tags[key], release: async () => {} })
  };
  const Reader = runInNewContext(js, { image, Date, setTimeout, clearTimeout });
  const reader = new Reader();
  const output = {
    on(name, fn) { assert.equal(name, 'photoAvailable'); this.send = fn; },
    capture: async () => {}
  };
  const session = {
    hasFlash: () => false,
    getPhysicalAperture: () => 2,
    onIsoInfoChange(fn) { this.iso = fn; },
    onExposureInfoChange(fn) { this.time = fn; },
    offIsoInfoChange() {},
    offExposureInfoChange() {}
  };
  const live = [], events = [];
  reader.onLive = ev => live.push(ev);
  reader.onShot = ev => events.push(ev);
  reader.onTimeout = () => events.push('timeout');
  reader.onFailure = () => events.push('failure');
  reader.attach(output);
  reader.start(session);
  return { reader, output, session, events, live, tick: ms => t.mock.timers.tick(ms) };
}

function frame() {
  return {
    main: { getComponent: async () => ({ byteBuffer: { f: '2', time: '1/16', iso: '100', bias: '0' } }) },
    released: false,
    async release() { this.released = true; }
  };
}

test('live EV settles without further metadata; bad readings clear and recover', t => {
  const { session, live, tick } = setup(t);
  session.iso({ iso: 100 });
  session.time({ exposureTime: 62500 });
  tick(125);
  assert.equal(live.at(-1), 6);
  session.time({ exposureTime: 41235 });
  tick(125);
  assert.equal(live.at(-1), 6.2);
  for (let i = 0; i < 10; i++) tick(125);
  assert.equal(live.at(-1), 6.6);
  const count = live.length;
  tick(1000);
  assert.equal(live.length, count);
  session.iso({ iso: 0 });
  tick(125);
  assert.equal(live.at(-1), null);
  session.iso({ iso: 100 });
  tick(125);
  assert.equal(live.at(-1), 6.6);
});

test('timeout retires output before retry and releases a late frame', async t => {
  const { reader, output, events, tick } = setup(t);
  let captures = 0;
  output.capture = async () => { captures++; };
  reader.measure();
  tick(0);
  tick(7000);
  reader.measure();
  tick(0);
  const late = frame();
  output.send(null, late);
  await setImmediate();
  assert.equal(captures, 1);
  assert.equal(late.released, true);
  assert.deepEqual(events, ['timeout']);
});

test('capture errors allow retry and old promise rejection cannot fail a new shot', async t => {
  const { reader, output, events, tick } = setup(t);
  output.capture = () => { throw new Error('busy'); };
  reader.measure();
  tick(0);
  assert.deepEqual(events, ['failure']);
  let rejectOld;
  output.capture = () => new Promise((resolve, reject) => { rejectOld = reject; });
  reader.measure();
  tick(0);
  output.send(new Error('camera'), null);
  output.capture = async () => {};
  reader.measure();
  tick(0);
  rejectOld(new Error('previous capture'));
  await setImmediate();
  const next = frame();
  output.send(null, next);
  await setImmediate();
  tick(8000);
  assert.equal(next.released, true);
  assert.deepEqual(events, ['failure', 'failure', 6]);
});
