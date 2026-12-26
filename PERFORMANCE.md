# Snaplet 1.6.0 性能测试方法

在项目根目录运行下列脚本。命令行基准使用合成内容，窗口测试需要在 Mac 图形会话中打开编译后的测试应用。测试中的 `Tests/SampleClip.mp4` 为两秒的无声合成测试图。

| 测试内容 | 运行方式 |
| --- | --- |
| 拼接精度 | `./Tools/scroll-replay.sh` 分别检查横向、纵向 50% 至 95% 的步长，并核对静止、无重叠、倒退和周期图案。 |
| 高速滚动 | `./Tools/fast-scroll-checks.sh` 构建后打开 `.build/SnapletFastScrollChecks.app`，点 Run Both。测试窗口按 30 Hz 更新，在约两秒内前进十屏，核对最终十一屏的尺寸和条纹位置。 |
| 拼接和预览耗时 | `./Tools/screen-bench.sh` 记录合成画面的处理时间，系统采集和文件写入耗时另计。 |
| 图像处理 | `./Tools/benchmark.sh` 运行图像处理基准。 |
| OCR 和抠图 | `./Tools/latency-checks.sh` 构建后打开 `.build/SnapletLatency.app`，区分首次使用和后续处理的延迟。 |

比较两次结果时使用相同的画面、选区尺寸和编译配置。显示器刷新率、实际画面变化和系统负载会影响采集速度。网页中固定元素、空白和重复列表可能使可用重叠减少。

## 采集与匹配

- 1.5.0 每次读图、拼接、更新预览后再等 160 毫秒。1.6.0 用 ScreenCaptureKit 连续采集。420 万像素以内请求最高 60 帧/秒，更大选区请求最高 30 帧/秒。系统表面池深度分别为 5 和 3。复制选区后及时释放系统缓冲区，应用内另留 1 至 5 个待处理帧，按约 48 MiB 的预算调整，至少保留一个。若初次无法启动，仍可逐张截图。
- 后台串行拼接。仅合并预览刷新请求，展开时最短间隔 65 毫秒，收起时 150 毫秒。暂停时关闭采集，完成时停止接收新帧并处理已有队列。滚动期间若短暂失配，会等约 280 毫秒再提示回滚。
- 检测固定栏，分别从两帧中找边缘，初筛候选位移后逐行复核。短重叠需要两端都有独特且分开的特征。若多个位移同样可信，保留上一次成功的位置。90% 是搜索上限，空白、重复列表、固定栏和动态元素都会缩小实际可用范围。
- 对原生 sRGB BGRA 画面，先将垂直于滚动方向的维度缩到 64 像素，再转灰度用于匹配。拼图保留原始分辨率。

参考 [Apple 的 ScreenCaptureKit 帧率和表面池说明](https://developer.apple.com/videos/play/wwdc2022/10155/)、[ScrollSnap 的重叠像素验证](https://github.com/Brkgng/ScrollSnap/blob/main/ScrollSnap/Managers/StitchingManager.swift) 和 [screenshots 的逐行匹配](https://github.com/ciro-maciel/screenshots/blob/main/Sources/Screenshots/Capture/Stitcher.swift)。本次未添加第三方依赖。
