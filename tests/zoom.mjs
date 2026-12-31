import assert from 'node:assert/strict';
import { lensCaption, makePresets } from './zoom.mjs.ts';
const ratios=(lo,hi,points=[])=>makePresets(lo,hi,points).map(p=>p.ratio);
const pts=[{ratio:1,mm:24},{ratio:3.7,mm:89},{ratio:3.7,mm:89}];
assert.deepEqual(ratios(.5,50,pts),[.5,1,3.7]);
assert.deepEqual(ratios(.625,20),[.625,1,2,3]);
assert.deepEqual(ratios(1,1,pts),[1]);
assert.deepEqual(ratios(.7,1.8,pts),[.7,1,1.8]);
assert.equal(makePresets(.5,50,pts)[1].mm,24);
console.log('Zoom ranges, minimum, duplicate points and equivalent mm OK');

assert.deepEqual(ratios(.55,100,pts),[.55,1,3.7]);
const nova = makePresets(0.55,100,[{ratio:3.7,mm:88},{ratio:1,mm:24}]);
assert.deepEqual(nova.map(p=>p.label),['0.6×','1×','3.7×']);
assert.equal(nova[0].ratio,0.55);
assert.equal(nova[2].mm,88);
assert.equal(makePresets(0.54999999,5,[])[0].label,'0.6×');
console.log('Wide label and unrounded hardware request OK');

assert.equal(lensCaption(nova, 1, 3.7, 3.7), '3.7×  ·  88 mm');
assert.equal(lensCaption(nova, 3.7, 1, 1), '1×  ·  24 mm');
assert.equal(lensCaption(nova, 1, .55, .55), '0.6×');
assert.equal(lensCaption(nova, 1, 1, 1), '');
assert.equal(lensCaption(nova, 1, 3.7, 1), '');
assert.equal(lensCaption(nova, 1, 3.7, 2), '');
assert.equal(lensCaption(nova, 1, 1.54, 1.54), '');
console.log('Lens notice: changed presets, missing focal metadata, repeat and failure suppression OK');

import { railIndex } from './zoom.mjs.ts';
assert.equal(railIndex(nova,0.55),0);
assert.equal(railIndex(nova,1),1);
assert.equal(railIndex(nova,3.7),2);
assert.equal(railIndex(nova,20),2);
assert(Math.abs(railIndex(nova,Math.sqrt(.55))-.5)<1e-6);
assert.equal(railIndex([],1),0);
console.log('Lens rail: continuous position, optical stops and boundary clamping OK');
