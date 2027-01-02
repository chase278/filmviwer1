import { curves } from '@kit.ArkUI';
import { deviceInfo } from '@kit.BasicServicesKit';
import { hdsEffect } from '@kit.UIDesignKit';
import { Palette } from '../common/DesignTokens';
import { KEY_GLASS } from '../common/ThemeStore';
import { ZoomPreset, railCellWidth, railIndex } from '../common/Zoom';
import { GlassReflection } from './GlassLight';

export function lightPosition(point: number, size: number): number {
  return Math.max(8, Math.min(92, Math.round(100 * point / Math.max(1, size))));
}

// Light coming from the top left, with a softer secondary reflection along the lower rim.
// All buttons share the dock's backdrop. No per-button offscreen blur or camera readback.
@Component
export struct LensSurface {
  @Prop rounding: number = 50;
  @Prop accent: boolean = false;
  @Prop primary: boolean = false;
  @Prop pressed: boolean = false;
  @Prop highlight: number = 35;
  @Prop heightPct: number = 30;

  build() {
    Stack() {
      Row().width('100%').height('100%').borderRadius(this.rounding)
        .backgroundColor(this.primary ? Palette.KEY_PRIMARY : (this.accent ? Palette.KEY_TINT : Palette.KEY_BASE))
        .linearGradient({ angle: 166, colors: [[Palette.KEY_SHINE, 0], ['#06FFFFFF', 0.38],
          ['#061A222F', 0.62], ['#08FFFFFF', 0.78], [Palette.KEY_SHINE, 1]] })
      Row().width('100%').height('100%').borderRadius(this.rounding)
        .radialGradient({ center: [String(this.highlight) + '%', this.pressed ? String(this.heightPct) + '%' : '0%'],
          radius: 34,
          colors: [[this.pressed ? '#68FFFFFF' : '#38FFFFFF', 0], ['#00FFFFFF', 1]] })
      Row().width('100%').height('100%').borderRadius(this.rounding)
        .border({ width: { top: 1.1, bottom: 0.8, left: 0.9, right: 0.9 },
          color: { top: Palette.RIM, left: Palette.KEY_SHINE, bottom: Palette.KEY_EDGE, right: Palette.KEY_EDGE } })
      Row().width('100%').height('100%').borderRadius(this.rounding)
        .border({ width: { bottom: 0.9, right: 0.8 }, color: { bottom: Palette.KEY_SHINE, right: Palette.KEY_SHINE } })
        .scale({ x: 0.968, y: 0.91 })
    }.width('100%').height('100%').borderRadius(this.rounding).clip(true)
    .hitTestBehavior(HitTestMode.None)
  }
}

@Component
export struct GlassKey {
  @StorageLink(KEY_GLASS) glass: boolean = false;
  @Prop isToolbarKey: boolean = false;
  @Prop back: boolean = false;
  @Prop label: string = '';
  @Prop accent: boolean = false;
  @Prop primary: boolean = false;
  @Prop available: boolean = true;
  @Prop textSize: number = 13;
  @Prop keyHeight: number = 42;
  @Prop hint: string = '';
  action: () => void = () => {};
  @State private held: boolean = false;
  @State private shine: number = 34;
  @State private shineY: number = 30;
  private extent: number = 48;

  private touch(e: TouchEvent): void {
    if (!this.glass || !this.available) return;
    const down = e.type === TouchType.Down || e.type === TouchType.Move;
    if (down && e.touches.length) {
      this.shine = lightPosition(e.touches[0].x, this.extent);
      this.shineY = lightPosition(e.touches[0].y, this.keyHeight);
    }
    if (this.held === down) return;
    this.getUIContext().animateTo({ curve: curves.springMotion(down ? 0.18 : 0.32, down ? 0.86 : 0.58) }, () => {
      this.held = down;
      if (!down) this.shine = 34;
    });
  }

