# Decoding 实施方案

> 状态：V1 的 ImageIO 静态解码、GIF 动画、动画 metadata 准入与 Pipeline 编排已经落地；SVG 等额外格式不属于 V1。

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

Network 或 Data Cache 命中都会交付：

```swift
struct EncodedImageData: Sendable {
    let data: Data
    let workIdentity: EncodedDataWorkIdentity
}
```

Pipeline 使用独立 Decode Coalescer：

```text
DecodeWorkIdentity
= EncodedDataWorkIdentity
+ pixelTarget
+ displayScale
```

- encoded identity 是一次不可持久化的 bytes snapshot 证明；
- URL、Data Cache Key 或 Data 哈希不能替代它；
- pixelTarget 与 displayScale 均参与严格相等性，`nil pixelTarget @2x` 与 `nil pixelTarget @3x` 不合并；
- Decoder 链不重复进入 Key，因为每个 Pipeline 拥有独立 Coalescer，且链在初始化后不变；
- Work Identity 不是最终 Image Cache Key；跨 Pipeline 的最终结果兼容性由 Image Cache endpoint 与 backing logical keyspace 边界承担。

公开 Load 先完成 Image Cache fast lookup；存在 Data Cache 时，`CachedImageLoadWorkIdentity` 合并 Cache-only read → Decode。完整 Cache-only miss 后，每个 Consumer 独立准备 Provider Request，再由 `NetworkImageLoadWorkIdentity` 合并回源、Decode 与回写；不同 pixel target 或 display scale 仍能在内部共享 Network Work。`EncodedImageData` 只保存 Data 与 snapshot identity，不附着完成结果或临时图片缓存。

Network 与 Data Cache 在 Decode Coalescer 汇流：一次共享 Network Work 只创建一个 snapshot identity；Data Store 的每次独立命中创建新的 identity，而同一 Cache-only Work 的 Consumer 共享它。Decode Coalescer 自身仍只保存进行中的 Execution。

## 默认 ImageDecoder

`ImageDecoder` 使用 ImageIO：

```text
Data
→ openSource
→ ImageDescriptor
→ oriented PixelSize
→ admission
→ ImageIO decode / thumbnail
→ PlatformImage
→ ImageContainer
```

内置实现直接消费 Request 中已经规范化的 `pixelTarget`。没有 pixel target 时保持源像素；无论是否存在 pixel target，最终 PlatformImage 都使用显式 displayScale。Core `ImageRequest(url:)` convenience 为这条原图路径显式提供 `@1x`，不是 Decoder 自己猜测屏幕环境。

静态图和 GIF 帧共享无状态 ImageIO primitive，依次完成 orientation、aspect-fit downsample、像素准入和结果上界校验。Pixel target 是最大边界而非精确尺寸，安全的 undersize 输出合法；Raster 默认不放大。

`ImageDecoderConfiguration.maximumOutputPixelCount` 在像素创建前后都执行。`maximumAnimationFrameCount` 必须为正数，默认 `4_096`；Decoder 在获得 source frame count 后、分配 durations 等 O(frameCount) metadata 容器或开始逐帧扫描前拒绝超限动画，并在遍历每一帧前检查 Task cancellation。

Frame-count policy 只约束 Iris 自有的 O(frameCount) metadata 分配与查询，不声称能够中断同步的 `CGImageSourceGetCount`。像素上限仍只约束单个输出画布；两项 policy 都不代表动画全部帧、并发 Decode 或 HDR 精确 byte cost 的总内存预算。

## ImageContainer 与动画

```text
ImageContainer
├── image: PlatformImage
└── animation
    ├── poster
    └── animated(source)
```

`image` 始终可立即展示。`.animated` 表示还存在格式无关的 Animation Source，不表示正在播放。

默认 GIF Source 保存 encoded Data、Descriptor、pixel target 与 displayScale。每个消费者建立自己的 `AnimationFrameReader` Actor 和 `CGImageSource`；Poster 与所有 Frame 使用相同 pixel target、准入和 scale。Decoder 负责格式特有的 metadata 提取与 frame-count admission；`IrisPresentation` 只负责通用加载与静态展示，选择 `IrisAnimation` 时才由后者消费已准入的时间线 metadata，并负责播放器、暂停恢复和 UI 播放生命周期。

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
- GIF 循环、Session 隔离、重复取帧和帧 detach；
- 动画 frame-count 上下界、超限时不分配逐帧 metadata，以及 metadata 遍历期间取消；
- Consumer 独立取消及最后 Consumer 取消。

## 后续

- SVG 等额外格式 Decoder 只在未来出现真实 Consumer 后重新评估；V1 不实现格式插件或注册表；
- APNG、WebP、HEICS 动画 Source；

Decoding 不负责播放 UI；播放器、时钟与平台播放生命周期由可选的 `IrisAnimation` 实现。`IrisPresentation` 保持通用加载、Renderer 接口与静态默认展示。Processor 在解码后由 Pipeline 执行，详见[加工合同](../Architecture/Processing.md)。Decoding 不负责 Retry、Processor、渐进式公开 API、视频或通用 Event 流。
