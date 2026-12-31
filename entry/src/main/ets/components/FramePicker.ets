import { curves, uiMaterial } from '@kit.ArkUI';
import { deviceInfo } from '@kit.BasicServicesKit';
import { image } from '@kit.ImageKit';
import native, { RimGeometry } from 'libfilmviewer_napi.so';
import { CameraController } from '../common/CameraController';
import { KEY_GLASS } from '../common/ThemeStore';
import { FRAME_LABELS, FRAME_PITCH, framePosition } from '../common/Framing';
import { GlassPoint, GlassReflection } from './GlassLight';

const GLASS_TINT: string = '#60232A31';
const SOLID_TINT: string = '#505459';
const BUTTON_W: number = 70;
const BUTTON_H: number = 40;
const RIM_W: number = 164;
const RIM_H: number = 162;

// Mounted only inside the popup. The system still renders the live blur if
// the camera uses a JPEG preview or the secondary preview is unavailable.
@Component
struct RefractedEdge {
  camera: CameraController | null = null;
  bounds?: (x: number, y: number) => RimGeometry;
  @Prop filter: number[] = [];
  @State private frame: image.PixelMap | null = null;
  private retained: image.PixelMap[] = [];
  private sink: ((src: ArrayBuffer, w: number, h: number, stride: number) => void) | null = null;

  private attach(area: Area): void {
    if (!this.camera || !this.bounds) return;
    const geometry = this.bounds(Number(area.globalPosition.x), Number(area.globalPosition.y));
    const rgba = new ArrayBuffer(RIM_W * RIM_H * 4);
    let last = 0;
    this.sink = (src: ArrayBuffer, w: number, h: number, stride: number): void => {
      const now = Date.now();
      if (now - last < 48) return;
      last = now;
      try {
        if (!native.menuRim(src, rgba, w, h, stride, geometry)) return;
        const pm = image.createPixelMapSync(rgba, {
          size: { width: RIM_W, height: RIM_H }, srcPixelFormat: image.PixelMapFormat.RGBA_8888,
          pixelFormat: image.PixelMapFormat.RGBA_8888, alphaType: image.AlphaType.UNPREMUL, editable: false
        });
        this.frame = pm;
        this.retained.push(pm);
        if (this.retained.length > 3) this.retained.shift()?.release().catch(() => {});
      } catch (e) {
        this.detach();
      }
    };
    this.camera.onRimFrame = this.sink;
  }

  private detach(): void {
    if (this.camera && this.camera.onRimFrame === this.sink) this.camera.onRimFrame = null;
    this.sink = null;
    this.frame = null;
    for (const pm of this.retained) pm.release().catch(() => {});
    this.retained = [];
  }

  aboutToDisappear(): void {
    this.detach();
  }

  build() {
    Stack() {
      if (this.frame !== null) {
        Image(this.frame).width('100%').height('100%').objectFit(ImageFit.Fill)
          .interpolation(ImageInterpolation.Medium).colorFilter(new ColorFilter(this.filter))
      }
    }.width(RIM_W).height(RIM_H).borderRadius(24).clip(true)
      .onAreaChange((_old: Area, now: Area) => this.attach(now))
      .hitTestBehavior(HitTestMode.None).accessibilityLevel('no')
  }
}

// Bind to the actual control so ArkUI handles outside taps, back, safe areas
// and backdrop blur. The optional rim samples the existing preview only.
@Component
export struct FramePicker {
  camera: CameraController | null = null;
  @Prop viewW: number = 0;
  @Prop viewH: number = 0;
  @Prop guideW: number = 0;
  @Prop guideH: number = 0;
  @Prop rotation: number = 0;
  @Prop grid: boolean = false;
  @Prop filter: number[] = [];
  private right: number = 0;
  private top: number = 0;
  @Prop nativeRatio: string = '4:3';
  @Prop selected: number = 0;
  @StorageLink(KEY_GLASS) glass: boolean = false;
  @Provide({ allowOverride: 'glassPoint' }) private light: GlassPoint = new GlassPoint();
  @State private opened: boolean = false;
  @State private held: boolean = false;
  @State private sliding: boolean = false;
  @State private travel: number = 0;
  private firstY: number = 0;
  private centerX: number = 0;
  private dismissTimer: number = -1;
  private material: uiMaterial.ImmersiveMaterial | undefined = undefined;
  private refract: boolean = true;
  opening: () => void = () => {};
  selectFrame: (mode: number) => void = () => {};

  aboutToAppear(): void {
    if (deviceInfo.apiAvailable('26.0.0')) {
      if (uiMaterial.isImmersiveMaterialSupported()) {
        this.refract = uiMaterial.getGlobalMaterialLevel() !== uiMaterial.MaterialLevel.SMOOTH;
        if (this.refract) {
          this.material = new uiMaterial.ImmersiveMaterial({
            style: uiMaterial.ImmersiveStyle.ULTRA_THIN, materialColor: GLASS_TINT,
            // Let the moving lens supply the highlight. The full-panel
            // spotlight would wash out the text directly under the finger.
            interactive: false, applyShadow: true, lightEffect: null
          });
        }
      }
    }
  }

