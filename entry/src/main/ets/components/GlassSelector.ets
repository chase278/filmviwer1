import { curves } from '@kit.ArkUI';
import { Palette } from '../common/DesignTokens';
import { KEY_GLASS } from '../common/ThemeStore';
import { LensSurface, lightPosition } from './GlassControls';
import { GlassReflection } from './GlassLight';

// Keep one lens mounted while the choice changes. Only commit on release so a
// theme change cannot interrupt a drag or write preferences on every frame.
@Component
export struct GlassSelector {
  @StorageLink(KEY_GLASS) glass: boolean = false;
  @Prop labels: string[] = [];
  @Prop values: string[] = [];
  @Prop hints: string[] = [];
  @Prop @Watch('syncSelection') selected: number = 0;
  change: (index: number) => void = () => {};
  @State private widthVp: number = 0;
  @State private selectionOffset: number = 0;
  @State private tracking: boolean = false;
  @State private light: number = 32;
  @State private lightY: number = 30;
  private anchor: number = 0;

  aboutToAppear(): void {
    this.selectionOffset = this.selected;
  }

  private cell(): number {
    return Math.max(1, (this.widthVp - 8) / Math.max(1, this.labels.length));
  }

  private syncSelection(): void {
    if (!this.tracking && this.selectionOffset !== this.selected) this.snap(this.selected);
  }

  private snap(index: number): void {
    this.getUIContext().animateTo({ curve: curves.springMotion(0.32, 0.69) }, () => {
      this.tracking = false;
      this.selectionOffset = index;
      this.light = 32;
    });
  }

  private choose(index: number): void {
    this.snap(index);
    if (index !== this.selected) this.change(index);
  }

  private drag(event: GestureEvent): void {
    const end = this.labels.length - 1;
    const p = this.anchor + event.offsetX / this.cell();
    const clamped = Math.max(0, Math.min(end, p));
    const overshoot = Math.max(-0.04, Math.min(0.04, (p - clamped) * 0.15));
    this.selectionOffset = clamped + (this.glass ? overshoot : 0);
    if (this.glass && event.fingerList.length) {
      const finger = event.fingerList[0];
      this.light = lightPosition(finger.localX - 4 - this.cell() * this.selectionOffset, this.cell());
      this.lightY = lightPosition(finger.localY - 4, this.values.length ? 46 : 38);
    }
  }

  build() {
    Stack({ alignContent: Alignment.Start }) {
      Row().width('100%').height(this.values.length ? 52 : 44).borderRadius(this.values.length ? 18 : 24)
        .backgroundColor(this.glass ? Palette.KEY_TRACK : Palette.CHIP_BG)
        .border({ width: 0.6, color: Palette.CHIP_BORDER })
      Stack() {
        if (this.glass) {
          LensSurface({ accent: true, pressed: this.tracking, highlight: this.light, heightPct: this.lightY,
            rounding: this.values.length ? 15 : 22 })
        }
      }.width(this.cell()).height(this.values.length ? 46 : 38).borderRadius(this.values.length ? 15 : 22)
        .backgroundColor(this.glass ? Palette.KEY_BASE : Palette.ACCENT)
        .shadow({ radius: this.glass ? (this.tracking ? 10 : 5) : 0, color: '#300E1B22', offsetY: 2 })
        .scale({ x: this.glass && this.tracking ? 1.10 : 1, y: this.glass && this.tracking ? 1.12 : 1 })
        .translate({ x: 4 + this.cell() * this.selectionOffset })
        .hitTestBehavior(HitTestMode.None)
      if (this.glass && !this.values.length) {
        GlassReflection().height(44)
      }
      Row() {
        ForEach(this.labels, (label: string, index: number) => {
          if (this.values.length) {
            Button({ type: ButtonType.Normal, stateEffect: false }) {
              Stack() {
                if (this.glass) {
                  GlassReflection({ corner: 15, rimOpacity: 0.28 })
                }
                Column({ space: 2 }) {
                  Text(label).fontSize(11).minFontSize(9).maxFontSize(11).maxLines(1)
                    .fontColor(Math.round(this.selectionOffset) === index ? (this.glass ? Palette.ACCENT : Palette.ON) : Palette.TEXT2)
                  Text(this.values[index]).fontSize(15).minFontSize(10).maxFontSize(15).maxLines(1)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(Math.round(this.selectionOffset) === index ? (this.glass ? Palette.ACCENT : Palette.ON) : Palette.TEXT1)
                }.padding({ left: 2, right: 2 })
              }.width('100%').height(46)
            }.layoutWeight(1).height(52).padding(0).backgroundColor(Color.Transparent)
              .accessibilityText(label + ' ' + this.values[index] + (this.selected === index ? '，已选中' : ''))
              .onClick(() => this.choose(index))
          } else {
            Button(label, { stateEffect: false }).layoutWeight(1).height(46).padding(2)
              .backgroundColor(Color.Transparent)
              .fontSize(this.labels.length > 3 ? 13 : 14)
              .fontWeight(Math.round(this.selectionOffset) === index ? FontWeight.Bold : FontWeight.Medium)
              .fontColor(Math.round(this.selectionOffset) === index ? (this.glass ? Palette.ACCENT : Palette.ON) : Palette.TEXT2)
              .accessibilityText((this.hints[index] ?? label) + (this.selected === index ? '，已选中' : ''))
              .onClick(() => this.choose(index))
          }
        }, (label: string) => label)
      }.width('100%').padding({ left: 4, right: 4 })
    }.width('100%').height(this.values.length ? 54 : 46)
    .onAreaChange((_old: Area, now: Area) => { this.widthVp = Number(now.width); })
    .gesture(PanGesture({ direction: PanDirection.Horizontal, distance: 5 })
      .onActionStart((event: GestureEvent) => {
        const finger = event.fingerList[0];
        const origin = finger ? (finger.localX - event.offsetX - 4) / this.cell() : this.selected + 0.5;
        this.anchor = Math.floor(origin) === this.selected ? this.selected : origin - 0.5;
        this.tracking = true;
        this.drag(event);
      })
      .onActionUpdate((event: GestureEvent) => this.drag(event))
      .onActionEnd(() => this.choose(Math.round(this.selectionOffset)))
      .onActionCancel(() => this.snap(this.selected)))
  }
}
