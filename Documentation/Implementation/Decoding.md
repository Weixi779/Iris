# Decoding 实施方案

> 状态：实施中。Network → Decode 主链、ordered Decoder、Work 合并、ImageIO 静态解码与 GIF 动画已经落地；SVG 与公开 Pipeline 尚未完成。

相关文档：[当前架构方向](../../ARCHITECTURE.md) · [Work Pool 实施方案](WorkPool.md) · [Network 技术架构](../Architecture/Network.md)

## 边界

Decoding 只负责把完整 encoded `Data` 转换成 `ImageContainer`：

```text
EncodedImageData
+ ImageDecodeRecipe
        ↓
DecodeWorkIdentity
        ↓
Decode WorkPool
        ↓
Data async throws → ImageContainer
```

它不解释 URL、HTTP Response、缓存来源、Retry、UI transition 或播放生命周期。

## 公共模型

### ImageDecoding

`ImageDecoding` 是一个公开的格式插件：

```swift
public protocol ImageDecoding: Sendable {
    func decode(
        _ data: Data,
        size: ImageDecodingSize?
    ) async throws -> ImageContainer?
}
```

返回语义固定为：

- `nil`：明确不支持当前 Data，继续下一个 Decoder；
- `ImageContainer`：完成解码，停止；
- `throw`：已经认领格式，但数据损坏、资源超限或解码失败，停止且不 fallback。

输入是完整 Data，因此首版没有 `needMoreData`、partial preview 或 Decoder Session。

### ImageDecodeRecipe

Recipe 是一次完整、配置完成的 `Data -> ImageContainer` 操作：

```swift
public struct ImageDecodeRecipe: Sendable {
    public let identity: ImageDecodeRecipeIdentity

    private let operation: @Sendable (Data) async throws -> ImageContainer
}
```

Recipe initializer 接收 Size 和有序 Decoder 数组：

```swift
ImageDecodeRecipe(
    identity: identity,
    size: size,
    decoders: [
        SVGDecoder(),
        WebPDecoder(),
        ImageDecoder(),
    ]
)
```

Recipe 会把 Size 与数组捕获进私有冷执行 operation；建立后只公开 Identity，不泄漏内部编排。专用 Decoder 可以排在 `ImageDecoder` 前覆盖系统行为。所有 Decoder 都返回 `nil` 时，Recipe 抛出 `.unsupportedFormat`。

Iris 不提供全局 Registry、运行时热插拔或 `[String: Any]` Options。需要增加格式时，组合者建立另一份有序 Recipe。

### ImageDecodingSize

Size 是 Decoder 之间唯一共享的逐请求输出边界。第三方格式的专用参数由配置完成的 Decoder 值以强类型持有；Iris 不提供 Options 字典、Context existential 或运行时参数路由。任何影响输出的 Size 与 Decoder 配置仍必须进入 Recipe Identity。

Size 是最大输出边界，不是精确尺寸：

- `nil` 表示按原始尺寸解码；
- size 使用 point，scale 解析为最大像素边界；
- Raster 默认只缩小、不放大；
- Vector 可以按 Size 栅格化；
- ImageIO 合法产生的安全 undersize 输出必须接受；
- poster 与动画帧共享同一 Size。

格式、原始尺寸、orientation、帧数等由 Decoder 从 Data 探测，不进入 Size。priority、缓存、UI 和播放状态也不进入 Decoder 调用合同。

## Identity 与工作合并

Network 或二级缓存先交付：

```swift
struct EncodedImageData: Sendable {
    let data: Data
    let workIdentity: EncodedDataWorkIdentity
}
```

`EncodedDataWorkIdentity` 是不可持久化的 encoded snapshot 证明，不由 URL、缓存 Key、Data 哈希或 Swift `hashValue` 推导。

Decode Work Key 只有两个组成部分：

```text
DecodeWorkIdentity
= EncodedDataWorkIdentity
+ ImageDecodeRecipeIdentity
```

`ImageDecodeRecipeIdentity` 是类型擦除的 `Hashable & Sendable` 值，也提供 `.unique()`：

- 相同 encoded snapshot 与相同 Recipe Identity 合并；
- 任一 Identity 不同则独立执行；
- Recipe Identity 必须表达 Size、Decoder 顺序和所有影响输出的配置；
- Iris 不检查两个 Recipe 的内部配置是否真的等价，也不从 Decoder 数组猜测 Identity；
- 无法稳定描述结果语义时，每次使用 `.unique()`；
- 它只服务进程内工作合并，不是最终图片缓存 Key。

这与 Network 的责任模型一致：完整组合者拥有 Identity 的正确性。

## 默认 ImageDecoder

