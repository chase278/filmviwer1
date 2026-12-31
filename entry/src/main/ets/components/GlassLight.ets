const REACH: number = 108;

// Touch coordinates and Area.globalPosition share window coordinates in vp.
// Each screen owns one light. Never register a touch recognizer on the camera.
export class GlassPoint {
  active: boolean = false;
  x: number = 0;
  y: number = 0;

  constructor(event?: TouchEvent) {
    if (!event || event.touches.length !== 1 ||
      (event.type !== TouchType.Down && event.type !== TouchType.Move)) return;
    this.active = true;
    this.x = event.touches[0].windowX;
    this.y = event.touches[0].windowY;
  }

  reaches(left: number, top: number, w: number, h: number): boolean {
    if (!this.active || w < 4 || h < 4) return false;
    const dx = Math.max(0, left - this.x, this.x - left - w);
    const dy = Math.max(0, top - this.y, this.y - top - h);
    return dx * dx + dy * dy < REACH * REACH;
  }
}

// Unlike the fixed HDS source, a drag can cross control and scroll boundaries.
// Draw only into nearby controls, with a brighter rim and a much softer face.
@Component
export struct GlassReflection {
  @Consume('glassPoint') @Watch('reflect') point: GlassPoint;
  @Prop corner: number = 50;
  @Prop rimOpacity: number = 0.9;
  @State private lit: boolean = false;
  private ctx: CanvasRenderingContext2D = new CanvasRenderingContext2D(new RenderingContextSettings(true));
  private left: number = 0;
  private top: number = 0;
  private ready: boolean = false;

  private reflect(): void {
    if (!this.ready) return;
    const c = this.ctx;
    const w = c.width;
    const h = c.height;
    if (!this.point.reaches(this.left, this.top, w, h)) {
      if (this.lit) this.lit = false;
      return;
    }

    const x = this.point.x - this.left;
    const y = this.point.y - this.top;
    const r = Math.min(this.corner, w / 2, h / 2) - 1;
    c.clearRect(0, 0, w, h);
    const glow = c.createRadialGradient(x, y, 0, x, y, REACH);
    glow.addColorStop(0, '#FFFFFFFF');
    glow.addColorStop(0.36, '#CAFFF7E7');
    glow.addColorStop(0.68, '#74FFF2DC');
    glow.addColorStop(1, '#00FFE6C1');
    c.beginPath();
    c.moveTo(w / 2, 1);
    c.arcTo(w - 1, 1, w - 1, h - 1, r);
    c.arcTo(w - 1, h - 1, 1, h - 1, r);
    c.arcTo(1, h - 1, 1, 1, r);
    c.arcTo(1, 1, w - 1, 1, r);
    c.closePath();
    c.fillStyle = glow;
    // Fade continuously as the finger crosses a control boundary.
    const inset = Math.max(0, Math.min(x, w - x, y, h - y));
    c.globalAlpha = 0.24 - 0.11 * Math.min(1, inset / 16);
    c.fill();
    if (this.rimOpacity > 0) {
      c.globalAlpha = this.rimOpacity;
      c.lineWidth = 1.6;
      c.strokeStyle = glow;
      c.stroke();
    }
    if (!this.lit) this.lit = true;
  }

  build() {
    Canvas(this.ctx).width('100%').height('100%')
      .hitTestBehavior(HitTestMode.None).accessibilityLevel('no')
      .onReady(() => { this.ready = true; this.reflect(); })
      .onAreaChange((_old: Area, area: Area) => {
        this.left = Number(area.globalPosition.x);
        this.top = Number(area.globalPosition.y);
        this.reflect();
      })
      .opacity(this.lit ? 1 : 0).animation({ duration: this.lit ? 75 : 185, curve: Curve.EaseOut })
  }
}
