@Entry
@Component
struct TestPage {
  build() {
    Column() {
      Text('Hello FilmViewer')
        .fontSize(24)
        .fontColor(Color.White)
        .margin({ top: 100 })
      Text('App is running')
        .fontSize(16)
        .fontColor('#888888')
        .margin({ top: 20 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Color.Black)
  }
}