  aboutToDisappear(): void {
    clearTimeout(this.dismissTimer);
  }

  private label(index: number): string {
    return index === 0 ? this.nativeRatio : FRAME_LABELS[index];
  }

  private menuOptions(): MenuOptions {
    const options: MenuOptions = {
      placement: Placement.BottomRight, showInSubWindow: false, enableArrow: false, borderRadius: 24,
      onDisappear: () => {
        clearTimeout(this.dismissTimer);
        this.dismissTimer = -1;
        this.opened = false;
        this.held = false;
        this.sliding = false;
        this.light = new GlassPoint();
      }
    };
    if (!this.glass) {
      options.backgroundColor = SOLID_TINT;
      options.backgroundBlurStyle = BlurStyle.NONE;
    } else {
      if (deviceInfo.apiAvailable('26.0.0')) {
        if (this.material) {
          options.systemMaterial = this.material;
          return options;
        }
      }
      options.backgroundBlurStyle = BlurStyle.COMPONENT_THIN;
      options.backgroundColor = GLASS_TINT;
    }
    return options;
  }

  private openMenu(): void {
    if (this.opened) return;
    this.opening();
    this.travel = this.selected;
    // Until the popup lays out, assume its normal bottom-right placement.
    this.firstY = this.top + 6 + BUTTON_H + 8 + 4 + 6 + 23;
    this.centerX = this.right - 8 - RIM_W / 2;
    this.opened = true;
  }

  private snap(index: number): void {
    this.getUIContext().animateTo({ curve: curves.springMotion(0.28, 0.72) }, () => {
      this.travel = index;
      this.sliding = false;
    });
  }

  private choose(index: number): void {
    if (!this.opened || this.dismissTimer !== -1) return;
    this.snap(index);
    if (index !== this.selected) this.selectFrame(index);
    // Let the lens visibly settle before the system dismiss transition.
    this.dismissTimer = setTimeout(() => { this.opened = false; }, 135);
  }

  private drag(e: GestureEvent): void {
    if (!this.opened || this.dismissTimer !== -1 || !e.fingerList.length) return;
    const finger = e.fingerList[0];
    const dy = finger.globalY - this.firstY;
    const inside = Math.abs(finger.globalX - this.centerX) < RIM_W / 2 + 18 &&
      dy >= -FRAME_PITCH / 2 && dy <= 2.5 * FRAME_PITCH + 12;
    if (!inside) {
      if (this.sliding) this.snap(this.selected);
      return;
    }
    this.sliding = true;
    this.travel = framePosition(dy);
  }

  private release(): void {
    if (this.sliding) this.choose(Math.round(this.travel));
  }

  private geometry(x: number, y: number): RimGeometry {
    return { left: x - this.right + this.viewW, top: y - this.top, width: this.viewW, height: this.viewH,
      guideW: this.guideW, guideH: this.guideH, rotation: this.rotation, grid: this.grid, menuW: RIM_W, menuH: RIM_H };
  }

  @Builder
  surface(w: number, h: number, radius: number) {
    Row().width(w).height(h)
      .linearGradient({ angle: 146, colors: [['#22FFFFFF', 0], ['#00000000', 0.34],
        ['#14041321', 0.74], ['#21FFFFFF', 1]] })
      .border({ radius: radius, width: 0.85, color: { top: '#ABFFFFFF', left: '#80FFFFFF',
        right: '#41FFFFFF', bottom: '#66FFFFFF' } }).hitTestBehavior(HitTestMode.None)
  }

  @Builder
  option(index: number) {
    Button({ type: ButtonType.Normal, stateEffect: false }) {
      Stack() {
        if (this.glass) {
          GlassReflection({ corner: 17, rimOpacity: 0.32 }).opacity(0.58)
        }
        Row({ space: 10 }) {
          Stack() {
            Row().width(index === 1 ? 16 : 21).height(index === 2 ? 14 : 16)
              .border({ width: 1.45, color: index === Math.round(this.travel) ? '#FFDBA5' : '#F2FFFFFF' }).borderRadius(3)
          }.width(22)
          Text(this.label(index)).fontSize(15)
            .fontWeight(index === Math.round(this.travel) ? FontWeight.Bold : FontWeight.Medium)
            .fontColor(Color.White).textShadow({ radius: 3, color: '#50000000', offsetY: 1 })
            .layoutWeight(1).maxLines(1)
          SymbolGlyph($r('sys.symbol.checkmark')).fontSize(17).fontWeight(FontWeight.Bold)
            .fontColor(['#FFDBA5']).opacity(index === Math.round(this.travel) ? 1 : 0)
        }.width('100%').padding({ left: 13, right: 13 })
      }.width('100%').height('100%').hitTestBehavior(HitTestMode.None)
    }.width('100%').height(46).padding(0).borderRadius(17).backgroundColor(Color.Transparent)
      .accessibilityText(this.label(index) + (index === this.selected ? '，已选中' : ''))
      .onClick(() => this.choose(index))
  }

