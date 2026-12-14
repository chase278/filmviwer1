# FilmViewer

原生 HarmonyOS 胶片取景器。用 ArkUI 显示实时预览，C++ 处理 NV21 转换和成片，应用仅申请相机权限。

## 翻拍

1. 在均匀背光下，把未曝光的透明片基对准中央小框，点击「采样」。校准后自动转正。换卷或换光源时重新采样。
2. 将画面移回底片，使用网格校正倾斜。「看原片」用于对照。「调色」可调整强度和色温，点击重置可恢复默认值。
3. 轻点中央保存按钮拍摄。首次使用请按系统提示授权。原片直接写入相机 JPEG，转正片按快门时的参数处理后保存。上一张保存时可继续拍摄，最多保留两张待处理照片。
4. 左滑倍率栏查看更多焦段，双指捏合连续变焦。系统提供等效焦距时，左上角显示对应的毫米数。倍率是相机会话的变焦值，不能据此确定实际使用了哪颗物理镜头。
5. 在调色面板中点击「彩色负片」切换到黑白。设置页支持 135 或方形构图线，仅辅助取景。点顶部「即时」可切换为两秒倒计时，减少手按快门造成的抖动。

## 相册授权与保存

采用华为 [SaveButton](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-references/ts-security-components-savebutton/) 获取单次用户操作对应的临时写入权限，不在清单申请受限的 WRITE_IMAGEVIDEO。API 19 及以前授权持续 10 秒，API 20 起持续 1 分钟。超时或授权失败会提示保存失败。打包时 createAsset 可能产生权限静态告警，授权以系统控件的成功回调为准。参见 [Media Library Kit 常见问题](https://developer.huawei.com/consumer/cn/doc/harmonyOS-faqs/media-library-kit-faqs-0001/)。


## 开发

用 DevEco Studio 26.0.1 打开本目录并同步依赖。采用内置 SDK，兼容 API 12，目标 API 18。默认配置生成未签名包。真机调试在本机「项目结构 → 签名配置」中选择匹配的调试证书，并为 default 产品关联对应 signingConfig。覆盖安装需要与已安装版本签名一致。不要提交本地证书、签名材料或包含口令的配置。

在 macOS 安装 C++17 编译器和 Node.js 24 或更新版本后运行 `sh tests/run.sh`。脚本分别验证默认与强制标量路径，再检查彩色及黑白转正矩阵、变焦范围和最小倍率。打印的计时仅覆盖主机上的 NV21 转换。

## 实现与验证范围

- 取景器保留 XComponent 直出。只有请求采样或显示转正时才从副预览提取并转换像素。进入设置页暂停转换。始终保留 getZoomRatioRange 的下限，API 26 起合并系统报告的 [ZoomPointInfo](https://developer.huawei.com/consumer/cn/doc/harmonyos-references/arkts-apis-camera-i/)。未提供等效焦距时只显示倍率。
- 取景框与采样区域均为画面中心宽高的 12%。以片基透射值作为黑点，三通道共同计算曝光补偿。预览与成片共享颜色矩阵。运算是线性近似，未针对不同乳剂或光源做色彩标定。
- 按 NV21 的 VU 顺序解码，使用 BT.601 限幅近似。不同设备的色彩空间及相机 JPEG 处理可能导致预览和成片存在差异。
- 直接在由 N-API 保持引用的私有输出缓冲中执行查表，去除两个全尺寸 RGBA 临时数组，1200 万像素时理论减少 96 MB 分配。实际峰值还取决于解码和系统缓存。
- 建议发布前覆盖测试横竖屏切换、相机权限拒绝、前后台切换、不同光源、拒绝授权和连续拍摄，比较导出方向、色彩和峰值内存。

设计参考 [HarmonyOS 沉浸光感](https://developer.huawei.com/consumer/cn/doc/harmonyOS-guides/arkts-immersive-light-sense-overview/) 和 [Apple Materials](https://developer.apple.com/design/human-interface-guidelines/materials)。通过 ArkUI 的模糊、边缘高光和主题色实现悬浮控制区。相关接口见华为 [CameraFormat](https://developer.huawei.com/consumer/cn/doc/harmonyOS-references/arkts-apis-camera-e/) 和 [ColorFilter](https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/arkts-implementing-image-filters/)。
