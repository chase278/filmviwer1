import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { test } from 'node:test';
import { setImmediate } from 'node:timers/promises';
import { runInNewContext } from 'node:vm';

const source = ['FilmFilter', 'Framing', 'ImageService'].map(name =>
  readFileSync(new URL('../entry/src/main/ets/common/' + name + '.ets', import.meta.url), 'utf8')
).join('\n').replace(/^import .*$/gm, '').replace(/^export /gm, '');
const code = stripTypeScriptTypes(source + '\n;({ ImageService, identityMatrix, buildFilterMatrix, FilterParams })');

function setup() {
  const requests = [], writes = [], events = [], cancelled = [], packed = [];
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
    PropertyKey: { ORIENTATION: 'Orientation' },
    createPixelMap: async (_, options) => pixel('copy', options.size),
    createImagePacker: () => ({
      async packToData(pm, options) {
        assert.equal(options.format, 'image/jpeg');
        assert.equal(options.quality, 95);
        const { width, height } = (await pm.getImageInfo()).size;
        packed.push([pm.id, width, height]);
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
  const info = (w = 4, h = 3) => ({ size: { width: w, height: h }, pixelFormat: 3 });
  function pixel(id, size) {
    return {
      id, isEditable: true, getImageInfo: async () => info(size.width, size.height), async readPixelsToBuffer() {},
      async crop(region) {
        size = region.size;
        events.push(['pixel crop', id, region.x, region.y, size.width, size.height]);
      },
      async flip(x, y) { events.push(['flip', id, x, y]); },
      async rotate(degrees) {
        if (degrees === 90 || degrees === 270) size = { width: size.height, height: size.width };
        events.push(['rotate', id, degrees]);
      },
      async release() { events.push('release ' + id); }
    };
  }
  function photo(id, width, height, orientation = 'Top-left') {
    return {
      getImageInfo: async () => info(width, height),
      getImageProperty: async key => key === 'Orientation' ? orientation : undefined,
      async createPixelMap(options) {
        assert.equal(options.editable, true);
        assert.equal(options.desiredPixelFormat, 3);
        if (options.desiredRegion) {
          const { x, y, size } = options.desiredRegion;
          events.push(['crop', id, x, y, size.width, size.height]);
        }
        events.push('decode ' + id);
        return pixel(id, options.desiredRegion?.size ?? info(width, height).size);
      },
      async release() { events.push('close ' + id); }
    };
  }
  return { service: new ImageService({}), matrix: buildFilterMatrix(new FilterParams()), identity: identityMatrix(),
    requests, events, writes, packed, cancelled, native, photo };
}

test('raw shots and an identity filter are saved without decode or JPEG recompression', async () => {
  const { service, identity, requests, writes } = setup();
  assert.equal(await service.saveShot('raw', null), true);
  assert.equal(await service.saveShot('zero', identity, 12), true);
  assert.equal(requests.length, 0);
  assert.deepEqual(writes, [['raw', undefined], ['zero', undefined]]);
});

test('raw and identity shots crop independently even when the second photo arrives first', async () => {
  const { service, identity, requests, photo, events, writes } = setup();
  const first = service.saveShot('1', null, 0, 1);
  const second = service.saveShot('2', identity, 0, 2);
  requests[1].deliver(photo('portrait', 3000, 4000));
  await setImmediate();
  requests[0].deliver(photo('square', 4032, 3024));
  assert.deepEqual(await Promise.all([first, second]), [true, true]);
  assert.deepEqual(events.filter(Array.isArray), [
    ['crop', 'portrait', 167, 0, 2666, 3999],
    ['crop', 'square', 504, 0, 3024, 3024]
  ]);
  assert.deepEqual(writes, [['2', 'portrait'], ['1', 'square']]);
});

test('fast filtered shot crops before applying EXIF orientation and the filter', async () => {
  const { service, matrix, requests, photo, events, writes, packed } = setup();
  const job = service.saveShot('3', matrix, 4032 * 3024, 2);
  assert.equal(requests[0].mode, 'fast');
  requests[0].deliver(photo('negative', 4032, 3024, 'Right-top'));
  assert.equal(await job, true);
  assert.deepEqual(events.filter(Array.isArray), [
    ['crop', 'negative', 0, 168, 4032, 2688],
    ['rotate', 'negative', 90],
    ['direct', 'negative', matrix[0]]
  ]);
  assert.deepEqual(writes, [['3', 'negative']]);
  assert.deepEqual(packed, [['negative', 2688, 4032]]);
});

test('a decoder returning the full JPEG still yields a centered square at the encoder', async () => {
  const { service, requests, photo, events, packed } = setup();
  const job = service.saveShot('1', null, 0, 1);
  const source = photo('full', 4000, 3000);
  const decode = source.createPixelMap;
  source.createPixelMap = opts => decode({ ...opts, desiredRegion: undefined });
  requests[0].deliver(source);
  assert.equal(await job, true);
  assert.deepEqual(events.filter(Array.isArray), [['pixel crop', 'full', 500, 0, 3000, 3000]]);
  assert.deepEqual(packed, [['full', 3000, 3000]]);
});

test('a failed crop reports the original fallback and frees the queue for a retry', async () => {
  const { service, requests, photo, events, writes } = setup();
  const job = service.saveShot('1', null, 0, 2);
  const bad = photo('bad', 4032, 3024);
  bad.createPixelMap = async () => { throw Error('decode failed'); };
  requests[0].deliver(bad);
  assert.equal(await job, false);
  assert.ok(events.includes('close bad'));
  const retry = service.saveShot('2', null, 0, 2);
  requests[1].deliver(photo('wide', 3840, 2160, '8'));
  assert.equal(await retry, true);
  assert.deepEqual(events.filter(Array.isArray), [
    ['crop', 'wide', 300, 0, 3240, 2160], ['rotate', 'wide', 270]
  ]);
  assert.deepEqual(writes, [['1', undefined], ['2', 'wide']]);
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
