import { Palette } from '../common/DesignTokens';

@Builder
function emptyContent() {}

@Component
export struct GlassDock {
  @BuilderParam content: () => void = emptyContent;

  build() {
    Column() {
      this.content()
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 8, bottom: 12 })
    .backgroundBlurStyle(BlurStyle.COMPONENT_THIN)
    .backgroundColor(Palette.GLASS)
    .linearGradient({ angle: 150, colors: [['#20FFFFFF', 0], ['#00FFFFFF', 0.52], [Palette.GLOW, 1]] })
    .borderRadius(32)
    .border({ width: 1, color: { top: Palette.RIM, left: Palette.CHIP_BORDER,
      right: Palette.CHIP_BORDER, bottom: Palette.CHIP_BORDER } })
    .shadow({ radius: 18, color: '#19000000', offsetY: 6 })
  }
}

// Film perforations and a split negative / positive exposure.
@Component
export struct FilmMark {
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
      Row() {
        Row().layoutWeight(1).height(52)
          .linearGradient({ angle: 145, colors: [['#FFE0AC', 0], ['#E78F50', 0.56], ['#AE5124', 1]] })
        Row().layoutWeight(1).height(52)
          .linearGradient({ angle: 145, colors: [['#123E50', 0], ['#388592', 0.46], ['#C2F2E3', 1]] })
      }.width(94).borderRadius(4).clip(true)
      this.perforations()
    }
    .padding(8).borderRadius(13)
    .linearGradient({ angle: 130, colors: [['#686962', 0], ['#373B3E', 0.54], ['#575B59', 1]] })
    .border({ width: 1, color: '#66FFFFFF' })
    .rotate({ angle: -9 })
    .shadow({ radius: 38, color: '#46E98036', offsetY: 12 })
    .accessibilityLevel('no')
  }
}
