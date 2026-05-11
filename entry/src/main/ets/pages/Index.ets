import { camera } from '@kit.CameraKit';
import { image } from '@kit.ImageKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { fileIo } from '@kit.CoreFileKit';
import { fileUri } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { common, abilityAccessCtrl } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';

const TAG = 'FilmViewer';

// ── Types ──────────────────────────────────────────────
interface BColor { r: number; g: number; b: number; }
interface ZoomPreset { label: string; ratio: number; }
function C(r: number, g: number, b: number): BColor { return { r, g, b }; }

function clamp(v: number, lo: number, hi: number): number { return v < lo ? lo : v > hi ? hi : v; }
function stCh(v: number, lo: number, hi: number): number {
  if (hi <= lo) return v;
  return clamp(Math.round((v - lo) / (hi - lo) * 255), 0, 255);
}

function sampleInverted(px: ArrayBuffer, w: number, h: number,
  sx: number, sy: number, sr: number): BColor {
  const d = new Uint8Array(px);
  let rs = 0, gs = 0, bs = 0, cnt = 0;
  for (let y = Math.max(0, sy - sr); y <= Math.min(h - 1, sy + sr); y++)
    for (let x = Math.max(0, sx - sr); x <= Math.min(w - 1, sx + sr); x++) {
      const i = (y * w + x) * 4;
      rs += (255 - d[i]); gs += (255 - d[i + 1]); bs += (255 - d[i + 2]); cnt++;
    }
  const n = cnt > 0 ? cnt : 1;
  return C(rs / n, gs / n, bs / n);
}

function wbFromCast(cast: BColor): BColor {
  const m = Math.max(cast.r, cast.g, cast.b);
  return C(m / Math.max(1, cast.r), m / Math.max(1, cast.g), m / Math.max(1, cast.b));
}

function negToPos(px: ArrayBuffer, w: number, h: number, wb: BColor, intensity: number): ArrayBuffer {
  const s = new Uint8Array(px), d = new Uint8Array(w * h * 4), total = w * h;
  for (let i = 0; i < total; i++) {
    const idx = i * 4;
    const origR = s[idx], origG = s[idx + 1], origB = s[idx + 2];
    let r = clamp((255 - origR) * wb.r, 0, 255);
    let g = clamp((255 - origG) * wb.g, 0, 255);
    let b = clamp((255 - origB) * wb.b, 0, 255);
    d[idx] = clamp(Math.round(origR + (r - origR) * intensity), 0, 255);
    d[idx + 1] = clamp(Math.round(origG + (g - origG) * intensity), 0, 255);
    d[idx + 2] = clamp(Math.round(origB + (b - origB) * intensity), 0, 255);
    d[idx + 3] = s[idx + 3];
  }
  let rMin = 255, rMax = 0, gMin = 255, gMax = 0, bMin = 255, bMax = 0;
  for (let i = 0; i < total; i++) {
    const idx = i * 4;
    if (d[idx] < rMin) rMin = d[idx]; if (d[idx] > rMax) rMax = d[idx];
    if (d[idx + 1] < gMin) gMin = d[idx + 1]; if (d[idx + 1] > gMax) gMax = d[idx + 1];
    if (d[idx + 2] < bMin) bMin = d[idx + 2]; if (d[idx + 2] > bMax) bMax = d[idx + 2];
  }
  for (let i = 0; i < total; i++) {
    const idx = i * 4;
    d[idx] = stCh(d[idx], rMin, rMax);
    d[idx + 1] = stCh(d[idx + 1], gMin, gMax);
    d[idx + 2] = stCh(d[idx + 2], bMin, bMax);
  }
  return d.buffer;
}

function pick34(profiles: Array<camera.Profile>, targetMp: number): camera.Profile {
  let best = profiles[0], bestScore = Number.MAX_VALUE;
  for (const p of profiles) {
    const r = p.size.width / p.size.height;
    const d = Math.min(Math.abs(r - 0.75), Math.abs(r - 1.333));
    if (d > 0.15) continue;
    const s = Math.abs(p.size.width * p.size.height - targetMp) + d * 50000000;
    if (s < bestScore) { bestScore = s; best = p; }
  }
  return best;
}

// ── Page ───────────────────────────────────────────────