  build() {
    Button({ type: ButtonType.Capsule, stateEffect: !this.glass }) {
      Stack() {
        if (this.glass) {
          LensSurface({ accent: this.accent, primary: this.primary, pressed: this.held, highlight: this.shine,
            heightPct: this.shineY })
          // HDS sources are fixed at the initial centre. Keep them off scrolling
          // controls and place the receiving surface above the painted border.
          if (this.isToolbarKey && deviceInfo.distributionOSApiVersion >= 60000 &&
            canIUse('SystemCapability.UIDesign.HDSComponent.Core')) {
            GlassReflection({ rimOpacity: 0 })
            Row().width('100%').height('100%').borderRadius(50).hitTestBehavior(HitTestMode.None)
              .visualEffect(new hdsEffect.HdsEffectBuilder().pointLight({
                sourceType: this.held ? hdsEffect.PointLightSourceType.SOFT : hdsEffect.PointLightSourceType.NONE,
                illuminatedType: hdsEffect.PointLightIlluminatedType.DEFAULT_FEATHERING_BORDER
              }).buildEffect())
          } else {
            GlassReflection()
          }
        }
        Row() {
          if (this.back) {
            SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(15).fontWeight(FontWeight.Medium).fontColor([Palette.TEXT1])
          }
          Text(this.label).fontSize(this.textSize).fontWeight(FontWeight.Medium)
            .fontColor(this.primary ? (this.glass ? '#361B06' : Palette.ON) : (this.accent ? Palette.ACCENT : Palette.TEXT1))
            .maxLines(1).minFontSize(10).maxFontSize(this.textSize).padding({ left: 4, right: 4 })
        }
      }.width('100%').height('100%')
    }.width('100%').height(this.keyHeight).padding(0)
    .backgroundColor(this.glass ? Color.Transparent :
      (this.primary ? Palette.ACCENT : (this.accent ? Palette.ACCENT_SOFT : Palette.CHIP_BG)))
    .shadow({ radius: this.glass ? 6 : 0, color: this.glass ? '#240B1723' : '#00000000', offsetY: 2 })
    .scale({ x: this.held ? 1.035 : 1, y: this.held ? 0.92 : 1 })
    .accessibilityText(this.hint.length ? this.hint : this.label)
    .enabled(this.available).onAreaChange((_a: Area, now: Area) => { this.extent = Math.max(1, Number(now.width)); })
    .onTouch((e: TouchEvent) => this.touch(e)).onClick(() => this.action())
  }
}

// A white shutter in both themes. Only its size responds to a press.
@Component
export struct ShutterKey {
  @Prop capturing: boolean = false;
  @Prop available: boolean = true;
  action: () => void = () => {};
  @State private held: boolean = false;

  build() {
    Button({ type: ButtonType.Circle, stateEffect: false }) {
      Row().width(56).height(56).borderRadius(28).backgroundColor(Color.White)
        .scale({ x: this.capturing ? 0.82 : (this.held ? 0.90 : 1),
          y: this.capturing ? 0.82 : (this.held ? 0.90 : 1) })
        .animation({ curve: curves.springMotion(0.25, 0.86) })
    }.width(70).height(70).padding(0).backgroundColor('#25171C21')
      .border({ width: 3, color: Color.White, radius: 35 })
      .accessibilityText('拍照并保存到相册').enabled(this.available && !this.capturing)
      .onTouch((event: TouchEvent) => {
        event.stopPropagation();
        this.held = event.type === TouchType.Down || event.type === TouchType.Move;
      }).onClick(() => this.action())
  }
}

// One persistent, spring-driven indicator, shared by taps, swipes and camera zoom readback.
@Component
export struct LensRail {
  @StorageLink(KEY_GLASS) glass: boolean = false;
  @Prop @Watch('fitCells') steps: ZoomPreset[] = [];
  @Prop @Watch('syncPosition') ratio: number = 1;
  @Prop available: boolean = true;
  selectLens: (z: number) => number = (z: number) => z;
  @State private cell: number = 50;
  @State private travel: number = 0;
  @State private elongation: number = 0;
  @State private dragging: boolean = false;
  @State private shine: number = 30;
  @State private shineY: number = 30;
  private startAt: number = 0;
  private downX: number = 0;
  private downY: number = 0;
  private tracking: boolean = false;
  private suppressClickUntil: number = 0;
  private railWidth: number = 0;
  private rebound: number = -1;

  aboutToAppear(): void {
    this.travel = railIndex(this.steps, this.ratio) * this.cell;
  }

  aboutToDisappear(): void {
    clearTimeout(this.rebound);
  }

  private fitCells(): void {
    const next = railCellWidth(this.railWidth, this.steps.length);
    if (next !== this.cell) {
      this.tracking = false;
      this.dragging = false;
      this.cell = next;
      this.travel = railIndex(this.steps, this.ratio) * next;
    } else {
      this.syncPosition();
    }
  }

  private syncPosition(): void {
    if (this.dragging || this.steps.length === 0) return;
    const position = railIndex(this.steps, this.ratio);
    const px = position * this.cell;
    if (Math.abs(px - this.travel) < 0.1) return;
    if (Math.abs(position - Math.round(position)) > 0.002) {
      this.travel = px;
      return;
    }
    this.settle(px);
  }

  private settle(px: number): void {
    clearTimeout(this.rebound);
    const stretch = Math.min(1, Math.abs(px - this.travel) / this.cell);
    this.getUIContext().animateTo({ curve: curves.springMotion(0.34, 0.64) }, () => {
      this.travel = px;
      this.dragging = false;
    });
    if (!this.glass) return;
    this.getUIContext().animateTo({ duration: 90, curve: Curve.EaseOut }, () => {
      this.elongation = Math.max(0.5, stretch);
    });
    this.rebound = setTimeout(() => {
      this.getUIContext().animateTo({ curve: curves.springMotion(0.28, 0.54) }, () => {
        this.elongation = 0;
      });
    }, 90);
  }

