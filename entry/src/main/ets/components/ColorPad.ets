import { Palette } from '../common/DesignTokens';

interface Look {
  name: string;
  high: string;
  low: string;
  warmth: number;
  tint: number;
  color: number;
  tone: number;
}

const LOOKS: Look[] = [
  { name: '标准', high: '#E55A51', low: '#11605B', warmth: 0, tint: 0, color: 0, tone: 0 },
  { name: '琥珀', high: '#FFAD60', low: '#5D2410', warmth: 60, tint: 6, color: 18, tone: -6 },
  { name: '玫瑰金', high: '#FFB0A0', low: '#56312A', warmth: 30, tint: 50, color: 10, tone: 12 },
  { name: '金色', high: '#FFC641', low: '#553514', warmth: 48, tint: -18, color: 24, tone: 9 },
  { name: '中性', high: '#CBC0CF', low: '#323142', warmth: 0, tint: 0, color: -24, tone: 5 },
  { name: '冷调', high: '#69C5F7', low: '#24284B', warmth: -52, tint: 8, color: 12, tone: -4 },
  { name: '黑白', high: '#FFFFFF', low: '#161616', warmth: 0, tint: 0, color: 0, tone: 0 }
];

@Observed
export class ColorSettings {
  look: number = 0;
  tone: number = 0;
  color: number = 0;
  warmth: number = 0;
  tint: number = 0;
  strength: number = 100;
  intensity: number = 100;

  cycle(step: number): void {
    this.select((this.look + step + LOOKS.length) % LOOKS.length);
  }

  name(): string {
    return LOOKS[this.look].name;
  }

  isMono(): boolean {
    return this.look === LOOKS.length - 1;
  }

  select(i: number): void {
    const preset = LOOKS[i];
    this.look = i;
    this.warmth = preset.warmth;
    this.tint = preset.tint;
    this.tone = preset.tone;
    this.color = preset.color;
    this.strength = 100;
  }
}

function signed(value: number): string {
  return (value > 0 ? '+' : '') + String(value);
}

// The static dot field is drawn once. Moving the thumb only updates the two coordinates.
@Component
export struct ColorPad {
  @ObjectLink @Watch('checkSlider') model: ColorSettings;
  changed: () => void = () => {};
  @State private slider: number = 0;
  private ctx: CanvasRenderingContext2D = new CanvasRenderingContext2D(new RenderingContextSettings(true));
  @State private stripWidth: number = 160;
  private readonly padSize: number = 146;
  private readonly inset: number = 13;
  editing: (active: boolean) => void = () => {};
  swipe: (dx: number) => void = () => {};

  private checkSlider(): void {
    if (this.slider === 1 && this.model.isMono()) this.slider = 0;
  }

  aboutToDisappear(): void {
    this.editing(false);
  }

  private drawGrid(): void {
    const c = this.ctx;
    const step = (this.padSize - 2 * this.inset) / 10;
    c.clearRect(0, 0, this.padSize, this.padSize);
    for (let y = 0; y <= 10; y++) {
      for (let x = 0; x <= 10; x++) {
        const axis = x === 5 || y === 5;
        c.fillStyle = axis ? '#D9FFFFFF' : '#8CFFFFFF';
        c.beginPath();
        c.arc(this.inset + x * step, this.inset + y * step, axis ? 1.6 : 1.25, 0, Math.PI * 2);
        c.fill();
      }
    }
  }

  private padTouch(e: TouchEvent): void {
    this.editing(e.type === TouchType.Down || e.type === TouchType.Move);
    e.stopPropagation();
    if ((e.type !== TouchType.Down && e.type !== TouchType.Move) || !e.touches.length) return;
    const point = e.touches[0];
    const unit = 200 / (this.padSize - 2 * this.inset);
    let x = Math.round((point.x - this.padSize / 2) * unit);
    let y = Math.round((this.padSize / 2 - point.y) * unit);
    x = this.model.isMono() || Math.abs(x) < 3 ? 0 : Math.max(-100, Math.min(100, x));
    y = Math.abs(y) < 3 ? 0 : Math.max(-100, Math.min(100, y));
    if (this.model.color === x && this.model.tone === y) return;
    this.model.color = x;
    this.model.tone = y;
    this.changed();
  }

  private barValue(): number {
    if (this.slider === 1 && this.model.isMono()) return 50;
    if (this.slider === 1) return (this.model.warmth + 100) / 2;
    return this.slider === 0 ? this.model.strength : this.model.intensity;
  }