@Entry
@Component
struct Index {
  private xCtl: XComponentController = new XComponentController();
  private surfId: string = '';
  private imgRcv: image.ImageReceiver | null = null;
  private imgRcvSurfId: string = '';
  private camMgr: camera.CameraManager | null = null;
  private camIn: camera.CameraInput | null = null;
  private prevOutDisp: camera.PreviewOutput | null = null;
  private prevOutCap: camera.PreviewOutput | null = null;
  private photoOut: camera.PhotoOutput | null = null;
  private sess: camera.PhotoSession | null = null;
  private dev: camera.CameraDevice | null = null;
  private prevW: number = 1440; private prevH: number = 1080;
  private zoomMin: number = 0.6; private zoomMax: number = 5;
  private wb: BColor = C(1, 1, 1);

  @State started: boolean = false;
  @State isNeg: boolean = false;
  @State sampling: boolean = false;
  @State showSave: boolean = false;
  @State liveOn: boolean = false;
  @State status: string = 'Press Start';
  @State cachePath: string = '';
  @State hasWb: boolean = false;
  @State negIntensity: number = 1.0;
  @State colorAdj: number = 0.0;
  @State pvw: number = 360; @State pvh: number = 480;
  @State negPm: PixelMap | null = null;
  @State zoomIdx: number = 1;
  @State castR: number = 128; @State castG: number = 128; @State castB: number = 128;
  @State wbR: number = 1; @State wbG: number = 1; @State wbB: number = 1;

  aboutToAppear(): void { }
  aboutToDisappear(): void { this.release(); }
  onPageShow(): void { if (this.surfId.length > 0 && !this.started) this.doStart(); }
  onPageHide(): void { this.release(); }
  onXCompLoad(): void { this.surfId = this.xCtl.getXComponentSurfaceId(); }
  private ctx(): common.UIAbilityContext { return getContext(this) as common.UIAbilityContext; }

  // ── Permission ────────────────────────────────────────
  async reqPerm(): Promise<boolean> {
    try {
      const c = this.ctx(); const m = abilityAccessCtrl.createAtManager();
      const s = await m.checkAccessToken(c.applicationInfo.accessTokenId, 'ohos.permission.CAMERA');
      if (s === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED) return true;
      const r = await m.requestPermissionsFromUser(c, ['ohos.permission.CAMERA']);
      return r.authResults[0] === 0;
    } catch (_) { return false; }
  }

  // ── Start ─────────────────────────────────────────────
  async doStart(): Promise<void> {
    this.status = 'Requesting permission...';
    if (!(await this.reqPerm())) { this.status = 'Permission denied'; return; }
    this.status = 'Starting...';
    try {
      this.camMgr = camera.getCameraManager(this.ctx());
      const cams = this.camMgr.getSupportedCameras();
      if (cams.length === 0) { this.status = 'No camera'; return; }
      this.dev = cams[0];
      for (const c of cams) {
        if (c.cameraPosition === camera.CameraPosition.CAMERA_POSITION_BACK) { this.dev = c; break; }
      }
      await this.buildSession();
      this.started = true; this.status = 'Ready - sample film base';
    } catch (e) { this.status = 'Error: ' + String(e); }
  }