  private railTouch(e: TouchEvent): void {
    if (e.type === TouchType.Down && e.touches.length === 1) {
      // A wider list must keep normal horizontal scrolling on small screens.
      this.tracking = this.available && this.cell * this.steps.length + 8 <= this.railWidth + 1;
      this.downX = e.touches[0].windowX;
      this.downY = e.touches[0].windowY;
      this.startAt = this.travel;
      return;
    }
    if (!this.tracking) return;
    if (e.type === TouchType.Cancel || e.touches.length > 1) {
      this.tracking = false;
      this.commit(true);
      return;
    }
    if (e.type === TouchType.Up) {
      this.tracking = false;
      if (this.dragging) this.suppressClickUntil = Date.now() + 120;
      this.commit(false);
      return;
    }
    if (!e.touches.length) return;
    const dx = e.touches[0].windowX - this.downX;
    const dy = e.touches[0].windowY - this.downY;
    if (!this.dragging) {
      if (Math.abs(dy) > 6 && Math.abs(dy) > Math.abs(dx)) {
        this.tracking = false;
        return;
      }
      if (Math.abs(dx) < 4) return;
      clearTimeout(this.rebound);
      this.elongation = 0;
      this.dragging = true;
    }
    this.scrub(dx);
    if (this.glass) {
      this.shine = lightPosition(e.touches[0].x - this.travel - 5, this.cell - 2);
      this.shineY = lightPosition(e.touches[0].y, 44);
    }
  }

  private scrub(dx: number): void {
    if (!this.dragging) return;
    const edge = Math.max(0, this.steps.length - 1) * this.cell;
    const pos = this.startAt + dx;
    this.travel = pos < 0 ? Math.max(-3, pos * 0.1) : (pos > edge ? edge + Math.min(3, (pos - edge) * 0.1) : pos);
  }

  private commit(cancel: boolean): void {
    if (!this.dragging) return;
    const i = Math.max(0, Math.min(this.steps.length - 1, Math.round(this.travel / this.cell)));
    if (cancel || !this.available || !this.steps.length) {
      this.settle(railIndex(this.steps, this.ratio) * this.cell);
      return;
    }
    const accepted = this.selectLens(this.steps[i].ratio);
    this.settle(railIndex(this.steps, accepted) * this.cell);
  }

  build() {
    Scroll() {
      Stack({ alignContent: Alignment.Start }) {
        Row().width('100%').height(42).borderRadius(23)
          .backgroundColor(this.glass ? Palette.KEY_TRACK : Palette.CHIP_BG)
          .border({ width: 0.6, color: Palette.CHIP_BORDER })
        Stack() {
          if (this.glass) {
            LensSurface({ accent: true, pressed: this.dragging, highlight: this.dragging ? this.shine : 30,
              heightPct: this.shineY })
          }
        }.width(this.cell - 2).height(38).borderRadius(22)
          .backgroundColor(this.glass ? Palette.KEY_BASE : Palette.SOLID)
          .shadow({ radius: 5, color: '#31091623', offsetY: 2 })
          .scale({ x: this.dragging ? 1.16 : 1 + 0.23 * this.elongation,
            y: this.dragging ? 1.07 : 1 - 0.10 * this.elongation })
          .translate({ x: this.travel + 5 })
          .hitTestBehavior(HitTestMode.None)
        if (this.glass) {
          GlassReflection().height(42)
        }
        Row() {
          ForEach(this.steps, (preset: ZoomPreset, i: number) => {
            Button(preset.label, { stateEffect: false }).width(this.cell).height(44).padding(0)
              .fontSize(13).fontWeight(FontWeight.Medium)
              .fontColor(Math.round(this.travel / this.cell) === i ? Palette.ACCENT : Palette.TEXT2)
              .backgroundColor(Color.Transparent)
              .onClick(() => { if (this.available && !this.dragging && Date.now() >= this.suppressClickUntil) this.selectLens(preset.ratio); })
          }, (p: ZoomPreset) => String(p.ratio) + '-' + p.label)
        }.padding({ left: 4, right: 4 })
      }.width(this.cell * this.steps.length + 8).height(44)
      .onTouch((e: TouchEvent) => this.railTouch(e))
    }.width('100%').height(46).scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off).align(Alignment.Start)
    .onAreaChange((_old: Area, now: Area) => {
      this.railWidth = Number(now.width);
      this.fitCells();
    })
  }
}
