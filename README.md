# FilmViewer

FilmViewer 是一款原生 HarmonyOS 胶片取景器。拍摄前，用手机为 135 或 120 胶片机测光。冲洗后，翻拍底片、实时预览转正效果并调色。

[下载 v2.3.1](https://github.com/chase278/filmviwer1/releases/tag/v2.3.1) · [更新记录](CHANGELOG.md) · [胶片测光](#胶片测光) · [构建与测试](#开发)

从 **2.3.1** 起，原片和转正片都按所选画幅保存。选择 1:1 或 3:2 时，照片会按取景框居中裁切。想保留完整画面，请选第一档相机原始比例。本版还修复了平板旋转后预览倒置、成片方向偏转和倍率按钮显示不全的问题。

<p align="center">
  <img src="docs/images/meter.jpeg" width="55%" alt="胶片测光，拖动 ISO 刻度尺后显示建议快门">
  <img src="docs/images/color-pad.jpeg" width="39%" alt="底片翻拍，点阵调色盘与倍率滑块">
</p>

上图为 2.2.0 的测光和调色操作示例。新版取景器使用白色快门，镜头信息仅在切换时短暂显示。

相机权限用于取景、测光和拍照，振动权限用于刻度尺的触感反馈。测光取样仅在内存中处理，不会写入相册。

## 翻拍

1. 在均匀背光下，把未曝光的透明片基对准中央小框，点击「采样」。校准后自动转正。换卷或换光源时重新采样。
2. 将画面移回底片，使用网格校正倾斜。「看原片」用于对照。「调色」可调整强度和色温，点击重置可恢复默认值。
3. 轻点中央白色快门拍摄。按下快门时选定的画幅适用于原片和转正片。上一张保存时可继续拍摄，最多保留两张待处理照片。
4. 在倍率栏轻点或拖动切换镜头。切到新档位时，取景器左上角短暂显示原片或转正状态、倍率，以及系统提供的等效焦距，约 1.2 秒后淡出。重复点选同一档或双指捏合变焦时不会弹出提示。倍率是相机会话的变焦值，不能据此确定实际使用了哪颗物理镜头。
5. 采样后点「调色」或上滑打开点阵。左右调整色彩浓淡，上下调整明暗，轻点两侧数字让对应参数归零。点「浓度」可切换风格浓度、色温或转正强度。点「重置」恢复标准色彩。
6. 调色时，左右滑动取景画面或点阵两侧可切换标准、琥珀、玫瑰金、金色、中性、冷调和黑白。风格名称只在切换时短暂出现。黑白模式仅调明暗。在点阵以外下滑或点「收起」可关闭调色面板。
7. 点取景器右上角，在下拉菜单中点选或上下滑动选择画幅。第一档保留相机完整画面（通常为 4:3）。选择 1:1 或 3:2 时，网格跟随可见区域，照片按取景框居中裁切。3:2 竖拍时保存为 2:3。也可以从按钮直接下滑到目标比例，松手选定。点菜单外或返回可取消。定时拍照在「设置 → 拍摄 → 快门定时」中。

## 胶片测光

1. 从顶部「测光」进入。轻点或横滑选择参数。进入画幅选项后选择 135 或 120（6×4.5、6×6、6×7、6×9）。点「焦距」并按镜头上标注的实际毫米数选档，支持 24、28、35、40、50、80、85 mm 等焦段。拖动时预览数值，松手后调整取景。
2. 点选焦距、ISO、光圈或补偿，向左拖动刻度尺调大数值，向右拖动调小，松手吸附到中心刻度。也可以直接轻点刻度。轻点左下角的「光圈优先」可切到「快门优先」，此时光圈刻度换成快门刻度。补偿范围为 ±3 EV，每次 1/3 档。正补偿增加曝光。
3. 对准主体，等自动曝光稳定后轻点「测光」。应用在内存中读取临时照片的光圈、ISO 和曝光时间，随后释放数据，不向相册写入测光照片。结果默认锁定。支持实时元数据时，可以切到「实时」再按「锁定」。改画幅或焦距会清除旧读数，需按新构图重新测光。
4. 在锁定状态下，可改胶卷 ISO、光圈、快门和补偿，直接比较不同参数组合。建议值取就近的常用档位，提示文字中的偏差表示该档位相对计算值的曝光差。超过 1 秒时显示计算时长，请自行查阅胶卷的倒易律失效补偿表。
5. 点击「翻拍」或系统返回键退出测光。原始采样结果、选用的调色风格和倍率均保留。

拖动刻度尺跨档时会轻震，经过整档稍强。EV 补偿在整数档（含 0）加强，ISO 和光圈按曝光整档加强，现有快门档均为整档。焦距在 24、35、40、50、80、85、105、135、200 mm 加强。切换参数、轻点刻度和松手吸附时不额外振动。快速滑动在同一帧跨过多档时只反馈一次，优先保留整档。应用使用[鸿蒙预置振动效果](https://developer.huawei.com/consumer/cn/doc/harmonyOS-references/js-apis-vibrator/)，机型不支持预置触感时仍可正常调节。

**测光验证**　开发者已用自己的相机进行对照。在本次实测场景中，FilmViewer 给出的曝光建议与相机测光结果一致。不同手机、镜头和光线条件仍可能带来偏差，建议首次使用时用自己的设备试拍对照。

手机通过自动曝光估算反射光。实时 ISO 与快门来自相机回调，若实时光圈接口返回 0，则使用当前构图最近一次测光取得的光圈。缺少必要数据时不显示推测值。画幅和焦距仅确定视角，不会改变同一光照、光圈和 ISO 下的曝光计算。边框外的亮暗区域也可能影响相机自动曝光。

按 36×24、56×41.5、56×56、69×56、84×56 mm 近似计算视角。优先采用设备报告的 1× 等效焦距，缺失时按 24 mm 估算并标注。目标视角超出最广镜头时会提示。与实际胶片机取景范围可能有差异。

## 设置与反馈

- 外观、拍摄画幅、快门定时和转正保存支持轻点与横向拖动。松手后选项吸附到最近一档。测光模式下的胶片画幅只辅助构图，不改变翻拍设置。
- 「帮助与反馈」包含翻拍、调色和测光说明。点「写邮件」打开系统邮件应用并填入收件人和版本号，邮件由用户自行发送。没有可用的邮件应用时，可点「复制邮箱」。「关于」显示当前安装版本及相机与相册的用途。
- 左缘右滑或使用系统返回键可逐级返回。短距离慢滑松手会取消返回。上层页面退出时保留上一页的滚动位置。交互参考 Apple 的[导航栈](https://developer.apple.com/documentation/uikit/uinavigationcontroller)和[边缘返回手势](https://developer.apple.com/documentation/uikit/uinavigationcontroller/interactivepopgesturerecognizer)。

## 液态玻璃与倍率切换

在「设置 → 液态玻璃」中开关，首次安装默认关闭，选项保存在本机。开启后优先使用[鸿蒙沉浸式材质](https://developer.huawei.com/consumer/cn/doc/harmonyos-references/arkts-apis-uimaterial/)，不支持时用轻量模糊和边缘高光。设置页沿用取景器的材质，保留进入时的低分辨率环境色。参考华为的[沉浸光感组件适配](https://developer.huawei.com/consumer/cn/doc/harmonyos-guides/arkts-immersive-light-sense-component-adaptation/)和[光感交互配置](https://developer.huawei.com/consumer/cn/doc/harmonyOS-guides/arkts-immersive-light-sense-common-capability/)，内容卡片关闭整块触摸发光，按钮与选中滑块的局部高光随手指移动。点倍率可切换镜头，倍率栏能完整显示时也能拖动滑块，松手后吸附到最近一档。倍率较多时可横向滚动。

背景仅延展当前预览画面的边缘色彩。当前测试手机提供一个后置相机入口，报告 13、24、88 mm 三个焦距，无法独立打开两颗后摄。框外没有拍摄到新的景物。相关限制见华为[相机设备管理](https://developer.huawei.com/consumer/cn/doc/harmonyOS-guides/camera-device-management/)和[多摄同开](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-Guides/camera-concurrent-open/)。

取景器顶部的固定按钮在支持 [HDS 组件点光源](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-references/ui-design-hdseffect/)的 HarmonyOS 6.0 及以上系统上使用柔和光源，邻近按钮边缘接收羽化高光。系统点光源的位置固定，移动的滑块和滚动面板按[华为标题栏光感设计](https://developer.huawei.com/consumer/cn/doc/design-guides/titlebar-0000001929628982/)在各自页面共享触点坐标，逐个绘制近处控件的受光。测光模式的参数、画幅、刻度尺和优先模式切换键也会响应。关闭液态玻璃会关闭这些效果。光效只影响操作界面。

## 相册授权与保存

通过 CameraKit 的 [photoAssetAvailable 回调](https://developer.huawei.com/consumer/cn/doc/doccenter-feature-dev/bpta-camera-shot2see/) 取得本次拍摄的临时资源，使用 [saveCameraPhoto](https://developer.huawei.com/consumer/cn/doc/harmonyos-references/arkts-apis-photoaccesshelper-mediaassetchangerequest/) 写入相册。转正模式按快门时的参数处理，通过 addResource 提交。若转正失败，尝试保留原片并在界面提示。清单未申请通用相册读写权限，编译器会针对通用媒体读写接口发出静态权限警告，需要在目标设备验证相机临时资源的读写。

在「设置 → 拍摄 → 转正保存」选择处理方式，选项保存在本机。两种模式都遵循拍摄画幅。无需裁切或调色时直接保存原片。裁切或转正时按照片的 EXIF 方向处理，JPEG 编码质量为 95。若处理失败，应用会尝试保存未裁切的原片并提示。

- **画质优先**为默认模式。等待相机完成高质量图像处理再转正，弱光下更适合保留细节。
- **快速保存**用相机当前可用的全尺寸图像转正，减少等待，暗部噪点可能更多。首帧像素数不足或无法读取时，自动改用高质量图像。设备不支持[分段式拍照](https://developer.huawei.com/consumer/cn/doc/harmonyOS-guides/camera-deferred-capture/)时，两种模式的耗时可能相近。

连续拍摄时，最多两张照片同时向系统请求图像，只允许一张进入全尺寸解码、转正和编码。用 HiLog 按 FilmViewer 标签筛选，`saved` 记录从快门到相册提交完成的时间，`timings` 分别记录等待图像、排队、解码、转正、JPEG 编码和提交时间，单位为毫秒。`direct=1` 表示直接处理解码后的 PixelMap。

## 变焦与画幅

点击倍率使用 CameraKit 的 setSmoothZoom，接口报错时退回 setZoomRatio。双指变焦合并短时间内的手势更新，延后读取实际倍率，避免刚切换时读到上一帧的数值。最广档小于 1× 时显示一位小数，底层始终使用相机会话给出的真实下限，例如 0.55× 显示为 0.6×。

画幅菜单通过 ArkUI 的 bindMenu 锚定在按钮下方，和「设置 → 拍摄 → 拍摄画幅」共用选项。开启液态玻璃后，菜单采用系统背景虚化和跟手高光。菜单展开期间，额外从现有 NV21 副预览流采样，在圆角边缘呈现折射，中央的文字与图标保持清晰。副预览格式不支持时保留系统虚化与高光。画幅遮罩使用 300 毫秒缓入缓出动画。保存时按相同比例从全分辨率照片中心截取最大的整数像素区域，不拉伸画面。

## 开发

用 DevEco Studio 26.0.1 打开本目录并同步依赖。采用内置 SDK，兼容 API 12，目标 API 18。默认配置生成未签名包。真机调试在本机「项目结构 → 签名配置」中选择匹配的调试证书，并为 default 产品关联对应 signingConfig。覆盖安装需要与已安装版本签名一致。不要提交本地证书、签名材料或包含口令的配置。

在 macOS 安装 C++17 编译器和 Node.js 24 或更新版本后运行 `sh tests/run.sh`。脚本分别验证默认与强制标量路径，再检查调色矩阵、变焦范围、画幅裁切、滑块位置、EXIF 解析、曝光换算和各画幅的视角边界，并模拟旋转、折叠切屏、连续保存、测光回调、超时重试与刻度尺触感。打印的计时仅覆盖主机上的 NV21 转换。

## 实现与验证范围

- 参考华为[适配相机旋转角度](https://developer.huawei.com/consumer/cn/doc/harmonyOS-guides/camera-rotation-angle-adaptation/)，相机会话配置完成后监听屏幕方向和折叠屏显示模式变化。原片预览由 CameraKit 设置方向，转正预览和环境色使用同一角度。按下快门时，以屏幕方向计算照片旋转角，避免平放时重力读数与取景方向不一致。
- 在 TGR-W10 平板上切换应用窗口的四个方向，检查了原片与转正预览、180° 翻转和调色盘展开时的倍率栏。相册读回的原始画幅为 4160×3120，方形为 3120×3120，3:2 横拍为 4158×2772，竖拍为 2772×4158。折叠屏内外屏切换仍待实机验证。
- 取景器保留 XComponent 直出。仅采样和转正时转换完整的副预览帧。开启液态玻璃后，从 NV21 直接读取 24×18 个色块，向外填充边缘颜色。进入设置页暂停转换。始终保留 getZoomRatioRange 的下限，API 26 起合并系统报告的 [ZoomPointInfo](https://developer.huawei.com/consumer/cn/doc/harmonyos-references/arkts-apis-camera-i/)。未提供等效焦距时只显示倍率。
- 取景框与采样区域均为画面中心宽高的 12%。以片基透射值作为黑点，三通道共同计算曝光补偿。预览与成片共享颜色矩阵。运算是线性近似，未针对不同乳剂或光源做色彩标定。
- 按 NV21 的 VU 顺序解码，使用 BT.601 限幅近似。不同设备的色彩空间及相机 JPEG 处理可能导致预览和成片存在差异。
- API 15 及以上优先在工作线程通过 [PixelMap 像素锁](https://developer.huawei.com/consumer/cn/doc/harmonyos-references/capi-pixelmap-native-h)直接修改仅属于本次拍摄的 RGBA 图像，跳过整图读出、复制和重建。处理时保留行填充和透明度，解锁后再编码。无法锁定时回退到原来的缓冲区路径。测试包含直接处理与缓冲区结果比对、连续保存、低分辨率回退、超时和失败恢复。
- 建议发布前覆盖测试横竖屏切换、相机权限拒绝、前后台切换、不同光源、拒绝授权和连续拍摄，比较导出方向、色彩和峰值内存。

设计参考 [HarmonyOS 沉浸光感](https://developer.huawei.com/consumer/cn/doc/harmonyOS-guides/arkts-immersive-light-sense-overview/) 和 [Apple Materials](https://developer.apple.com/design/human-interface-guidelines/materials)。通过 ArkUI 的模糊、边缘高光和主题色实现悬浮控制区。相关接口见华为 [CameraFormat](https://developer.huawei.com/consumer/cn/doc/harmonyOS-references/arkts-apis-camera-e/) 和 [ColorFilter](https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/arkts-implementing-image-filters/)。