  @Builder
  items() {
    Stack() {
      if (this.glass) {
        if (this.refract) {
          RefractedEdge({ camera: this.camera, filter: this.filter,
            bounds: (x: number, y: number) => this.geometry(x, y) })
        }
        this.surface(RIM_W, RIM_H, 24)
      }
      // One persistent lens follows the finger across all rows.
      Row().width(144).height(46)
        .backgroundColor(this.sliding ? '#29FFFFFF' : '#23FFFFFF')
        .border({ width: 0.8, radius: 17, color: this.sliding ? '#A6FFFFFF' : '#51FFFFFF' })
        .shadow({ radius: this.sliding ? 7 : 0, color: '#27091522', offsetY: 2 })
        .scale({ x: this.sliding ? 1.04 : 1, y: this.sliding ? 1.15 : 1 })
        .translate({ y: (this.travel - 1) * FRAME_PITCH })
        .hitTestBehavior(HitTestMode.None)
      Column({ space: 2 }) {
        this.option(0)
        this.option(1)
        this.option(2)
      }.width(156).padding(6)
    }.width(156).height(154)
      .onAreaChange((_old: Area, area: Area) => {
        this.firstY = Number(area.globalPosition.y) + Number(area.height) / 2 - FRAME_PITCH;
        this.centerX = Number(area.globalPosition.x) + Number(area.width) / 2;
      })
      .onTouch((event: TouchEvent) => { if (this.glass) this.light = new GlassPoint(event); })
      .gesture(PanGesture({ direction: PanDirection.Vertical, distance: 4 })
        .onActionStart((e: GestureEvent) => this.drag(e))
        .onActionUpdate((e: GestureEvent) => this.drag(e))
        .onActionEnd(() => this.release())
        .onActionCancel(() => this.snap(this.selected)))
  }

  build() {
    Stack() {
      if (this.glass) {
        Row().width(BUTTON_W).height(BUTTON_H).borderRadius(20)
          .backgroundEffect({ radius: 20, brightness: 1.09, saturation: 1.1, color: GLASS_TINT })
        this.surface(BUTTON_W, BUTTON_H, 20)
        GlassReflection({ corner: 20, rimOpacity: 0.48 }).opacity(0.7)
      } else {
        Row().width(BUTTON_W).height(BUTTON_H).borderRadius(20).backgroundColor(SOLID_TINT)
      }
      Button({ type: ButtonType.Capsule, stateEffect: false }) {
        Row({ space: 5 }) {
          Text(this.label(this.opened ? Math.round(this.travel) : this.selected)).fontSize(14)
            .fontWeight(FontWeight.Medium).fontColor(Color.White)
            .textShadow({ radius: 3, color: '#56000000', offsetY: 1 })
            .maxLines(1).minFontSize(10).maxFontSize(14)
          SymbolGlyph($r('sys.symbol.chevron_down')).fontSize(12).fontWeight(FontWeight.Medium)
            .fontColor([Color.White]).rotate({ angle: this.opened ? 180 : 0 })
            .animation({ duration: 190, curve: Curve.EaseOut })
        }
      }.width(BUTTON_W).height(BUTTON_H).padding(0).backgroundColor(Color.Transparent)
        .accessibilityText('选择取景画幅，当前' + this.label(this.selected))
        .onClick(() => this.openMenu())
    }.width(BUTTON_W).height(BUTTON_H)
      .scale({ x: this.held ? 1.04 : 1, y: this.held ? 0.94 : 1 })
      .animation({ curve: curves.springMotion(0.23, 0.73) })
      .onAreaChange((_old: Area, now: Area) => {
        this.right = Number(now.globalPosition.x) + Number(now.width) + 8;
        this.top = Number(now.globalPosition.y) - 6;
      })
      .onTouch((event: TouchEvent) => {
        this.held = event.type === TouchType.Down || event.type === TouchType.Move;
        if (this.glass) this.light = new GlassPoint(event);
      })
      .gesture(PanGesture({ direction: PanDirection.Down, distance: 5 })
        .onActionStart((e: GestureEvent) => { this.openMenu(); this.drag(e); })
        .onActionUpdate((e: GestureEvent) => this.drag(e))
        .onActionEnd(() => this.release())
        .onActionCancel(() => this.snap(this.selected)))
      .bindMenu(this.opened, this.items, this.menuOptions())
  }
}
