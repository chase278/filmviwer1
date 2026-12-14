export enum ThemeMode {
  FOLLOW = 0,
  LIGHT = 1,
  DARK = 2
}

export class Palette {
  static readonly BG: Resource = $r('app.color.fv_bg');
  static readonly ACCENT: Resource = $r('app.color.fv_accent');
  static readonly ACCENT_SOFT: Resource = $r('app.color.fv_accent_soft');
  static readonly TEXT1: Resource = $r('app.color.fv_text1');
  static readonly TEXT2: Resource = $r('app.color.fv_text2');
  static readonly TRACK: Resource = $r('app.color.fv_track');
  static readonly CHIP_BG: Resource = $r('app.color.fv_chip_bg');
  static readonly CHIP_BORDER: Resource = $r('app.color.fv_chip_border');
  static readonly GLASS: Resource = $r('app.color.fv_glass');
  static readonly RIM: Resource = $r('app.color.fv_rim');
  static readonly ON: Resource = $r('app.color.fv_on');
  static readonly GLOW: Resource = $r('app.color.fv_glow');
}