`ImageDecoder` 是内置的 ImageIO 插件，覆盖 Package 声明的 Apple 平台。它通过一次性的 `openSource(from:)` 建立并验证 `CGImageSource`，同时产出不可变的 `ImageDescriptor`；`ImageFormatProbe` 负责判断系统是否可能接管该格式及动画类别。

静态结果由 `ImageDecoder` 完整编排。动画 Source 为每个消费者创建独立的 `AnimationFrameReader` Actor，由它持有逐帧读取所需的 `CGImageSource` 生命周期。两条路径调用同一组无状态 ImageIO primitive 完成 downsample、orientation 归一化、像素准入和输出校验；Iris 不为这些一次性动作建立 Raster、Reader 或 Plan 实例。

解码结果遵循：

- 无法建立 source 且没有已知系统格式签名时返回 `nil`；
- 已知签名但 source/status 无效时抛 `.corruptedData`；
- 一旦 ImageIO 认领格式，后续 metadata、像素或动画 Source 失败都必须抛错；
- Size 存在时直接使用 ImageIO thumbnail/downsample API；
- orientation 在构建 PlatformImage 前应用；
- 单帧结果返回 `.poster`；
- 多帧 GIF 返回 `.animated`；
- APNG、WebP、HEICS、AVIF sequence（AVIS）多帧支持未落地时明确抛出 `.animatedImageSupportUnavailable`，不静默退化为 poster。

### 像素准入

`ImageDecoderConfiguration` 持有配置完成的单输出画布像素上限：

```swift
public struct ImageDecoderConfiguration: Hashable, Sendable {
    public let maximumOutputPixelCount: UInt64
}
```

默认值当前为 `4096 × 4096` pixels。这项配置由静态路径与动画 Frame Reader 共同执行，检查顺序：

1. 从 metadata 得到源尺寸和 orientation；
2. 结合 Size 计算输出上界；
3. 在创建 CGImage 或像素 buffer 前检查 pixel count；
4. 解码后再次检查实际像素、ImageIO scalar 上界和 Size 逐轴上界。

安全的 undersize 输出合法。大图带安全 Size 时可以直接 downsample 后通过。该策略不宣称已经解决总帧数、全部动画帧成本、并发 Decode 总预算或 HDR 精确 byte cost。

## ImageContainer 与动画

```swift
public struct ImageContainer: @unchecked Sendable {
    public let image: PlatformImage
    public let animation: ImageAnimation
}

public enum ImageAnimation: Sendable {
    case poster
    case animated(AnyImageAnimationSource)
}
```

`image` 始终可立即展示；`.animated` 表示同时存在格式无关的动画 Source，不表示正在播放。

- Container 不持有 Request、Timer、播放器、View 或播放进度；
- 每个播放器从 Source 建立独立 Actor Session；
- 默认 ImageIO Source 创建私有 `AnimationFrameReader`，串行持有 source 并按需解码帧；
- GIF 不使用一次性装入全部帧的 `UIImage.animatedImage`；
- poster 和每一帧都执行 Size 与 pixel admission；
- 播放时钟、暂停恢复、帧预取与 UI 生命周期属于后续展示层。

## 并发与取消

- Recipe 与 Decoder 都是 Sendable，配置完成后不热改；
- Decoder 实例可能被并发调用，一次工作的可变状态必须局部创建；
- WorkPool Actor 只协调 Entry、Consumer、取消和终值，不执行像素重工作；
- 相同 Decode Work Identity 只运行一次，并向多个 Consumer 分发同一个 Container；
- 单个 Consumer 取消不影响其他 Consumer；
- 最后一个 Consumer 离开时取消底层 Decode Task；
- 同步 ImageIO/CG 调用无法保证立即响应取消，因此在昂贵阶段边界检查 Task cancellation。

## 当前验证

当前测试覆盖：

- ordered fallback、claimed failure 与 unsupported-format；
- 自定义 QOI Decoder 在 `ImageDecoder` 前接管格式；
- Recipe Identity 的类型、值与 `.unique()` 语义；
- encoded snapshot 与 Recipe Identity 的严格 Work 合并；
- Consumer 独立取消和最后 Consumer 取消；
- ImageIO 原尺寸、Size downsample、orientation 与像素准入；
- GIF poster、帧、循环次数、Session 隔离和帧缓存释放；
- Network Data 到目标尺寸 ImageContainer 的端到端路径。

## 后续

- 迁移 SVG Decoder 并完成 SwiftDraw 多平台 delivery gate；
- 落地公开 ImagePipeline / Facade；
- 接入二级 Data Store；
- 再根据真实 UI 消费者决定 Progress；
- APNG、WebP、HEICS 动画 Source；
- 最终 Image Cache Identity 与 Processor 语义。

首版仍不做 Retry、Processor、渐进式公开 API、视频、播放 UI 或通用 Event 流。
