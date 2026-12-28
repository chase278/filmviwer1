import { camera } from '@kit.CameraKit';
import { image } from '@kit.ImageKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { ev100, exifNumber } from './Meter';

async function readTag(source: image.ImageSource, key: image.PropertyKey): Promise<number> {
  try {
    return exifNumber(await source.getImageProperty(key));
  } catch (e) {
    return Number.NaN;
  }
}

// One instance per meter session. This output never registers an album/PhotoAsset callback.
export class MeterReader {
  onLive: (ev: number) => void = () => {};
  onShot: (ev: number) => void = () => {};
  onFailure: () => void = () => {};
  private session: camera.PhotoSession | null = null;
  private output: camera.PhotoOutput | null = null;
  private iso: number = 0;
  private micros: number = 0;
  private aperture: number = 0;
  private running: boolean = false;
  private pending: boolean = false;
  private revision: number = 0;
  private last: number = Number.NaN;
  private timer: number = -1;
  private timeout: number = -1;
  private settleUntil: number = 0;
  private hasIso: boolean = false;
  private hasTime: boolean = false;

  attach(output: camera.PhotoOutput): void {
    this.output = output;
    output.on('photoAvailable', (err: BusinessError, photo: camera.Photo) => {
      if (err || !photo) {
        if (photo) photo.release().catch(() => {});
        this.fail();
        return;
      }
      this.receive(photo);
    });
  }

  start(session: camera.PhotoSession): void {
    this.session = session;
    this.running = true;
    try {
      if (session.hasFlash() && session.isFlashModeSupported(camera.FlashMode.FLASH_MODE_CLOSE)) {
        session.setFlashMode(camera.FlashMode.FLASH_MODE_CLOSE);
      }
    } catch (e) {}
    if (typeof session.onIsoInfoChange !== 'function' || typeof session.onExposureInfoChange !== 'function') return;
    try {
      session.onIsoInfoChange((info: camera.IsoInfo) => {
        if (!this.running) return;
        this.iso = info.iso ?? 0;
        this.schedule();
      });
      this.hasIso = true;
      session.onExposureInfoChange((info: camera.ExposureInfo) => {
        if (!this.running) return;
        this.micros = info.exposureTime ?? 0;
        this.schedule();
      });
      this.hasTime = true;
    } catch (e) {
      // Single-frame EXIF metering works without preview metadata.
    }
  }

  reframe(): void {
    this.revision++;
    this.aperture = 0;
    this.last = Number.NaN;
    this.settleUntil = Date.now() + 480;
    this.schedule();
  }

  private schedule(): void {
    if (!this.running || this.pending || this.timer !== -1 || !this.hasTime || !this.hasIso) return;
    this.timer = setTimeout(() => {
      this.timer = -1;
      if (!this.running || this.pending || this.session === null) return;
      if (Date.now() < this.settleUntil) {
        this.schedule();
        return;
      }
      let f = this.aperture;
      if (typeof this.session.getPhysicalAperture === 'function') {
        try {
          const current = this.session.getPhysicalAperture();
          if (current > 0) f = current;
        } catch (e) {}
      }
      const ev = ev100(f, this.micros / 1000000, this.iso);
      if (!Number.isFinite(ev)) return;
      // Smooth small AE oscillations, but respond immediately to a changed scene.
      this.last = Math.abs(ev - this.last) < 0.7 ? this.last * 0.65 + ev * 0.35 : ev;
      this.onLive(Math.round(this.last * 10) / 10);
    }, Math.max(125, this.settleUntil - Date.now()));
  }

  measure(): void {
    if (!this.running || this.output === null || this.pending) return;
    this.pending = true;
    const rev = this.revision;
    clearTimeout(this.timer);
    this.timer = setTimeout(() => {
      this.timer = -1;
      if (!this.running || this.output === null || rev !== this.revision) {
        this.fail();
        return;
      }
      this.timeout = setTimeout(() => this.fail(), 7000);
      this.output.capture().catch(() => this.fail());
    }, Math.max(0, this.settleUntil - Date.now()));
  }

  private fail(): void {
    if (!this.pending) return;
    clearTimeout(this.timeout);
    this.pending = false;
    if (this.running) this.onFailure();
  }

  private async receive(photo: camera.Photo): Promise<void> {
    const rev = this.revision;
    let source: image.ImageSource | null = null;
    try {
      if (!this.pending || !this.running) return;
      const jpeg = await photo.main.getComponent(image.ComponentType.JPEG);
      source = image.createImageSource(jpeg.byteBuffer);
      const f = await readTag(source, image.PropertyKey.F_NUMBER);
      const time = await readTag(source, image.PropertyKey.EXPOSURE_TIME);
      let iso = await readTag(source, image.PropertyKey.ISO_SPEED_RATINGS);
      if (!(iso > 0)) iso = await readTag(source, image.PropertyKey.PHOTOGRAPHIC_SENSITIVITY);
      const bias = await readTag(source, image.PropertyKey.EXPOSURE_BIAS_VALUE);
      const ev = ev100(f, time, iso, Number.isFinite(bias) ? bias : 0);
      if (!this.running || !this.pending) return;
      if (rev !== this.revision || !Number.isFinite(ev)) {
        this.fail();
        return;
      }
      clearTimeout(this.timeout);
      this.pending = false;
      this.aperture = f;
      this.last = Number.NaN;
      this.onShot(ev);
      this.settleUntil = Date.now() + 600;
      this.schedule();
    } catch (e) {
      this.fail();
    } finally {
      if (source !== null) await source.release().catch(() => {});
      await photo.release().catch(() => {});
    }
  }

  close(): void {
    this.running = false;
    this.pending = false;
    clearTimeout(this.timer);
    clearTimeout(this.timeout);
    if (this.session !== null) {
      try { if (this.hasIso) this.session.offIsoInfoChange(); } catch (e) {}
      try { if (this.hasTime) this.session.offExposureInfoChange(); } catch (e) {}
    }
    this.output = null;
    this.session = null;
  }
}
