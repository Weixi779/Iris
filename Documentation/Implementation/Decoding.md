# Decoding 实施方案

> 状态为已实现 ImageIO 静图解码、GIF 与动态 WebP 解码、动画 metadata 准入和 Pipeline 编排。

相关文档：[总体架构](../../ARCHITECTURE.md) · [Pipeline 技术架构](../Architecture/Pipeline.md) · [Caching 技术架构](../Architecture/Caching.md) · [Presentation / Animation 实施方案](Presentation.md) · [KeyedTaskCoalescer 实施方案](KeyedTaskCoalescer.md)

## 边界

Decoding 的公开扩展只负责：

```text
Data + pixelTarget? + displayScale
→ ImageContainer
```

它不认识 URL、Response、缓存来源、Retry、UI 或播放时钟。

## ImageDecoding

```swift
public protocol ImageDecoding: Sendable {
    func decode(
        _ data: Data,
        pixelTarget: PixelSize?,
        displayScale: CGFloat
    ) async throws -> ImageContainer?
}
```

- `nil`：当前 Decoder 不识别 Data，继续 fallback；
- Container：完成解码；
- `throw`：已经认领格式但失败，终止 fallback。

`pixelTarget` 是可选的最大像素边界，不是精确输出尺寸；它已经是验证完成的正整数 `PixelSize`，Decoder 不再接收或换算 point-size 意图。`nil` 表示保持源像素。`displayScale` 始终独立存在，并同时约束 Poster 和延迟动画帧的 PlatformImage representation。

Pipeline 初始化时取得完整、有序的 Decoder 数组。自定义数组是完整替换，不会自动追加 `ImageDecoder`；Decoder 值在 Pipeline 生命周期内复用，必须允许并发调用且不能热改输出配置。

格式特有配置由具体 Decoder 的强类型值持有。当前没有 Recipe、全局 Registry、Options 字典、Context existential、独立 Detector 或 ImageRepresentation 阶段。

## Decode Work

网络请求在取得字节前就登记解码需求。每个活跃资源内按 `pixelTarget` 和 `displayScale` 区分解码工作，同一 Pipeline 的 decoder 链固定。只要还有一个尺寸正在等待或解码，晚到的其他尺寸就能使用本次下载的 `EncodedImageData`。已完成的尺寸再次被请求时会重新解码。

磁盘路径由完整 Cache-only Load 共享一次读取与解码。每次独立读取都有独立的快照身份。两条路径使用相同的有序 Decoder fallback。后续 Process 用快照身份、尺寸、倍率和有序 Processor identifiers 合并整条加工链。

## 默认 ImageDecoder

`ImageDecoder` 使用 ImageIO：

```text
Data
→ CGImageSource.open
→ ImageIODecodeInput
→ 静图路径 / GIFAnimationDecoder / WebPAnimationDecoder
→ ImageDescriptor 和可选的 ImageAnimation
→ oriented PixelSize
→ admission
→ ImageIO decode / thumbnail
→ PlatformImage
→ ImageContainer
```

内置实现直接消费 Request 中已经规范化的 `pixelTarget`。没有 pixel target 时保持源像素；无论是否存在 pixel target，最终 PlatformImage 都使用显式 displayScale。Core `ImageRequest(url:)` convenience 为这条原图路径显式提供 `@1x`，不是 Decoder 自己猜测屏幕环境。

静态图与 GIF、动态 WebP 的帧共享 ImageIO 解码逻辑，依次完成 orientation、aspect-fit downsample、像素准入和结果上界校验。Pixel target 是最大边界而非精确尺寸，安全的 undersize 输出合法；Raster 默认不放大。

`ImageDecoderConfiguration.maximumOutputPixelCount` 在像素创建前后都执行。`maximumAnimationFrameCount` 必须为正数，默认 `4_096`；Decoder 在获得 source frame count 后、分配 durations 等 O(frameCount) metadata 容器或开始逐帧扫描前拒绝超限动画，并在遍历每一帧前检查 Task cancellation。

