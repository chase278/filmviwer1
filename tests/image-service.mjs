import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { test } from 'node:test';
import { setImmediate } from 'node:timers/promises';
import { runInNewContext } from 'node:vm';

const source = ['FilmFilter', 'ImageService'].map(name =>
  readFileSync(new URL('../entry/src/main/ets/common/' + name + '.ets', import.meta.url), 'utf8')
).join('\n').replace(/^import .*$/gm, '').replace(/^export /gm, '');
const code = stripTypeScriptTypes(source + '\n;({ ImageService, identityMatrix, buildFilterMatrix, FilterParams })');

function setup() {
  const requests = [], writes = [], events = [], cancelled = [];
  const photoAccessHelper = {
    DeliveryMode: { HIGH_QUALITY_MODE: 'full', FAST_MODE: 'fast' },
    MediaAssetManager: {
      async requestImage(ctx, id, opts, handler) {
        requests.push({ id, mode: opts.deliveryMode, deliver: handler.onDataPrepared });
        return id;
      },
      async cancelRequest(ctx, id) { cancelled.push(id); }
    },
    ResourceType: { IMAGE_RESOURCE: 1 },
    MediaAssetChangeRequest: class {
      constructor(id) { this.id = id; }
      addResource(type, jpg) { this.jpg = jpg; }
      saveCameraPhoto() { this.save = true; }
    },
    getPhotoAccessHelper: () => ({ async applyChanges(change) {
      assert.ok(change.save);
      writes.push([change.id, change.jpg]);
    } })
  };
  const image = {
    PixelMapFormat: { RGBA_8888: 3 },
    createPixelMap: async () => pixel('copy'),
    createImagePacker: () => ({
      async packToData(pm, options) {
        assert.equal(options.format, 'image/jpeg');
        assert.equal(options.quality, 95);
        return pm.id;
      },
      async release() { events.push('packer released'); }
    })
  };
  const native = {
    async tryApplyPixelMap(pm, matrix) { events.push(['direct', pm.id, matrix[0]]); return true; },
    async applyAffine(src) { events.push('legacy'); return src; }
  };
  const { ImageService, identityMatrix, buildFilterMatrix, FilterParams } = runInNewContext(code, {
    image, native, photoAccessHelper, hilog: { info() {}, warn() {} }, setTimeout, clearTimeout, Date
  });
  const info = (w = 4) => ({ size: { width: w, height: 3 }, pixelFormat: 3 });
  function pixel(id) {
    return {
      id, isEditable: true, getImageInfo: async () => info(), async readPixelsToBuffer() {},
      async release() { events.push('release ' + id); }
    };
  }
  function photo(id, width) {
    return {
      getImageInfo: async () => info(width),
      async createPixelMap(options) {
        assert.equal(options.editable, true);
        assert.equal(options.desiredPixelFormat, 3);
        events.push('decode ' + id);
        return pixel(id);
      },
      async release() { events.push('close ' + id); }
    };
  }
  return { service: new ImageService({}), matrix: buildFilterMatrix(new FilterParams()), identity: identityMatrix(),
    requests, events, writes, cancelled, native, photo };
}

test('raw shots and an identity filter are saved without decode or JPEG recompression', async () => {
  const { service, identity, requests, writes } = setup();
  assert.equal(await service.saveShot('raw', null), true);
  assert.equal(await service.saveShot('zero', identity, 12), true);
  assert.equal(requests.length, 0);
  assert.deepEqual(writes, [['raw', undefined], ['zero', undefined]]);
});

test('two full-quality sources start immediately, while decoded pixel maps never overlap', async () => {
  const { service, matrix, requests, native, photo, events, writes } = setup();
  const first = service.saveShot('1', matrix);
  const second = service.saveShot('2', matrix);
  assert.deepEqual(requests.map(r => [r.id, r.mode]), [['1', 'full'], ['2', 'full']]);
  let finish;
  const wait = new Promise(resolve => { finish = resolve; });
  native.tryApplyPixelMap = async pm => { if (pm.id === 'A') await wait; return true; };
  requests[0].deliver(photo('A'));
  requests[1].deliver(photo('B'));
  await setImmediate();
  assert.deepEqual(events, ['decode A', 'close A']);
  finish();
  assert.deepEqual(await Promise.all([first, second]), [true, true]);
  assert.deepEqual(writes, [['1', 'A'], ['2', 'B']]);
  assert.ok(events.indexOf('release A') < events.indexOf('decode B'));
  assert.equal(events.filter(e => e === 'release A').length, 1);
  assert.equal(events.filter(e => e === 'release B').length, 1);
});

test('fast export accepts full resolution but discards a small first-stage image', async () => {
  const { service, matrix, requests, photo, events, writes } = setup();
  const first = service.saveShot('1', matrix, 12);
  requests[0].deliver(photo('ready'));
  assert.equal(await first, true);
  const second = service.saveShot('2', matrix, 12);
  requests[1].deliver(photo('thumb', 2));
  await setImmediate();
  requests[2].deliver(photo('full'));
  assert.equal(await second, true);
  assert.deepEqual(requests.map(r => r.mode), ['fast', 'fast', 'full']);
  assert.ok(events.includes('close thumb') && !events.includes('decode thumb'));
  assert.deepEqual(writes, [['1', 'ready'], ['2', 'full']]);
});

test('failure keeps the original, the next job can use the legacy path and releases both maps', async () => {
  const { service, matrix, native, requests, photo, events, writes } = setup();
  native.tryApplyPixelMap = async pm => { if (pm.id === 'bad') throw Error('unlock'); return false; };
  const a = service.saveShot('1', matrix), b = service.saveShot('2', matrix);
  requests[0].deliver(photo('bad'));
  requests[1].deliver(photo('normal'));
  assert.deepEqual(await Promise.all([a, b]), [false, true]);
  assert.deepEqual(writes, [['1', undefined], ['2', 'copy']]);
  assert.deepEqual(events.filter(e => e.startsWith('release ')), ['release bad', 'release copy', 'release normal']);
  assert.equal(events.filter(e => e === 'legacy').length, 1);
});

test('timeout cancels the request and releases a late source without writing twice', async t => {
  t.mock.timers.enable({ apis: ['setTimeout'] });
  const { service, matrix, requests, photo, events, writes, cancelled } = setup();
  const job = service.saveShot('time', matrix);
  t.mock.timers.tick(15001);
  assert.equal(await job, false);
  requests[0].deliver(photo('late'));
  assert.deepEqual(cancelled, ['time']);
  assert.deepEqual(events, ['close late']);
  assert.deepEqual(writes, [['time', undefined]]);
});
