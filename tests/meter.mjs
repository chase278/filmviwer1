import assert from 'node:assert/strict';
import { GATES, FOCALS, SPEEDS, STOPS, TIMES, CORRECTIONS, rulerPosition, ev100, exifNumber, recommend, nearest, planFrame, timeLabel } from './meter.mjs.ts';
const near=(a,b)=>assert(Math.abs(a-b)<1e-8, a+' vs '+b);
for (const values of [FOCALS, SPEEDS, STOPS, TIMES, CORRECTIONS]) {
  const pitch = values === CORRECTIONS ? 22 : values === TIMES ? 48 : 38;
  for (let i = 0; i < values.length; i++) {
    const at = dx => values[Math.round(rulerPosition(i, dx, pitch, values.length))];
    assert.equal(at(0), values[i]);
    assert.equal(at(-pitch * 0.49), values[i]);
    assert.equal(at(pitch * 0.51), values[Math.max(0, i - 1)]);
    assert.equal(at(-pitch), values[Math.min(values.length - 1, i + 1)]);
    assert.equal(at(10000), values[0]);
    assert.equal(at(-10000), values.at(-1));
  }
}
near(rulerPosition(5, 9.5, 38, 23), 4.75);
near(CORRECTIONS[rulerPosition(9, -22, 22, 19)], 1/3);
near(CORRECTIONS[rulerPosition(9, 22, 22, 19)], -1/3);
console.log('Meter ruler: all focal lengths, ISO, apertures, shutter times and EV stops OK');
near(exifNumber('f/1.4'),1.4);
near(exifNumber('28/10'),2.8);
near(exifNumber('1/100 sec.'),.01);
near(exifNumber('0,125 s'),.125);
near(exifNumber('ISO 160'),160);
near(exifNumber('-1/3 EV'),-1/3);
for(const bad of ['0/0','5/0','', 'iso unknown', '1/100s x']) assert(Number.isNaN(exifNumber(bad)));
near(ev100(16,1/128,100),15);
near(ev100(16,1/64,100,1),15);
near(ev100(1.4,.01,160),Math.log2(122.5));
for(const bad of [0,NaN,-1,Infinity]) {
  assert(Number.isNaN(ev100(bad,.01,100)));
  assert(Number.isNaN(ev100(4,bad,100)));
  assert(Number.isNaN(ev100(4,.01,bad)));
}
near(recommend(15,100,0,16,1,true),1/128);
near(recommend(15,200,0,16,1,true),1/256);
near(recommend(15,100,1,16,1,true),1/64);
near(recommend(15,100,0,1,1/128,false),16);
near(recommend(15,400,0,1,1/128,false),32);
near(nearest(TIMES,1/128),1/125);
assert.equal(timeLabel(1/125),'1/125');
assert.equal(timeLabel(65),'1分5秒');
for(const g of GATES) for(const f of FOCALS) for(const [w,h] of [[300,400],[400,300]]) {
 const p=planFrame(g,f,24,.55,100,w,h);
 assert(p.width<=w+1e-8 && p.height<=h+1e-8);
 near(p.width/p.height,w>h?g.long/g.short:g.short/g.long);
 assert(p.zoom>=.55 && p.zoom<=100);
 if(!p.limited) near(Math.hypot(p.width,p.height)/Math.hypot(w,h),24*p.zoom/p.equivalent);
}
near(planFrame(GATES[0],50,24,.55,100,300,400).equivalent,50);
assert.equal(Math.round(planFrame(GATES[2],80,24,.55,100,300,400).equivalent),44);
assert(planFrame(GATES[4],24,24,.55,100,300,400).limited);
console.log('Meter: metadata, EV100, exposure pairs, compensation, shutter speeds and all film gates OK');