Frame-count policy 只约束 Iris 自有的 O(frameCount) metadata 分配与查询，不声称能够中断同步的 `CGImageSourceGetCount`。像素上限仍只约束单个输出画布；两项 policy 都不代表动画全部帧、并发 Decode 或 HDR 精确 byte cost 的总内存预算。

## ImageContainer 与动画

```text
ImageContainer
├── image: PlatformImage
└── animation: ImageAnimation?
```

`image` 始终可立即展示。非空的 `animation` 保存播放所需的元数据与 Reader 工厂。

默认 `ImageDecoder` 打开 ImageIO source 后判断一次动画格式，通过内部 `ImageIOAnimationDecoding` 把 `ImageIODecodeInput` 交给 GIF 或 WebP 解码器。输入包含数据、已打开的 source、帧数、解码尺寸和配置。两个解码器各自解释画布和循环规则，共用 ImageIO 属性读取和像素解码。GIF 支持 `NETSCAPE2.0` 与 `ANIMEXTS1.0`，两种扩展都给出额外重播次数。WebP 给出总播放次数。Decoder 将这些值转换为 `ImageAnimationRepetition`。

内置 Reader 工厂捕获 encoded Data、Descriptor、pixel target 和 displayScale。每个消费者建立自己的 `AnimationFrameReader` actor，由它按需打开 `CGImageSource`。即时图片与所有帧采用同样的尺寸、准入和倍率。自定义 Decoder 可直接构造 `ImageAnimation` 并提供自己的 Reader 工厂。

## 并发与取消

- KeyedTaskCoalescer Actor 只协调 Execution、Consumer、取消和终值，不执行像素工作；
- 相同 Decode Work 只执行一次；Consumer 独立取消；最后一个 Consumer 离开时取消底层 Decode Task；
- Decoder 在每个昂贵阶段边界检查 Task cancellation；同步 ImageIO 调用不承诺瞬时停止；
- Network 或 Data Store 交付后、加入 Decode 执行前再次检查取消，避免已取消 Consumer 启动下一阶段；Store 忽略取消并返回时，阶段间检查仍会阻止 Decode 或后续写入。

## 当前验证

- ordered fallback、claimed failure 与 unsupported format；
- 相同 Cache-only Load 共享 Data read → Decode，不同 pixel target 或 display scale 安全分流；
- Data miss 后相同 Network-capable Load 合并回源，不同 pixel target 或 scale 分流并共享 Network；
- Data lookup/insert 的普通错误报告后降级：读取失败回源，写入失败仍交付已解码结果；取消后的 Data 返回不启动 Decode 或后续写入；
- pixelTarget nil 时静态图、GIF Poster 与 Frame 保留 displayScale；
- ImageIO 原尺寸、pixel-target downsample、orientation、undersize 与像素准入；
- GIF 和动态 WebP 的帧像素、循环、乱序与重复取帧，以及 WebP 局部帧的画布尺寸；
- FrameReader 隔离、释放 ImageIO 缓存后的帧生命周期、APNG 拒绝路径；
- 动画 frame-count 上下界、超限时不分配逐帧 metadata，以及 metadata 遍历期间取消；
- Consumer 独立取消及最后 Consumer 取消。

## 后续

- SVG 等额外格式 Decoder 只在未来出现真实 Consumer 后重新评估；V1 不实现格式插件或注册表；
- APNG、HEICS 和 AVIS 动画解码；

Decoding 不负责播放 UI；播放器、时钟与平台播放生命周期由可选的 `IrisAnimation` 实现。`IrisPresentation` 保持通用加载、Renderer 接口与静态默认展示。Processor 在解码后由 Pipeline 执行，详见[加工合同](../Architecture/Processing.md)。Decoding 不负责 Retry、Processor、渐进式公开 API、视频或通用 Event 流。
