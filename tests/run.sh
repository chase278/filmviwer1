#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cpp=entry/src/main/cpp
for mode in FV_AUTO FV_FORCE_SCALAR; do
  c++ -std=c++17 -O2 -D"$mode" -I"$cpp" tests/native.cpp "$cpp/film_negative_processor.cpp" -o "$tmp/$mode"
  "$tmp/$mode"
done
"$tmp/FV_AUTO" bench
cp entry/src/main/ets/common/FilmFilter.ets "$tmp/filter.mjs.ts"
cp tests/filter.mjs "$tmp/"
node --experimental-strip-types "$tmp/filter.mjs"
cp entry/src/main/ets/common/Zoom.ets "$tmp/zoom.mjs.ts"
cp tests/zoom.mjs "$tmp/"
node --experimental-strip-types "$tmp/zoom.mjs"
cp entry/src/main/ets/common/Framing.ets "$tmp/framing.mjs.ts"
cp tests/framing.mjs "$tmp/"
node --experimental-strip-types "$tmp/framing.mjs"
node --experimental-strip-types tests/camera-rotation.mjs
cp entry/src/main/ets/common/Meter.ets "$tmp/meter.mjs.ts"
cp tests/meter.mjs "$tmp/"
node --experimental-strip-types "$tmp/meter.mjs"
node --experimental-strip-types tests/meter-reader.mjs
node --experimental-strip-types tests/ruler-haptics.mjs
node --experimental-strip-types tests/glass-light.mjs
node --experimental-strip-types tests/image-service.mjs