  async buildSession(): Promise<void> {
    if (this.surfId.length === 0) return;
    this.release();
    const d = this.dev!;
    this.camIn = this.camMgr!.createCameraInput(d);
    await this.camIn.open();
    const modes = this.camMgr!.getSupportedSceneModes(d);
    const mode = modes[0];
    const cap = this.camMgr!.getSupportedOutputCapability(d, mode);

    const pp = pick34(cap.previewProfiles, 2_000_000);
    const fp = pick34(cap.photoProfiles, 12_000_000);
    this.prevW = pp.size.width; this.prevH = pp.size.height;
    this.pvw = 360; this.pvh = 480;
    this.xCtl.setXComponentSurfaceSize({ surfaceWidth: pp.size.width, surfaceHeight: pp.size.height });

    // Channel 1: XComponent surface → display
    this.prevOutDisp = this.camMgr!.createPreviewOutput(pp, this.surfId);

    // Channel 2: ImageReceiver → frame capture (dual-channel, official pattern)
    this.imgRcv = image.createImageReceiver(
      { width: pp.size.width, height: pp.size.height },
      image.ImageFormat.JPEG, 8
    );

    // CRITICAL: register callback BEFORE getSurfaceId (establishes consumer connection)
    let frameCount: number = 0;
    let procLock: boolean = false;
    this.imgRcv.on('imageArrival', () => {
      frameCount++;
      if (frameCount % 60 === 0) {
        hilog.info(0x0000, TAG, 'imageArrival #%{public}d (neg=%{public}s)', frameCount, String(this.isNeg));
      }
      // Always read the image to maintain consumer connection!
      if (procLock) return;
      procLock = true;

      this.imgRcv!.readLatestImage((err: BusinessError, img: image.Image) => {
        if (err) {
          hilog.error(0x0000, TAG, 'readLatestImage err: code=%{public}d', err.code);
          procLock = false; return;
        }
        if (!img) { procLock = false; return; }
        const imgW: number = img.size.width;
        const imgH: number = img.size.height;

        // Only process in negative mode
        if (!this.isNeg) { img.release(); procLock = false; return; }

        img.getComponent(image.ComponentType.JPEG, (compErr: BusinessError,
          comp: image.Component) => {
          if (compErr || !comp || !comp.byteBuffer) { img.release(); procLock = false; return; }
          const bufSize: number = comp.byteBuffer.byteLength;
          const stride: number = comp.rowStride;
          const expectSize: number = Math.ceil(imgW * imgH * 1.5);
          if (frameCount % 60 === 0) {
            hilog.info(0x0000, TAG, 'getComponent OK: buf=%{public}d expect=%{public}d stride=%{public}d',
              bufSize, expectSize, stride);
          }
          this.doProcessFrame(comp.byteBuffer, imgW, imgH, stride).then(() => {
            img.release(); procLock = false;
          }).catch((e: Error) => {
            hilog.error(0x0000, TAG, 'doProcessFrame err: %{public}s', e.message);
            img.release(); procLock = false;
          });
        });
      });
    });

    // Now get surface ID (after callback registration — critical for consumer connection)
    this.imgRcvSurfId = await this.imgRcv.getReceivingSurfaceId();
    this.prevOutCap = this.camMgr!.createPreviewOutput(pp, this.imgRcvSurfId);

    this.photoOut = this.camMgr!.createPhotoOutput(fp);
    if (this.photoOut.isMovingPhotoSupported()) this.liveOn = false;

    this.sess = this.camMgr!.createSession(mode) as camera.PhotoSession;
    this.sess.beginConfig();
    this.sess.addInput(this.camIn!);
    this.sess.addOutput(this.prevOutDisp);
    this.sess.addOutput(this.prevOutCap);
    this.sess.addOutput(this.photoOut!);
    await this.sess.commitConfig();
    await this.sess.start();

    try { const zr = this.sess.getZoomRatioRange(); this.zoomMin = zr[0]; this.zoomMax = zr[1]; }
    catch (_) { this.zoomMin = 0.6; this.zoomMax = 5; }
    this.zoomIdx = 1; this.wb = C(1, 1, 1); this.hasWb = false;
  }

  // ── Zoom ──────────────────────────────────────────────
  buildZoomPresets(): Array<ZoomPreset> {
    const arr: Array<ZoomPreset> = [];
    const cfg: Array<ZoomPreset> = [
      { label: '0.6x', ratio: 0.6 }, { label: '1x', ratio: 1.0 }, { label: '3x', ratio: 3.0 }
    ];
    for (const p of cfg) {
      if (p.ratio >= this.zoomMin && p.ratio <= this.zoomMax) arr.push(p);
    }
    if (arr.length === 0) arr.push({ label: '1x', ratio: 1.0 });
    return arr;
  }

  async doZoom(idx: number): Promise<void> {
    if (!this.sess) return;
    const presets = this.buildZoomPresets();
    if (idx >= presets.length) return;
    try { this.sess.setZoomRatio(presets[idx].ratio); this.zoomIdx = idx; this.status = presets[idx].label; }
    catch (_) { }
  }

  // ── Live ──────────────────────────────────────────────
  async toggleLive(): Promise<void> {
    if (!this.photoOut) return;
    this.liveOn = !this.liveOn;
    try {
      if (this.photoOut.isMovingPhotoSupported()) {
        this.photoOut.enableMovingPhoto(this.liveOn);
        this.status = this.liveOn ? 'LIVE on' : 'LIVE off';
      } else { this.status = 'Not supported'; this.liveOn = false; }
    } catch (_) { this.liveOn = false; }
  }

