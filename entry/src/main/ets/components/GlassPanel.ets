import { curves } from '@kit.ArkUI';
import { glassSpec, GlassLevel, GlassSpec, Palette, Radius } from '../common/DesignTokens';

/**
 * 液态玻璃容器
 *
 * 层次结构参考 Apple HIG「Liquid Glass」与 OpenGlass 的公开参数：
 *   1. 材质层  —— backgroundBlurStyle + 极低浓度中性底色（clear glass 是
 *                 rgba(255,255,255,0.12) 量级，不是奶白罩层）
 *   2. 上缘高光 —— 1vp 定向白色高光（glint），只在受光侧，显出曲面方向
 *   3. 斜向光泽 —— 表面一道克制的 sheen，让平面有厚度
 *   4. 描边层  —— 外层渐变环 + 内层实心，形成不对称 rim light
 *   5. 阴影层  —— 大半径低透明度投影 + 顶部内阴影
 *
 * 与上一版的关键差异（对照 iOS 相机底部控件）：
 *   - 高光从「整片顶部渐变」收敛为「上缘 1vp 定向线」，避免奶白感
 *   - 描边改为不对称：左上受光最亮、右下最暗（真实玻璃的 rim light）
 *   - 底色浓度大幅降低，让背后的画面透出来（玻璃的意义在于透）
 *
 * 描边用「双层 Stack」而非 borderImage：后者与 borderRadius 同时使用时
 * 渐变常不生效，双层法在 API 22 上表现稳定。
 *
 * 用法：
 *   GlassPanel({ level: GlassLevel.THICK, radius: Radius.PANEL }) {
 *     Text('内容')
 *   }
 */
@Component
export struct GlassPanel {
  @Prop level: GlassLevel = GlassLevel.REGULAR;
  @Prop radius: number = Radius.CARD;
  @Prop contentPadding: number = 0;
  /** 强调态：描边与高光染成琥珀色，用于「已激活」的面板 */
  @Prop active: boolean = false;
  /** 是否显示阴影（嵌套在其它玻璃层内时关掉，避免叠影） */
  @Prop elevated: boolean = true;

  @BuilderParam content: () => void = emptyBuilder;

  private spec(): GlassSpec {
    return glassSpec(this.level);
  }

  build() {
    Stack() {
      // ── 描边层：外层渐变环，135° 对角线，左上受光最亮 ──
      Column()
        .width('100%')
        .height('100%')
        .borderRadius(this.radius)
        .linearGradient({
          angle: 135,
          colors: this.active
            ? [
              ['rgba(245,185,113,0.85)', 0.0],
              ['rgba(245,185,113,0.10)', 0.5],
              ['rgba(245,185,113,0.30)', 1.0]
            ]
            : [
              // rim light：受光侧 0.72 → 中段几乎消失 → 背光侧 0.18
              ['rgba(255,255,255,0.72)', 0.0],
              ['rgba(255,255,255,0.06)', 0.48],
              ['rgba(255,255,255,0.18)', 1.0]
            ]
        })

      // ── 材质层 + 高光层：内层，比外层小 1vp ──
      Stack() {
        // 上缘 1vp 定向高光：只压在最上面一条线，显出曲面朝向
        Column()
          .width('100%')
          .height(1)
          .position({ x: 0, y: 0 })
          .linearGradient({
            angle: 90,
            colors: [
              ['rgba(255,255,255,0.0)', 0.0],
              [this.active ? 'rgba(255,236,205,0.80)' : 'rgba(255,255,255,0.78)', 0.3],
              ['rgba(255,255,255,0.0)', 1.0]
            ]
          })

        // 斜向光泽：极淡的一道掠过，表现玻璃厚度
        Column()
          .width('100%')
          .height('100%')
          .linearGradient({
            angle: 135,
            colors: [
              [`rgba(255,255,255,${this.spec().highlight})`, 0.0],
              ['rgba(255,255,255,0.0)', 0.38],
              ['rgba(255,255,255,0.0)', 1.0]
            ]
          })

        // 内容
        Column() {
          this.content()
        }
        .width('100%')
        .height('100%')
        .padding(this.contentPadding)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
      }
      .width('100%')
      .height('100%')
      .margin(1)
      .borderRadius(this.radius - 1)
      .backgroundColor(this.spec().tint)
      .backgroundBlurStyle(this.spec().blur)
      .clip(true)
    }
    .width('100%')
    .height('100%')
    .shadow(this.elevated ? {
      radius: this.spec().shadowRadius,
      color: `rgba(0,0,0,${this.spec().shadow})`,
      offsetY: 8
    } : { radius: 0, color: Color.Transparent })
  }
}