  private barTouch(e: TouchEvent): void {
    this.editing(e.type === TouchType.Down || e.type === TouchType.Move);
    e.stopPropagation();
    if ((e.type !== TouchType.Down && e.type !== TouchType.Move) || !e.touches.length) return;
    const val = Math.max(0, Math.min(100, Math.round(100 * (e.touches[0].x - 10) / Math.max(1, this.stripWidth - 20))));
    if (this.slider === 0) this.model.strength = val;
    if (this.slider === 1 && !this.model.isMono()) this.model.warmth = val * 2 - 100;
    if (this.slider === 2) this.model.intensity = val;
    this.changed();
  }

  @Builder
  axisLabel(tone: boolean) {
    Column({ space: 3 }) {
      Text(tone ? '明暗' : '色彩').fontSize(12).fontColor(Palette.TEXT2)
      Text(!tone && this.model.isMono() ? '—' : signed(tone ? this.model.tone : this.model.color))
        .fontSize(17).fontWeight(FontWeight.Medium).fontColor(Palette.TEXT1)
    }.layoutWeight(1).height(this.padSize).justifyContent(FlexAlign.Center)
    .gesture(PanGesture({ direction: PanDirection.Horizontal, distance: 14 })
      .onActionEnd((e: GestureEvent) => this.swipe(e.offsetX)))
    .accessibilityText(tone ? '明暗归零' : '色彩归零')
    .onClick(() => {
      if (tone) this.model.tone = 0;
      else this.model.color = 0;
      this.changed();
    })
  }

  build() {
    Column({ space: 5 }) {
      Row() {
        this.axisLabel(true)
        Stack() {
          Row().width('100%').height('100%').linearGradient({ angle: 180,
            colors: [[LOOKS[this.model.look].high, 0], [LOOKS[this.model.look].low, 1]] })
          Row().width('100%').height('100%').linearGradient({ angle: 90,
            colors: [['#F0ACB1B5', 0], ['#80999D9F', 0.48], ['#00B1B9BD', 1]] })
          Row().width('100%').height('100%').linearGradient({ angle: 180,
            colors: [['#48FFFFFF', 0], ['#00FFFFFF', 0.3], ['#09040B12', 0.54], ['#C0080D13', 1]] })
          Canvas(this.ctx).width(this.padSize).height(this.padSize).onReady(() => this.drawGrid())
          Row().width(14).height(14).borderRadius(7).backgroundColor('#FFFFFF')
            .shadow({ radius: 4, color: '#90000000', offsetY: 1 })
            .translate({ x: this.model.color * 0.6, y: -this.model.tone * 0.6 })
        }.width(this.padSize).height(this.padSize).borderRadius(22).clip(true)
          .border({ width: 0.6, color: '#45FFFFFF' })
          .accessibilityText('调色盘，左右调色彩，上下调明暗')
          .onTouch((e: TouchEvent) => this.padTouch(e))
        this.axisLabel(false)
      }.width('100%')
      Row({ space: 6 }) {
        Button(['浓度', '色温', '转正'][this.slider] + ' ⌄')
          .width(62).height(38).padding(0).fontSize(12).fontColor(Palette.TEXT1).backgroundColor(Palette.CHIP_BG)
          .bindMenu([
            { value: '风格浓度', action: () => { this.slider = 0; } },
            { value: '色温', enabled: !this.model.isMono(), action: () => { this.slider = 1; } },
            { value: '转正强度', action: () => { this.slider = 2; } }
          ])
        Stack() {
          Row().width('100%').height(19).borderRadius(10).linearGradient({ angle: 90,
            colors: [['#429ADD', 0], ['#89CEDB', 0.21], ['#F9DFAC', 0.49], ['#FF9656', 0.74], ['#EE5864', 1]] })
          Row().width(16).height(16).borderRadius(8).backgroundColor(Color.White)
            .shadow({ radius: 3, color: '#70000000' })
            .translate({ x: (this.barValue() / 100 - 0.5) * (this.stripWidth - 20) })
        }.layoutWeight(1).height(40)
        .onAreaChange((_prev: Area, next: Area) => { this.stripWidth = Number(next.width); })
        .onTouch((e: TouchEvent) => this.barTouch(e))
        Text(this.slider === 1 ? signed(this.model.warmth) : String(this.barValue()) + '%')
          .fontSize(12).width(40).textAlign(TextAlign.End).fontColor(Palette.TEXT2)
      }.width('100%')
    }.width('100%')
  }
}
