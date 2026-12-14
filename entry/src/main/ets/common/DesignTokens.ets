import { curves } from '@kit.ArkUI';

/**
 * 液态玻璃设计系统（Liquid Glass Design Tokens）
 *
 * 层次与参数对齐 Apple HIG「Liquid Glass」的公开描述与 OpenGlass 的调参值：
 *   - clear glass 表面浓度约 rgba(255,255,255,0.12)，几乎不遮罩背后内容
 *   - glint（定向高光）0.72–0.78，只压在受光侧的 1vp 上
 *   - rim（描边）0.25 量级，不对称：受光侧亮、背光侧暗
 *   - 中心保持平坦、清晰，折射与高光集中在边缘
 *
 * 华为「沉浸光感」的五档材质语义与之同构（超薄→超厚），但系统级 uiMaterial
 * 需 API 26 且仅对导航栏/底部页签/弹窗生效，自由布局的面板用不上，
 * 故这里手工实现同样的分层。
 */

/** 材质厚度档位，对应华为五档语义 */
export enum GlassLevel {
  /** 超薄：浮动工具栏、高度透明背景 */
  ULTRA_THIN = 0,
  /** 薄：搜索框、胶囊按钮 */
  THIN = 1,
  /** 常规：通用卡片 */
  REGULAR = 2,
  /** 厚：菜单、浮层面板 */
  THICK = 3,
  /** 超厚：弹窗、完全模糊背景 */
  ULTRA_THICK = 4
}

export class GlassSpec {
  blur: BlurStyle;
  /** 材质底色（带透明度，保留通透感） */
  tint: string;
  /** 斜向光泽不透明度（sheen，非上缘那条 1vp glint） */
  highlight: number;
  /** 描边不透明度 */
  stroke: number;
  /** 阴影不透明度 */
  shadow: number;
  /** 阴影半径 */
  shadowRadius: number;

  constructor(blur: BlurStyle, tint: string, highlight: number,
    stroke: number, shadow: number, shadowRadius: number) {
    this.blur = blur;
    this.tint = tint;
    this.highlight = highlight;
    this.stroke = stroke;
    this.shadow = shadow;
    this.shadowRadius = shadowRadius;
  }
}

/**
 * 五档材质规格。
 *
 * tint 刻意压得很低：玻璃的意义在于「透」，罩层越重越像磨砂塑料板。
 * 暗房场景下用极低浓度的中性色即可保持文字对比，不必靠加厚底色。
 */
export function glassSpec(level: GlassLevel): GlassSpec {
  switch (level) {
    case GlassLevel.ULTRA_THIN:
      return new GlassSpec(BlurStyle.COMPONENT_ULTRA_THIN, 'rgba(255,255,255,0.04)', 0.05, 0.20, 0.10, 12);
    case GlassLevel.THIN:
      return new GlassSpec(BlurStyle.COMPONENT_THIN, 'rgba(255,255,255,0.06)', 0.06, 0.24, 0.14, 16);
    case GlassLevel.REGULAR:
      return new GlassSpec(BlurStyle.COMPONENT_REGULAR, 'rgba(255,255,255,0.08)', 0.07, 0.28, 0.18, 24);
    case GlassLevel.THICK:
      return new GlassSpec(BlurStyle.COMPONENT_THICK, 'rgba(20,20,24,0.30)', 0.06, 0.26, 0.24, 32);
    case GlassLevel.ULTRA_THICK:
      return new GlassSpec(BlurStyle.COMPONENT_ULTRA_THICK, 'rgba(20,20,24,0.44)', 0.05, 0.24, 0.30, 40);
    default:
      return new GlassSpec(BlurStyle.COMPONENT_REGULAR, 'rgba(255,255,255,0.08)', 0.07, 0.28, 0.18, 24);
  }
}

/**
 * 主题色板 —— 全部走资源限定符（base = 浅色，dark = 深色）。
 *
 * 不能写成硬编码颜色字符串：系统做深浅色切换时只会重新解析资源，
 * 硬编码值永远不变，浅色系统下白字会压在浅色玻璃上完全不可读。
 */
export class Palette {
  /** 背景：纯黑，模拟暗房（浅色模式为浅灰） */
  static readonly BG: Resource = $r('app.color.fv_bg');
  /** 主强调色：暖琥珀，取自胶片片基 */
  static readonly ACCENT: Resource = $r('app.color.fv_accent');
  static readonly ACCENT_SOFT: Resource = $r('app.color.fv_accent_soft');
  static readonly ACCENT_GLOW: Resource = $r('app.color.fv_accent_glow');
  /** 状态色 */
  static readonly OK: Resource = $r('app.color.fv_ok');
  static readonly INFO: Resource = $r('app.color.fv_info');
  static readonly WARN: Resource = $r('app.color.fv_warn');
  static readonly DANGER: Resource = $r('app.color.fv_danger');
  /** 文本层级 */
  static readonly TEXT1: Resource = $r('app.color.fv_text1');
  static readonly TEXT2: Resource = $r('app.color.fv_text2');
  static readonly TEXT3: Resource = $r('app.color.fv_text3');
  /** 细线 */
  static readonly HAIRLINE: Resource = $r('app.color.fv_hairline');
  /** 胶囊底色 / 描边 / 滑轨 */
  static readonly CHIP_BG: Resource = $r('app.color.fv_chip_bg');
  static readonly CHIP_BORDER: Resource = $r('app.color.fv_chip_border');
  static readonly TRACK: Resource = $r('app.color.fv_track');
}

/**
 * 主题模式（持久化到 preferences）。
 *
 * FOLLOW 必须映射到 COLOR_MODE_NOT_SET：setColorMode 是「覆盖」而非「建议」，
 * 一旦设成 LIGHT/DARK，应用层就被钉死，系统再切也不会传下来，
 * onConfigurationUpdate 也不会触发，跟随系统就失效了。
 */
export enum ThemeMode {
  FOLLOW = 0,
  LIGHT = 1,
  DARK = 2
}

/** 圆角规范 —— 胶囊用高度一半，卡片 20–28 */
export class Radius {
  static readonly PILL: number = 999;
  static readonly CHIP: number = 18;
  static readonly CARD: number = 24;
  static readonly PANEL: number = 28;
  static readonly SHEET: number = 32;
}

/** 间距规范（4 的倍数） */
export class Space {
  static readonly XS: number = 4;
  static readonly S: number = 8;
  static readonly M: number = 12;
  static readonly L: number = 16;
  static readonly XL: number = 20;
  static readonly XXL: number = 28;
}

/** 动效 —— 弹簧物理替代贝塞尔，可打断不跳变 */
export class Motion {
  /** 标准弹簧：response 0.4s，阻尼比 0.8（轻微回弹） */
  static spring(): ICurve {
    return curves.springMotion(0.4, 0.8);
  }
  /** 利落弹簧：response 0.28s，阻尼比 0.9（几乎无回弹），用于按压反馈 */
  static snappy(): ICurve {
    return curves.springMotion(0.28, 0.9);
  }
  /** 柔和弹簧：response 0.5s，阻尼比 0.75，用于面板展开 */
  static gentle(): ICurve {
    return curves.springMotion(0.5, 0.75);
  }
}

/** 字号规范 */
export class Font {
  static readonly CAPTION: number = 11;
  static readonly FOOTNOTE: number = 12;
  static readonly BODY: number = 14;
  static readonly SUBTITLE: number = 16;
  static readonly TITLE: number = 20;
  static readonly HERO: number = 32;
}