  // ── Release ───────────────────────────────────────────
  release(): void {
    if (this.imgRcv) {
      try { this.imgRcv.off('imageArrival'); } catch (_) { }
    }
    if (this.negPm) { try { this.negPm.release(); } catch (_) { } this.negPm = null; }
    try {
      if (this.sess) { this.sess.stop(); this.sess.release(); this.sess = null; }
      if (this.camIn) { this.camIn.close(); this.camIn = null; }
      if (this.prevOutDisp) { this.prevOutDisp.release(); this.prevOutDisp = null; }
      if (this.prevOutCap) { this.prevOutCap.release(); this.prevOutCap = null; }
      if (this.photoOut) { this.photoOut.release(); this.photoOut = null; }
      if (this.imgRcv) { this.imgRcv.release(); this.imgRcv = null; }
    } catch (_) { }
    this.started = false;
  }

  // ── Process NV21 frame from ImageReceiver (called by imageArrival callback) ──
  async doProcessFrame(data: ArrayBuffer, w: number, h: number, stride: number): Promise<void> {
    let pixelMap: image.PixelMap;
    if (stride === w) {
      pixelMap = await image.createPixelMap(data, {
        size: { height: Math.ceil(h * 1.5), width: w },
        srcPixelFormat: image.PixelMapFormat.NV21
      });
    } else {
      const dst = new Uint8Array(Math.ceil(w * h * 1.5));
      const src = new Uint8Array(data);
      for (let j = 0; j < Math.ceil(h * 1.5); j++) {
        const off = j * stride;
        const rowEnd = Math.min(off + w, src.length);
        if (rowEnd > off) dst.set(src.slice(off, rowEnd), j * w);
      }
      pixelMap = await image.createPixelMap(dst.buffer, {
        size: { height: Math.ceil(h * 1.5), width: w },
        srcPixelFormat: image.PixelMapFormat.NV21
      });
    }
    const rgbaBuf = new ArrayBuffer(w * h * 4);
    await pixelMap.readPixelsToBuffer(rgbaBuf);
    const adj = this.colorAdj;
    const wbR = clamp(this.wb.r + adj * 0.5, 0.1, 5);
    const wbG = clamp(this.wb.g, 0.1, 5);
    const wbB = clamp(this.wb.b - adj * 0.3, 0.1, 5);
    const out = negToPos(rgbaBuf, w, h, C(wbR, wbG, wbB), this.negIntensity);
    const newPm = await image.createPixelMap(out, {
      srcPixelFormat: image.PixelMapFormat.RGBA_8888,
      pixelFormat: image.PixelMapFormat.RGBA_8888,
      size: { width: w, height: h }, editable: false
    });
    if (this.negPm) { try { this.negPm.release(); } catch (_) { } }
    this.negPm = newPm;
    pixelMap.release();
  }

  // ── Sample (from XComponent surface for simplicity) ───
  async doSample(): Promise<void> {
    if (!this.started) return;
    this.sampling = true; this.status = 'Sampling inverted...';
    try {
      const pm = await image.createPixelMapFromSurface(this.surfId,
        { size: { width: this.prevW, height: this.prevH }, x: 0, y: 0 });
      if (!pm) { this.status = 'Failed'; this.sampling = false; return; }
      const info = await pm.getImageInfo();
      const buf = new ArrayBuffer(info.size.width * info.size.height * 4);
      await pm.readPixelsToBuffer(buf);
      const cast = sampleInverted(buf, info.size.width, info.size.height,
        Math.floor(info.size.width / 3), Math.floor(info.size.height / 3), 40);
      this.wb = wbFromCast(cast); this.hasWb = true;
      this.castR = cast.r; this.castG = cast.g; this.castB = cast.b;
      this.wbR = this.wb.r; this.wbG = this.wb.g; this.wbB = this.wb.b;
      pm.release();
      this.status = 'WB: ' + this.wb.r.toFixed(2) + '/' + this.wb.g.toFixed(2) + '/' + this.wb.b.toFixed(2);
    } catch (e) { this.status = 'Error: ' + String(e); }
    finally { this.sampling = false; }
  }

  // ── Toggle negative ───────────────────────────────────
  doToggleNeg(): void {
    this.isNeg = !this.isNeg;
    if (!this.isNeg) {
      if (this.negPm) { try { this.negPm.release(); } catch (_) { } this.negPm = null; }
      this.status = 'Normal'; return;
    }
    if (!this.hasWb) { this.status = 'Sample first!'; this.isNeg = false; return; }
    this.status = 'Neg ' + Math.round(this.negIntensity * 100) + '%';
    // ImageReceiver imageArrival callback handles continuous frame processing
  }

