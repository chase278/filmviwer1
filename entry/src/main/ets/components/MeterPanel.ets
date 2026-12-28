import { GlassKey } from './GlassControls';
import { Palette } from '../common/DesignTokens';
import { CORRECTIONS, FOCALS, GATES, SPEEDS, STOPS, TIMES, nearest, recommend, signedStop, timeLabel } from '../common/Meter';
import { GlassDock } from './GlassPanel';

@Observed
export class MeterSetup {
  gate: number = 0;
  focal: number = 50;
  iso: number = 100;
  aperture: number = 5.6;
  seconds: number = 1/125;
  correction: number = 0;
  aperturePriority: boolean = true;
}

const GATE_IDS: number[] = GATES.map((_g, i: number) => i);
const FIELDS: number[] = [0, 1, 2, 3, 4];

@Component
export struct MeterPanel {
  @ObjectLink setup: MeterSetup;
  @Prop reading: number | null = null;
  @Prop locked: boolean = false;
  @Prop live: boolean = false;
  @Prop busy: boolean = false;
  @Prop note: string = '';
  @State private field: number = 0;
  private list: Scroller = new Scroller();
  private scrollTimer: number = -1;
  measure: () => void = () => {};
  toggle: () => void = () => {};
  reframe: () => void = () => {};

  aboutToDisappear(): void {
    clearTimeout(this.scrollTimer);
  }

  private exact(): number {
    if (this.reading === null) return 0;
    return recommend(this.reading, this.setup.iso, this.setup.correction,
      this.setup.aperture, this.setup.seconds, this.setup.aperturePriority);
  }

  private suggestion(): string {
    if (this.reading === null) return '—';
    const v = this.exact();
    if (this.setup.aperturePriority) {
      if (v > 1) return timeLabel(v);
      if (v < TIMES[0]) return '< 1/8000';
      return timeLabel(nearest(TIMES, v));
    }
    if (v < STOPS[0]) return '< f/1';
    if (v > STOPS[STOPS.length - 1]) return '> f/64';
    return 'f/' + nearest(STOPS, v);
  }

  private tip(): string {
    if (this.busy) return '正在读取曝光参数…';
    if (this.note) return this.note;
    if (this.reading === null) return '对准被摄物轻点测光，取样不会存入相册';
    const v = this.exact();
    if (this.setup.aperturePriority) {
      if (v >= 1) return '长曝光请按胶卷说明补偿倒易律失效';
      if (v < TIMES[0]) return '快门超出范围，请收小光圈或使用减光镜';
      const speed = nearest(TIMES, v);
      const residual = Math.log2(speed / v);
      const extra = Math.abs(residual) > 0.05 ? ' · ' + signedStop(residual) + ' EV' : '';
      return (speed > 1 / this.setup.focal ? '慢快门，建议固定相机' : '最接近的快门档') + extra;
    }
    if (v < 1) return '光线偏暗，请选更慢的快门';
    if (v > 64) return '光线偏亮，请选更快的快门';
    const residual = 2 * Math.log2(v / nearest(STOPS, v));
    return '最接近的光圈档' + (Math.abs(residual) > 0.05 ? ' · ' + signedStop(residual) + ' EV' : '');
  }

  private choices(): number[] {
    if (this.field === 0) return GATE_IDS;
    if (this.field === 1) return FOCALS;
    if (this.field === 2) return SPEEDS;
    if (this.field === 3) return this.setup.aperturePriority ? STOPS : TIMES;
    return CORRECTIONS;
  }

  private current(i: number): number {
    if (i === 0) return this.setup.gate;
    if (i === 1) return this.setup.focal;
    if (i === 2) return this.setup.iso;
    if (i === 3) return this.setup.aperturePriority ? this.setup.aperture : this.setup.seconds;
    return this.setup.correction;
  }

  private valueText(i: number, n: number, full: boolean): string {
    if (i === 0) return full || n === 0 ? GATES[n].label : GATES[n].label.slice(6);
    if (i === 1) return String(n) + (full ? ' mm' : '');
    if (i === 3) return this.setup.aperturePriority ? 'f/' + n : timeLabel(n);
    if (i === 4) return signedStop(n);
    return String(n);
  }

  private title(i: number): string {
    if (i === 0) return this.setup.gate > 0 ? '120 画幅' : '画幅';
    if (i === 1) return '焦距 mm';
    if (i === 2) return 'ISO';
    if (i === 3) return this.setup.aperturePriority ? '光圈' : '快门';
    return '补偿 EV';
  }

