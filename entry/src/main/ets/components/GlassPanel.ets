import { uiMaterial } from '@kit.ArkUI';
import { KEY_GLASS } from '../common/ThemeStore';
import { Palette } from '../common/DesignTokens';

@Builder
function emptyContent() {}

// Native specular lighting on supported devices. Keep the same layout on older releases.
function createGlass(card: boolean): uiMaterial.ImmersiveMaterial | undefined {
  try {
    if (typeof uiMaterial.isImmersiveMaterialSupported === 'function' &&
      uiMaterial.isImmersiveMaterialSupported()) {
      // Content cards stay still. Only individual controls react to touches.
      if (card) {
        return new uiMaterial.ImmersiveMaterial({ style: uiMaterial.ImmersiveStyle.REGULAR,
          interactive: false, applyShadow: false, lightEffect: null });
      }
      return new uiMaterial.ImmersiveMaterial({ style: uiMaterial.ImmersiveStyle.ULTRA_THIN,
        interactive: true, applyShadow: true, lightEffect: { color: '#36FFFFFF' } });
    }
  } catch (e) {}
  return undefined;
}

@Component
export struct GlassDock {
  @BuilderParam content: () => void = emptyContent;
  @Prop card: boolean = false;
  @StorageLink(KEY_GLASS) @Watch('refreshGlass') enabledGlass: boolean = false;
  private material: uiMaterial.ImmersiveMaterial | undefined = undefined;

  aboutToAppear(): void {
    this.refreshGlass();
  }

  private refreshGlass(): void {
    this.material = this.enabledGlass ? createGlass(this.card) : undefined;
  }

  @Builder
  inner() {
    Column() {
      this.content()
    }.width('100%').padding({ left: 12, right: 12, top: 8, bottom: 12 })
      .linearGradient({ angle: 155, colors: [[Palette.GLOW, 0], ['#00FFFFFF', 0.44], ['#0AFFFFFF', 1]] })
      .border({ width: 0.8, color: { top: Palette.RIM, left: Palette.RIM,
        right: Palette.CHIP_BORDER, bottom: Palette.CHIP_BORDER } }).borderRadius(32)
  }

  build() {
    if (!this.enabledGlass) {
      Column() {
        this.inner()
      }.width('100%').borderRadius(32).backgroundColor(Palette.SOLID)
    } else if (this.material !== undefined) {
      Column() {
        this.inner()
      }.width('100%').borderRadius(32).systemMaterial(this.material)
    } else {
      Column() {
        this.inner()
      }.width('100%').borderRadius(32)
        .backgroundEffect({ radius: 20, saturation: 1.32, brightness: 1.02, color: Palette.GLASS })
        .shadow({ radius: 16, color: '#220F1924', offsetY: 5 })
    }
  }
}

// Film perforations and a split negative / positive exposure.
@Component
export struct FilmMark {
  @Prop illuminated: boolean = false;
  @State private glint: number = -85;

  private sweep(): void {
    // A single pass on the film emulsion, with no idle animation loop.
    this.getUIContext().animateTo({ delay: 180, duration: 940, curve: Curve.EaseInOut }, () => {
      this.glint = 85;
    });
  }

  @Builder
  perforations() {
    Row({ space: 7 }) {
      ForEach([0, 1, 2, 3, 4, 5, 6], (i: number) => {
        Row().width(7).height(5).borderRadius(1.5).backgroundColor('#202326')
      })
    }
  }

  build() {
    Column({ space: 6 }) {
      this.perforations()
      Stack() {
        Row() {
          Row().layoutWeight(1).height(52)
            .linearGradient({ angle: 145, colors: [['#FFE0AC', 0], ['#E78F50', 0.56], ['#AE5124', 1]] })
          Row().layoutWeight(1).height(52)
            .linearGradient({ angle: 145, colors: [['#123E50', 0], ['#388592', 0.46], ['#C2F2E3', 1]] })
        }.width(94)
        if (this.illuminated) {
          Row().width(94).height(52)
            .linearGradient({ angle: 144, colors: [['#50FFFFFF', 0], ['#00FFFFFF', 0.48], ['#26CCFAFF', 1]] })
          Row().width(34).height(86).rotate({ angle: 25 }).translate({ x: this.glint })
            .linearGradient({ angle: 90, colors: [['#00FFFFFF', 0], ['#7CFFFFFF', 0.48], ['#00FFFFFF', 1]] })
            .onAppear(() => this.sweep())
        }
      }.width(94).height(52).borderRadius(4).clip(true)
      this.perforations()
    }
    .padding(8).borderRadius(13)
    .linearGradient({ angle: 130, colors: [['#686962', 0], ['#373B3E', 0.54], ['#575B59', 1]] })
    .border({ width: 1, color: this.illuminated ? '#B5F5FAFF' : '#66FFFFFF' })
    .rotate({ angle: -9 })
    .shadow({ radius: 38, color: '#46E98036', offsetY: 12 })
    .accessibilityLevel('no')
  }
}