  // ── Capture ───────────────────────────────────────────
  async doCapture(): Promise<void> {
    if (!this.started || !this.photoOut) return;
    this.status = 'Capturing...';
    if (this.isNeg && this.hasWb) {
      this.status = 'Processing...';
      try {
        const pm = await image.createPixelMapFromSurface(this.surfId,
          { size: { width: this.prevW, height: this.prevH }, x: 0, y: 0 });
        if (!pm) { this.status = 'Failed'; return; }
        await this.processAndSave(pm);
        this.showSave = true; this.status = 'Done - tap Save';
      } catch (e) { this.status = 'Err: ' + String(e); }
      return;
    }
    try {
      this.photoOut.on('photoAssetAvailable',
        async (err: Error, asset: photoAccessHelper.PhotoAsset) => {
          if (err) { this.status = 'Failed'; return; }
          try {
            const c = this.ctx();
            const req = new photoAccessHelper.MediaAssetChangeRequest(asset);
            req.saveCameraPhoto();
            await photoAccessHelper.getPhotoAccessHelper(c).applyChanges(req);
            this.cachePath = req.getAsset().uri;
            this.showSave = false; this.status = 'Saved to album';
          } catch (_) { this.status = 'Save err'; }
        }
      );
      await this.photoOut.capture();
    } catch (e) { this.status = 'Err: ' + String(e); }
  }

  async processAndSave(pm: image.PixelMap): Promise<void> {
    const info = await pm.getImageInfo(); const w = info.size.width, h = info.size.height;
    const buf = new ArrayBuffer(w * h * 4); await pm.readPixelsToBuffer(buf);
    const adj = this.colorAdj;
    const wbR = clamp(this.wb.r + adj * 0.5, 0.1, 5);
    const wbG = clamp(this.wb.g, 0.1, 5);
    const wbB = clamp(this.wb.b - adj * 0.3, 0.1, 5);
    const out = negToPos(buf, w, h, C(wbR, wbG, wbB), this.negIntensity);
    const pm2 = await image.createPixelMap(out, {
      srcPixelFormat: info.pixelFormat, pixelFormat: info.pixelFormat,
      size: { width: w, height: h }, editable: false
    });
    const packer = image.createImagePacker();
    const path = this.ctx().cacheDir + '/processed.jpg';
    const f = fileIo.openSync(path, fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE);
    await packer.packToFile(pm2, f.fd, { format: 'image/jpeg', quality: 95 });
    fileIo.closeSync(f);
    this.cachePath = path; pm2.release(); packer.release(); pm.release();
  }

  // ── Save ──────────────────────────────────────────────
  async doSave(): Promise<void> {
    try {
      const c = this.ctx(); const h = photoAccessHelper.getPhotoAccessHelper(c);
      await h.applyChanges(
        photoAccessHelper.MediaAssetChangeRequest.createImageAssetRequest(c,
          fileUri.getUriFromPath(this.cachePath))
      );
      this.status = 'Saved!'; this.showSave = false;
    } catch (e) { this.status = 'Save err: ' + String(e); }
  }

  // ── Sliders ───────────────────────────────────────────
  onNeg(v: number): void { this.negIntensity = v; }
  onCol(v: number): void { this.colorAdj = v; }