@Builder
function emptyBuilder() {
}

/**
 * 玻璃胶囊按钮
 *
 * 高光设计参考 iOS 相机底部控件：选中态是「更亮的内嵌胶囊」而非变色，
 * 靠上缘 1vp 定向高光 + 不对称描边表达玻璃厚度。
 * 带按压弹性形变（模拟华为「交互形变」）。
 */
@Component
export struct GlassChip {
  @Prop label: string = '';
  @Prop active: boolean = false;
  @Prop disabled: boolean = false;
  @Prop chipHeight: number = 36;
  @Prop fontSize: number = 13;
  /** 激活时是否使用琥珀实心（而非玻璃） */
  @Prop solidWhenActive: boolean = false;
  onTap: () => void = () => {
  };
  @State pressed: boolean = false;

  /** 上缘 1vp 定向高光（受光侧更亮） */
  @Builder
  glint() {
    Column()
      .width('100%')
      .height(1)
      .linearGradient({
        angle: 90,
        colors: [
          ['rgba(255,255,255,0.0)', 0.0],
          [this.active ? 'rgba(255,236,205,0.85)' : 'rgba(255,255,255,0.60)', 0.3],
          ['rgba(255,255,255,0.0)', 1.0]
        ]
      })
  }

  build() {
    Stack() {
      Text(this.label)
        .fontSize(this.fontSize)
        .fontWeight(this.active ? FontWeight.Medium : FontWeight.Normal)
        .fontColor(this.active && this.solidWhenActive
          ? '#1A1206'
          : (this.active ? Palette.ACCENT : Palette.TEXT2))
        .textAlign(TextAlign.Center)
      // 注意：这里不能加 maxLines + textOverflow(Ellipsis)。
      // Text 一旦声明省略号，就会「尽量占满父容器宽度」，
      // 胶囊会被拉伸成整行宽（实测变焦/镜头胶囊全部变形）。
      // 文字过长应由外层容器换行承载，而不是拉伸胶囊。
    }
    .padding({ left: 16, right: 16 })
    .height(this.chipHeight)
    .borderRadius(Radius.PILL)
    .clip(true)
    // 上缘高光必须用 overlay 而不是子节点：子节点写 width('100%') 会按父容器
    // 最大约束解析，把没有显式宽度的 Stack 撑成整行宽（胶囊被拉伸变形的根因）。
    .overlay(this.glint())
    .backgroundColor(
      this.active && this.solidWhenActive
        ? Palette.ACCENT
        : (this.active ? Palette.ACCENT_SOFT : Palette.CHIP_BG)
    )
    .border({
      width: 1,
      color: this.active ? Palette.ACCENT_GLOW : Palette.CHIP_BORDER
    })
    .backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THIN)
    .shadow(this.active ? {
      radius: 14,
      color: 'rgba(245,185,113,0.35)',
      offsetY: 0
    } : { radius: 0, color: Color.Transparent })
    .opacity(this.disabled ? 0.4 : 1)
    .scale({ x: this.pressed ? 0.94 : 1, y: this.pressed ? 0.94 : 1 })
    .animation({ curve: curves.springMotion(0.28, 0.9) })
    .onTouch((e: TouchEvent) => {
      if (this.disabled) {
        return;
      }
      if (e.type === TouchType.Down) {
        this.pressed = true;
      } else if (e.type === TouchType.Up || e.type === TouchType.Cancel) {
        this.pressed = false;
      }
    })
    .onClick(() => {
      if (!this.disabled) {
        this.onTap();
      }
    })
  }
}
