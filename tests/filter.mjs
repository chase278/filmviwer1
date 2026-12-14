import assert from 'node:assert/strict';
import { FilterParams, buildFilterMatrix, wbFromCast, identityMatrix } from './filter.mjs.ts';
const p = new FilterParams();
const base = [222, 166, 91];
[p.wbR, p.wbG, p.wbB] = wbFromCast(...base.map(x => 255 - x));
const apply = (m, rgb) => rgb.map((x,i) => x*m[6*i] + 255*m[5*i+4]);
for (const ch of [p.levelsR,p.levelsG,p.levelsB]) { ch.lo=46; ch.hi=190; }
for (const v of apply(buildFilterMatrix(p),base)) assert(Math.abs(v)<1e-8);
const mid = base.map(x=>x*.7);
const neutral = apply(buildFilterMatrix(p),mid);
assert(Math.abs(neutral[0]-neutral[2])<1e-8);
p.colorAdj=1;
const warm = apply(buildFilterMatrix(p),mid);
assert(warm[0]>neutral[0] && warm[2]<neutral[2]);
p.intensity=.5;
const mixed=apply(buildFilterMatrix(p),mid);
mixed.forEach((x,i)=>assert(Math.abs(x-(mid[i]+warm[i])/2)<1e-8));
p.intensity=0;
assert.deepEqual(buildFilterMatrix(p),identityMatrix());
console.log('Filter: base, neutral, warmth, intensity OK');

p.intensity=1;
p.mono=true;
const mono=buildFilterMatrix(p);
for (const i of [5,10]) assert.deepEqual(mono.slice(i,i+5),mono.slice(0,5));
assert(Math.abs(mono[0]*222+mono[1]*166+mono[2]*91+mono[4]*255)<1e-6);
console.log('Monochrome matrix OK');