  // ── Build ─────────────────────────────────────────────
  build() {
    Column() {
      Stack() {
        XComponent({ id: 'prev', type: XComponentType.SURFACE, controller: this.xCtl })
          .onLoad(() => { this.onXCompLoad(); })
          .width(this.pvw).height(this.pvh)
        if (this.isNeg && this.negPm) {
          Image(this.negPm).width(this.pvw).height(this.pvh)
            .objectFit(ImageFit.Cover).opacity(0.85)
        }
      }
      .width('100%').height(this.pvh).backgroundColor(Color.Black)

      if (this.started) {
        Row({ space: 12 }) {
          ForEach(this.buildZoomPresets(), (p: ZoomPreset, idx: number) => {
            Button(p.label)
              .fontSize(12).fontWeight(this.zoomIdx === idx ? FontWeight.Bold : FontWeight.Normal)
              .fontColor(this.zoomIdx === idx ? '#FF6B35' : '#AAA')
              .backgroundColor('rgba(255,255,255,0.04)')
              .border({ width: 1, color: this.zoomIdx === idx ? '#FF6B35' : '#333' })
              .borderRadius(12).height(28).padding({ left: 14, right: 14 })
              .onClick(() => { this.doZoom(idx); })
          })
        }
        .justifyContent(FlexAlign.Center).width('100%')
        .padding({ top: 3, bottom: 2 }).backgroundColor(Color.Black)
      }

      if (this.started) {
        Button(this.liveOn ? '● LIVE' : '○ LIVE')
          .fontSize(10).fontColor(this.liveOn ? '#FF4444' : '#555')
          .backgroundColor(this.liveOn ? 'rgba(255,68,68,0.1)' : 'rgba(255,255,255,0.02)')
          .border({ width: 1, color: this.liveOn ? '#FF4444' : '#333' })
          .borderRadius(10).height(24).padding({ left: 10, right: 10 }).margin({ top: 1 })
          .onClick(() => { this.toggleLive(); })
      }

      Text(this.status).fontSize(11).fontColor('#AAA').textAlign(TextAlign.Center).width('100%')

      if (this.hasWb) {
        Text('Cast: R' + this.castR.toFixed(0) + ' G' + this.castG.toFixed(0) + ' B' + this.castB.toFixed(0) +
          '  WB: ' + this.wbR.toFixed(2) + '/' + this.wbG.toFixed(2) + '/' + this.wbB.toFixed(2))
          .fontSize(9).fontColor('#FFA500')
          .backgroundColor('rgba(255,140,0,0.06)')
          .padding({ left: 6, right: 6, top: 2, bottom: 2 }).borderRadius(6)
      }

      if (this.isNeg && this.hasWb) {
        Column() {
          Row({ space: 4 }) {
            Text('N').fontSize(9).fontColor('#666').width(12)
            Slider({ value: this.negIntensity, min: 0, max: 1, step: 0.05 })
              .width('50%').height(18)
              .onChange((v: number) => { this.onNeg(v); })
            Text(Math.round(this.negIntensity * 100) + '%').fontSize(9).fontColor('#666').width(28)
          }
          Row({ space: 4 }) {
            Text('C').fontSize(9).fontColor('#666').width(12)
            Slider({ value: this.colorAdj, min: -1, max: 1, step: 0.05 })
              .width('50%').height(18)
              .onChange((v: number) => { this.onCol(v); })
            Text((this.colorAdj >= 0 ? '+' : '') + Math.round(this.colorAdj * 100)).fontSize(9).fontColor('#666').width(28)
          }
        }.width('100%').alignItems(HorizontalAlign.Center)
      }

      Row({ space: 8 }) {
        if (!this.started) {
          Button('Start Camera').fontSize(14).fontColor(Color.White)
            .backgroundColor('#4CAF50').borderRadius(18).height(38).padding({ left: 18, right: 18 })
            .onClick(() => { this.doStart(); })
        }
        if (this.started) {
          Button(this.sampling ? '...' : 'Sample').fontSize(11).fontColor(Color.White)
            .backgroundColor(this.sampling ? '#555' : '#FF6B35')
            .borderRadius(15).height(32).padding({ left: 10, right: 10 })
            .enabled(!this.sampling).onClick(() => { this.doSample(); })
        }
        if (this.started) {
          Button(this.isNeg ? 'NEG' : 'POS').fontSize(12).fontWeight(FontWeight.Bold).fontColor(Color.White)
            .backgroundColor(this.isNeg ? '#2196F3' : '#4CAF50')
            .borderRadius(15).height(32).padding({ left: 12, right: 12 })
            .onClick(() => { this.doToggleNeg(); })
        }
        if (this.started) {
          Button()
            .width(50).height(50).borderRadius(25)
            .backgroundColor('rgba(255,255,255,0.2)')
            .border({ width: 3, color: '#FFFFFF' })
            .onClick(() => { this.doCapture(); })
        }
        if (this.showSave) {
          SaveButton({
            icon: SaveIconStyle.FULL_FILLED,
            text: SaveDescription.SAVE_IMAGE,
            buttonType: ButtonType.Capsule
          })
            .height(32).borderRadius(15)
            .onClick(async (_e: ClickEvent, _r: SaveButtonOnClickResult) => {
              if (_r === SaveButtonOnClickResult.SUCCESS) await this.doSave();
            })
        }
      }
      .justifyContent(FlexAlign.Center).width('100%').padding({ top: 2, bottom: 6 })
    }
    .width('100%').height('100%').backgroundColor(Color.Black)
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
  }
}
