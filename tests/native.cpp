#include "film_negative_processor.h"
#include <algorithm>
#include <cassert>
#include <cstdint>
#include <vector>
#include <cstdio>
#include <chrono>
#include <random>

using Film = FilmNegativeProcessor;
using Bytes = std::vector<uint8_t>;

void CheckMenuRim() {
    // The lit stripe lies outside the popup. It should bend into its left edge.
    constexpr int n = 240, stride = 256, w = 164, h = 162;
    Film::RimGeometry area{38, 39, n, n, n, n, 0, w, h, false};
    Bytes src(stride * n * 3 / 2, 128), out(w * h * 4, 0xac);
    for (int y = 0; y < n; ++y) {
        std::fill_n(src.begin() + stride * y, n, 16);
        std::fill_n(src.begin() + stride * y + 26, 6, 236);
    }
    const Bytes original = src;
    auto render = [&]() {
        return Film::MenuRim(src.data(), src.size(), out.data(), out.size(), n, n, stride, area);
    };
    auto pixel = [&](int x, int y) { return out.data() + (y * w + x) * 4; };
    assert(render());
    assert(pixel(1,81)[0] == 254 && pixel(1,81)[3] > 130);
    assert(pixel(10,81)[0] == 0 && pixel(10,81)[3] > 0);
    assert(pixel(82,81)[3] == 0 && pixel(0,0)[3] == 0);
    area.rotation = 90;
    assert(render() && pixel(82,1)[0] == 254 && pixel(1,81)[0] == 0);
    area.rotation = 180;
    assert(render() && pixel(w-2,81)[0] == 254);
    area.rotation = 270;
    assert(render() && pixel(82,h-2)[0] == 254);
    area.guideH = 120;
    assert(render() && pixel(82,h-2)[3] == 0);
    area.grid = true;
    assert(render() && pixel(1,61)[0] == 136);
    assert(src == original);
    assert(!Film::MenuRim(src.data(), src.size()-1, out.data(), out.size(), n, n, stride, area));
    assert(!Film::MenuRim(src.data(), src.size(), out.data(), out.size()-1, n, n, stride, area));
    assert(!Film::MenuRim(src.data(), src.size(), src.data(), src.size(), n, n, stride, area));
    area.rotation = 45;
    assert(!render());
    puts("Menu refraction, mask, grid, rotation and stride OK");
}