  private focusField(i: number): void {
    this.field = i;
    clearTimeout(this.scrollTimer);
    this.scrollTimer = setTimeout(() => {
      const pos = this.choices().indexOf(this.current(this.field));
      if (pos >= 0) this.list.scrollToIndex(pos, false, ScrollAlign.CENTER);
    }, 30);
  }

  private select(value: number): void {
    if (this.current(this.field) === value) return;
    if (this.field === 0) this.setup.gate = value;
    if (this.field === 1) this.setup.focal = value;
    if (this.field === 2) this.setup.iso = value;
    if (this.field === 3) {
      if (this.setup.aperturePriority) this.setup.aperture = value;
      else this.setup.seconds = value;
    }
    if (this.field === 4) this.setup.correction = value;
    if (this.field < 2) this.reframe();
  }

  private priority(): void {
    if (this.reading !== null) {
      if (this.setup.aperturePriority) this.setup.seconds = nearest(TIMES, this.exact());
      else this.setup.aperture = nearest(STOPS, this.exact());
    }
    this.setup.aperturePriority = !this.setup.aperturePriority;
    this.focusField(3);
  }

  build() {
    GlassDock() {
      Row({ space: 6 }) {
        Column({ space: 1 }) {
          Text(this.setup.aperturePriority ? '建议快门' : '建议光圈').fontSize(12).fontColor(Palette.TEXT2)
          Text(this.suggestion()).fontSize(27).fontWeight(FontWeight.Bold).fontColor(Palette.TEXT1)
            .minFontSize(15).maxFontSize(27).maxLines(1)
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        if (this.live) {
          GlassKey({ label: this.locked ? '实时' : '锁定', keyHeight: 44,
            available: !this.busy, action: () => this.toggle() }).width(52)
        }
        GlassKey({ label: this.busy ? '读取中' : (this.reading === null ? '测光' : '重测'),
          keyHeight: 44, textSize: 15, primary: true, available: !this.busy, action: () => this.measure() }).width(66)
      }.width('100%').height(56).padding({ left: 6 })
      Divider().color(Palette.CHIP_BORDER).margin({ top: 6, bottom: 6 })
      Row({ space: 2 }) {
        ForEach(FIELDS, (i: number) => {
          Button({ type: ButtonType.Normal }) {
            Column({ space: 3 }) {
              Text(this.title(i)).fontSize(11).minFontSize(9).maxFontSize(11).maxLines(1)
                .fontColor(this.field === i ? Palette.ACCENT : Palette.TEXT2)
              Text(this.valueText(i, this.current(i), false)).fontSize(15).minFontSize(10).maxFontSize(15)
                .maxLines(1).fontWeight(FontWeight.Medium)
                .fontColor(this.field === i ? Palette.ACCENT : Palette.TEXT1)
            }
          }.height(52).borderRadius(15).layoutWeight(1).padding(1)
          .backgroundColor(this.field === i ? Palette.ACCENT_SOFT : Color.Transparent)
          .onClick(() => this.focusField(i))
        }, (i: number) => String(i))
      }.width('100%')
      List({ scroller: this.list, space: 4 }) {
        ForEach(this.choices(), (v: number) => {
          ListItem() {
            Button(this.valueText(this.field, v, true)).height(38).fontSize(14).padding({ left: 12, right: 12 })
              .backgroundColor(v === this.current(this.field) ? Palette.ACCENT : Palette.CHIP_BG)
              .fontColor(v === this.current(this.field) ? Palette.ON : Palette.TEXT1)
              .enabled(!this.busy || this.field >= 2).onClick(() => this.select(v))
          }
        }, (v: number) => String(this.field) + '-' + String(this.setup.aperturePriority) + '-' + v.toString())
      }.listDirection(Axis.Horizontal).width('100%').height(48).alignListItem(ListItemAlign.Center)
        .scrollBar(BarState.Off).margin({ top: 4 })
      Row({ space: 8 }) {
        Button(this.setup.aperturePriority ? '光圈优先 ⇄' : '快门优先 ⇄').fontSize(12).height(38)
          .padding({ left: 10, right: 10 }).backgroundColor(Palette.ACCENT_SOFT).fontColor(Palette.ACCENT)
          .accessibilityText('切换光圈优先或快门优先').onClick(() => this.priority())
        Text(this.tip()).layoutWeight(1).fontSize(11).fontColor(Palette.TEXT2).maxLines(2)
      }.width('100%').height(42)
    }
  }
}
