# Decoding 实施方案

> 状态：ImageIO 静态解码、GIF 动画与 Pipeline 编排已经落地；SVG 尚待迁移。

相关文档：[总体架构](../../ARCHITECTURE.md) · [Pipeline 技术架构](../Architecture/Pipeline.md) · [Caching 技术架构](../Architecture/Caching.md) · [Work Pool 实施方案](WorkPool.md)

## 边界

Decoding 的公开扩展只负责：

```text
Data + target? + displayScale
→ ImageContainer
```

它不认识 URL、Response、缓存来源、Retry、UI 或播放时钟。

## ImageDecoding

```swift
public protocol ImageDecoding: Sendable {
    func decode(
        _ data: Data,
        target: CGSize?,
        displayScale: CGFloat
    ) async throws -> ImageContainer?
}
```

- `nil`：当前 Decoder 不识别 Data，继续 fallback；
- Container：完成解码；
- `throw`：已经认领格式但失败，终止 fallback。

`target` 是可选的最大 point-size 边界。`nil` 只表示不按展示尺寸降采样。`displayScale` 始终存在，并同时约束 Poster 和延迟动画帧的 PlatformImage representation。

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

Pipeline 使用独立 Decode Work Pool：

```text
DecodeWorkIdentity
= EncodedDataWorkIdentity
+ target
+ displayScale
```

- encoded identity 是一次不可持久化的 bytes snapshot 证明；
- URL、Data Cache Key 或 Data 哈希不能替代它；
- target 与 displayScale 均参与严格相等性，`nil target @2x` 与 `nil target @3x` 不合并；
- Decoder 链不重复进入 Key，因为每个 Pipeline 拥有独立 Pool，且链在初始化后不变；
- Work Identity 不是最终 Image Cache Key；跨 Pipeline 的最终结果兼容性由 Image Cache endpoint 与 backing logical keyspace 边界承担。

公开 Load 先完成 Image Cache fast lookup；存在 Data Cache 时，`CachedImageLoadWorkIdentity` 合并 Cache-only read → Decode。完整 Cache-only miss 后，每个 Consumer 独立准备 Provider Request，再由 `NetworkImageLoadWorkIdentity` 合并回源、Decode 与回写；不同 geometry 仍能在内部共享 Network Work。`EncodedImageData` 只保存 Data 与 snapshot identity，不附着完成结果或临时图片缓存。

Network 与 Data Cache 在 Decode WorkPool 汇流：一次共享 Network Work 只创建一个 snapshot identity；Data Store 的每次独立命中创建新的 identity，而同一 Cache-only Work 的 Consumer 共享它。Decode WorkPool 自身仍只保存进行中的 Entry。

## 默认 ImageDecoder

`ImageDecoder` 使用 ImageIO：

```text
Data
→ openSource
→ ImageDescriptor
→ orientation-aware pixel geometry
→ admission
→ ImageIO decode / thumbnail
→ PlatformImage
→ ImageContainer
```

内置实现把 `target × displayScale` 向上取整为 internal `ResolvedPixelTarget`。没有 target 时保持源像素；无论是否存在 target，最终 PlatformImage 都使用显式 displayScale。

静态图和 GIF 帧共享无状态 ImageIO primitive，依次完成 orientation、aspect-fit downsample、像素准入和结果上界校验。Target 是最大边界而非精确尺寸，安全的 undersize 输出合法；Raster 默认不放大。

`ImageDecoderConfiguration.maximumOutputPixelCount` 在像素创建前后都执行。当前策略只约束单个输出画布，不声称覆盖动画总帧成本、并发 Decode 总预算或 HDR 精确 byte cost。

## ImageContainer 与动画

```text
ImageContainer
├── image: PlatformImage
└── animation
    ├── poster
    └── animated(source)
```

`image` 始终可立即展示。`.animated` 表示还存在格式无关的 Animation Source，不表示正在播放。

默认 GIF Source 保存 encoded Data、Descriptor、resolved pixel target 与 displayScale。每个消费者建立自己的 `AnimationFrameReader` Actor 和 `CGImageSource`；Poster 与所有 Frame 使用相同几何、准入和 scale。播放器、Timeline、暂停恢复和 UI 生命周期属于后续展示扩展。

## 并发与取消

- WorkPool Actor 只协调 Entry、Consumer、取消和终值，不执行像素工作；
- 相同 Decode Work 只执行一次；Consumer 独立取消；最后一个 Consumer 离开时取消底层 Decode Task；
- Decoder 在每个昂贵阶段边界检查 Task cancellation；同步 ImageIO 调用不承诺瞬时停止；
- Network 或 Data Store 交付后、Decode subscribe 前再次检查取消，避免已取消 Consumer 启动下一阶段；Store 忽略取消并返回时，阶段间检查仍会阻止 Decode 或后续写入。

## 当前验证

- ordered fallback、claimed failure 与 unsupported format；
- 相同 Cache-only Load 共享 Data read → Decode，不同 geometry 安全分流；
- Data miss 后相同 Network-capable Load 合并回源，不同 target 或 scale 分流并共享 Network；
- Data lookup/insert 错误透传，取消后的 Data 返回不启动 Decode 或后续写入；
- target nil 时静态图、GIF Poster 与 Frame 保留 displayScale；
- ImageIO 原尺寸、target downsample、orientation、undersize 与像素准入；
- GIF 循环、Session 隔离、重复取帧和帧 detach；
- Consumer 独立取消及最后 Consumer 取消。

## 后续

- 迁移 SVG Decoder 并完成多平台依赖门禁；
- APNG、WebP、HEICS 动画 Source；
- 定义 Processor identity 与最终图片身份的具体表达。

首版仍不做 Retry、Processor、渐进式公开 API、视频、播放 UI 或通用 Event 流。