int main(int argc, char**) {
    if (argc > 1) {
        Bytes in(960*720*3/2), out(960*720*4);
        std::mt19937 rng(37);
        for (auto& x: in) x = rng();
        std::vector<double> ms;
        for (int i=0; i<220; ++i) {
            auto start=std::chrono::steady_clock::now();
            Film::Nv21ToRgba(in.data(),out.data(),960,720,960,960);
            auto elapsed=std::chrono::steady_clock::now()-start;
            if (i>=20) ms.push_back(std::chrono::duration<double,std::milli>(elapsed).count());
        }
        std::sort(ms.begin(),ms.end());
        printf("960x720 n=200 p50 %.3f ms p95 %.3f ms\n",ms[100],ms[189]);
        return 0;
    }
    CheckMenuRim();
    for (int w: {2, 14, 16, 18, 34, 960}) {
        const int h=64, ys=w+6, cs=w+4;
        Bytes in(ys*h+cs*h/2), out(w*h*4);
        std::mt19937 rng(w);
        for(auto& x: in) x = rng();
        Film::Nv21ToRgba(in.data(), out.data(),w,h,ys,cs);
        for(int j=0;j<h;++j) for(int i=0;i<w;++i){
            int y=74*(in[j*ys+i]-16), c=ys*h+(j/2)*cs+(i&~1);
            int v=in[c]-128, u=in[c+1]-128;
            auto clip=[](int x){return std::clamp((x+32)/64,0,255);};
            int o=(j*w+i)*4;
            assert(out[o]==clip(y+102*v) && out[o+1]==clip(y-25*u-52*v));
            assert(out[o+2]==clip(y+129*u) && out[o+3]==255);
        }
    }
    uint8_t red[]={81,81,81,81,240,90}, rgba[16]={};
    Film::Nv21ToRgba(red,rgba,2,2,2,0);
    assert(rgba[0]>249 && rgba[1]<3 && rgba[2]<3);
    Bytes tint(Film::ambientWidth*Film::ambientHeight*4);
    Film::AmbientNv21(red,tint.data(),2,2,2,2);
    for (size_t i=0; i<tint.size(); i+=4) {
        assert(tint[i]==rgba[0] && tint[i+1]==rgba[1] && tint[i+2]==rgba[2] && tint[i+3]==255);
    }
    Bytes raw={0,20,30,77,255,240,200,64,0,20,30,88};
    uint32_t hist[768]={};
    assert(Film::BuildHistogram(raw.data(),3,hist,2)==2);
    assert(hist[0]==2 && hist[276]==2 && hist[542]==2);
    float r,g,b;
    Film::SampleInverted(raw.data(),3,1,-1,-1,0,0,&r,&g,&b);
    assert(r==255 && g==235 && b==225);
    Bytes result(raw.size());
    Film::ApplyAffine(raw.data(),result.data(),3,-1,255,2,0,1,-100);
    Film::ApplyAffine(raw.data(),raw.data(),3,-1,255,2,0,1,-100);
    assert(raw==result && raw[0]==255 && raw[3]==77 && raw[5]==255 && raw[6]==100);
    Bytes mono={255,0,0,128,0,255,0,232};
    Film::ApplyAffine(mono.data(),mono.data(),2,0.2126f,0,0.7152f,0,0.0722f,0,true);
    assert(mono==Bytes({54,54,54,128,182,182,182,232}));
    const float mix[15]={.5,.5,0,0,0, 0,.5,.5,0,0, .25,0,.75,0,.2};
    Bytes color={20,60,100,128,80,200,40,255};
    Film::ApplyMatrix(color.data(),color.data(),2,mix);
    assert(color==Bytes({40,80,131,128,140,120,101,255}));
    const float gray[15]={.2,.7,.1,0,0, .2,.7,.1,0,0, .2,.7,.1,0,0};
    Film::ApplyMatrix(color.data(),color.data(),2,gray);
    assert(color==Bytes({77,77,77,128,122,122,122,255}));
    // The direct export must match the old packed buffer, including alpha,
    // and must leave the decoder's row padding untouched.
    const float neg[15]={-1,0,0,0,1, 0,-1.2f,0,0,1, 0,0,-1.4f,0,1};
    for (const auto* m : {neg, mix, gray}) {
        for (const int stride : {52, 56, 64}) {
            Bytes pixels(9 * stride, 0xac), packed(13 * 9 * 4), ref(packed.size());
            std::mt19937 rng(stride);
            for (auto& v : packed) v = rng();
            for (int y=0; y<9; ++y)
                std::copy_n(packed.begin()+y*52,52,pixels.begin()+y*stride);
            Film::ApplyMatrix(packed.data(),ref.data(),13*9,m);
            assert(Film::ApplyRows(pixels.data(),13,9,stride,m));
            for (int y=0; y<9; ++y) {
                assert(std::equal(ref.begin()+y*52,ref.begin()+(y+1)*52,pixels.begin()+y*stride));
                for (int x=52; x<stride; ++x) assert(pixels[y*stride+x]==0xac);
            }
        }
    }
    assert(!Film::ApplyRows(nullptr,2,1,8,mix));
    assert(!Film::ApplyRows(color.data(),2,1,7,mix));
    assert(!Film::ApplyRows(color.data(),2,SIZE_MAX,8,mix));
    assert(color==Bytes({77,77,77,128,122,122,122,255}));
    puts("NV21, affine, histogram, sampling OK");
}
