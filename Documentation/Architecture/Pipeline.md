# Image Pipeline 技术架构

> 状态：Cache-first Pipeline、有序 Processor、批次预取与原图 `@1x` convenience 已落地。

相关文档：[总体架构](../../ARCHITECTURE.md) · [Network 技术架构](Network.md) · [Caching 技术架构](Caching.md) · [Decoding 实施方案](../Implementation/Decoding.md) · [Presentation / Animation 实施方案](../Implementation/Presentation.md) · [KeyedTaskCoalescer 实施方案](../Implementation/KeyedTaskCoalescer.md)

`ImagePipeline` 位于无 UI 的 `Iris` target。`IrisCache` 与 `IrisPresentation` 都单向依赖 `Iris`，彼此不依赖：前者构造可注入的 Cache facade，后者消费配置完成的 Pipeline 并提供通用静态展示。可选的 `IrisAnimation` 同时依赖 `Iris` 与 `IrisPresentation`，只在结果交付后接管动画播放，不参与 Pipeline Work。

## 公共入口

```swift
public struct ImageRequest: Hashable, Sendable {
    public let url: URL
    public let pixelTarget: PixelSize?
    public let displayScale: CGFloat
    public let processors: [ImageProcessor]

    public init(url: URL, processors: [ImageProcessor] = [])

    public init(
        url: URL,
        pixelTarget: PixelSize? = nil,
        displayScale: CGFloat,
        processors: [ImageProcessor] = []
    ) throws(ImageRequestError)
}

public final class ImagePipeline: Sendable {
    public init(
        networkClient: any NetworkClient,
        decoders: [any ImageDecoding] = [ImageDecoder()],
        imageCache: ImageCache? = nil,
        dataCache: ImageDataCache? = nil,
        onDataCacheFailure: (@Sendable (ImageDataCacheFailure) -> Void)? = nil
    )

    public func image(for request: ImageRequest) async throws -> ImageContainer
}
```

`ImageRequest` 只描述调用方想要的结果：

- `url` 是已经解析完成的最终资源 URL；
- `pixelTarget` 是可选的正整数最大像素边界，不是精确输出尺寸；输出可以更小，但不能超过任一边；内置 Raster Decoder 保持宽高比且不放大，Vector Decoder 可以在边界内按目标栅格化；
- `displayScale` 是已经解析完成的具体倍率，即使 pixel target 为空也保留；
- `processors` 是有序静态图片加工数组，默认空；其稳定身份参与请求判等、最终缓存与完整 Load 合并。`pixelTarget` 约束解码阶段，后续变换的几何和倍率由 Processor 负责；
- `ImageRequest(url:)` 是无环境的确定性 convenience：保持原始像素并使用 `@1x` representation；它不代表自动选择当前屏幕倍率；
- 直接调用 Core 时，调用方提供最终 pixel target，不把 point-size 意图交给 Decoder；
- 非法 PixelSize 在 PixelSize 构造时拒绝，非法 scale 在 Request 构造时拒绝；
- Request 不携带 Decoder、Recipe、Work Identity、Cache Key 或 UI 状态。

SwiftUI/UIKit URL convenience 保存 URL 与 point target 意图，并在具体展示环境可用时从当前 Environment/Trait 取得 displayScale，逐边 `ceil(target × displayScale)` 得到一次规范化的 pixel target，再构造显式 Request。Environment/Trait 的 scale 改变会产生新的 pixel target、display scale 与 Presentation Load identity。Core 不读取全局屏幕倍率，也不提供 `.automatic`；UI 路径不会借用 `ImageRequest(url:)` 的 `@1x` fallback。

## 所有权

```text
ImagePipeline
├── NetworkClient
├── immutable ordered [any ImageDecoding]
├── ImageCache?
├── ImageDataCache?
├── KeyedTaskCoalescer<CachedImageLoadWorkIdentity, CacheLookup<ImageContainer>>
├── KeyedTaskCoalescer<NetworkImageLoadWorkIdentity, ImageContainer>
├── NetworkImageResources[NetworkRequest.Identity]
│   ├── download → EncodedImageData
│   └── active decodes[DecodeGeometry]
└── KeyedTaskCoalescer<ProcessWorkIdentity, ImageContainer>
```

每个 Pipeline 持有三个 KeyedTaskCoalescer，分别协调 Cache-only Load、Network-capable Load 和 Process。NetworkImageResources 在同一次 actor 登记中选择网络资源并加入对应尺寸的解码。

`ImageCache` 与 `ImageDataCache` 是 `Iris` 拥有的、可选且配置完成的 `final class` facade。Pipeline 只依赖它们的 request-facing 语义与 package-only access snapshot；Key Provider、Store 合同、configured endpoint construction、状态、算法和 I/O 属于 `IrisCache`。Pipeline 不导入 `IrisCache`，也不拆解 Store 层级或热改 Cache 配置。

一个 Image Cache endpoint 与其 backing logical keyspace 是一个 final-result compatibility domain。相同 Image Key 必须在 Decoder、配置、有序 Processor 以及 Client / 账号 / 资源 scope 上都代表可互换的最终图片。Pipeline 在 Client 准备 Token、Header 或认证上下文之前查询 Image Cache；若同一 URL 在不同 scope 下可能产生不同最终图片，组合者必须使用稳定 scope-namespaced Resource Key 或独立物理 Store/keyspace。不同 endpoint 本身只隔离 Work Identity，不能隔离共享 Store 中的相同物理 Key；共享 configured Store 的 Pipeline 也共享 `removeAll` 的 bulk-clear domain。

一个 Data Cache endpoint 与其 backing logical keyspace 是一个 encoded-resource compatibility domain。Pipeline 在调用 Client 准备 Token、Header 或认证上下文之前查询它；共享 endpoint 或物理 keyspace 即表示相同 Data Key 对相关 Client 与账号 scope 都能安全复用。若同一 URL 可能因 scope 不同而返回不同 bytes，组合者必须使用稳定 namespaced Data Key 或不同 Store。

Decoder 数组是完整配置：传入自定义数组时不隐式追加默认 Decoder；数组顺序就是 fallback 顺序；实例在 Pipeline 生命周期内不可热换，并可能被并发调用。

没有 Network Stage、Decoding Stage 或公开 Recipe。Pipeline 的私有方法直接编排当前短链路；只有真实独立生命周期或不变量出现时才拆新组件。

## 流程

```text
image(for: ImageRequest)
→ cancellation check
→ resolve immutable Image Cache access if configured
→ Image Cache fast lookup
  → hit: rebuild .poster ImageContainer
  → miss: resolve immutable Data Cache access once, when configured
    → Cached Image Load Coalescer
    → Image Cache recheck
    → Data Store lookup
    → hit: decode this read → Process if requested
    → miss: finish Cache-only Work
→ per-Consumer client.request(for: url)
→ Network-capable Image Load Coalescer
  → Image Cache recheck
  → register resource + requested decode geometry
  → await shared bytes → ordered Decoder fallback
  → Data Cache insert, when configured
  → Process Coalescer, when processors are present
  → poster: Image Cache insert / animated: skip Image Cache
→ ImageContainer
```

每个公开 Load 最多让 Image Key Provider 在 fast lookup 前生成一次 Key；只有 Image miss 后才让 Data Key Provider 最多生成一次 Key。两类 access snapshot 各自在后续 Work 内重查、读写和 Work Identity 中复用。Cache-only 命中发生在 Client preparation 之前；Data miss 后共享的 Cache-only Work 先结束，每个 Consumer 再独立准备 Network Request，只有 Client 生成的 Network Identity 能重新授权网络合并。

Image Cache miss 后，`image(for:)` 将本次加载的两份可选缓存访问对象组成 `LoadCache` 快照，显式传给 Cache-only 和回源路径。两条路径用它构造完整加载的合并身份，并在共享操作内重查和写回同一组缓存。嵌套调用各自解析快照。Network、Decode 和 Process 可以由写入不同缓存目标的加载共享。

一次物理 Network Work 只创建一个 `EncodedDataWorkIdentity`，并把 Data 与 token 作为同一终值交给全部 Consumer。Data Store 的每次独立读取在命中后创建新 token；持久 Cache Key 本身不能伪造 encoded snapshot 相等。

每个尺寸独立等待下载。该尺寸的最后一个调用者取消时，它可以立即退出等待并释放解码闭包，其他尺寸继续使用同一次下载。每个尺寸的解码完成即摘表。只要还有解码需求，活跃资源就保留本次下载的输入。最后一个需求退出时摘除资源并取消仍在进行的下载。下载失败时先摘除本代，再交付错误。写盘和 Processor 在资源之外执行。

Processor 失败时，已经写入的有效 encoded Data 保留，Image Cache 不准入，加载失败；取消不包装为 processing 错误。非空加工链明确拒绝动画输入与系统可识别的动画输出，空链保持原动画合同。详见[加工合同](Processing.md)。

Image Store 命中只能重建 `.poster`。Network 或 Data Store 来源解码为 `.animated` 时仍可以写入 encoded Data Cache，但整个结果跳过 Image Cache，不把 `container.image` 冒充为完整动画终态。Image Cache endpoint 同时拒绝系统能够识别的动态 Platform Image，Store conformer 则负责 opaque 自定义表示的 static-only 合同。

## 合并语义

- Cached Image Load 根据 Data Cache access、可选 Image Cache access、pixel target、display scale 与有序 Processor identities 合并完整 Cache-only read → Decode → Process；
- Network-capable Image Load 根据 Client 的 `NetworkRequest.Identity`、可选 Cache access、pixel target、display scale 与有序 Processor identities 合并回源链路；
- Network 只根据 `NetworkRequest.Identity` 合并；pixel target 与 displayScale 不参与网络身份；
- 网络资源内的 Decode 按 pixel target 与 displayScale 合并。磁盘命中由完整 Cache-only Load 执行解码。
- Process 根据 Decode Work Identity 与有序 Processor identities 合并整条加工链，不共享部分前缀；
- Cache Key 只定位持久/驻留值，Cache access identity 只限制完整 Load 合并；两者都不能单独授权 Network 或 Decode 合并；
- 同一 URL 的不同 pixel target/scale 可以共享网络 Data，但必须独立 Decode；
- 相同像素边界但不同 displayScale 仍可能产生不同逻辑图片，不能合并；
- Decoder 配置不进入每个 Decode Key，因为资源表属于单个 Pipeline，且配置不可变；
- Client preparation 发生在 Cache-only miss 之后、Network-capable Work 合并之前；只有取得安全 Network Identity 后才能判断回源等价；
- 未配置 Cache 时不创建空 Cache access 或 Cached Image Load，Network-capable Identity 自然退化为 Network Identity + pixel target + display scale + Processor identities；
- Work 完成即移除 Execution，顺序调用会重新执行，Pipeline 不把 KeyedTaskCoalescer 当缓存。

## Priority 与取消

`prefetch(_:maxConcurrentRequestCount:)` 通过有限并发的结构化批次调用同一个 `image(for:)`。它复用所有 Cache/KeyedTaskCoalescer 合同，取消只退出本批 Consumer；批次上限不限制其他 Pipeline 请求。详见[预取合同](Prefetching.md)。

首版不在 Request 中加入 priority。新 Execution 读取创建它的 Swift Task priority；运行中的动态提升尚未承诺。

公开 Consumer 通过 run 独立等待当前外层 Load Work。最后一个 Consumer 离开时，外层 Work 取消当前 Data Store、Network、Decode 或 Process 等待；只有相应内层 Work 也没有其他 Consumer 时，底层 Task 才取消。同步 Image Store、ImageIO 和自定义像素工作只能在调用/阶段边界协作式观察取消。

## 非目标

- `v0.1.0-beta.2` 不提供 Progress、Profiler 或公开 ImageTask；
- Retry、Attempt、POST convenience；
- SwiftUI/UIKit 展示与动画播放器；
- 全局单例、热插拔配置或 Registry；
- `Iris` Core target 内建具体 Store 算法、文件布局与多层组合；默认实现属于 `IrisCache`；
- 高层 `ImageCache` protocol、独立 Data Read Coalescer 或空 Cache Stage；
- 为未来阶段预留空协议、Stage、万能 Context 或 Event。

## 验证

- Image Cache fast hit 不访问 Data Store、Client 或 Decoder，并重建 `.poster`；
- 相同 Cache-only Identity 共享 Data read → Decode，不同 pixel target 或 display scale 安全分流；
- Data miss 后每个 Consumer 独立准备 Client Request，相同 Network-capable Identity 再合并回源链路；
- 相同 Network Identity、不同 pixelTarget/displayScale 的 Network 共享、Decode 分流与取消隔离；
- Data lookup/insert 的普通错误报告后降级：读取失败回源，写入失败仍交付已解码结果；取消不降级，Network decode 失败不回写；
- `.poster` 写 Image Cache，`.animated` 只允许写 encoded Data Cache；
- URL-only Core convenience 保持原始像素并生成 `@1x` PlatformImage；
- pixelTarget nil 时 Poster 与动画帧的显式 displayScale；
- UI 环境 scale 改变时重新解析 Request，并以新的 pixel target 与 display scale 发起 Load；
- ordered fallback、claimed failure 和 unsupported format；
- Cached Load、Network-capable Load、Network 与 Decode 的单 Consumer/最后 Consumer 取消；
- KeyedTaskCoalescer、Store 合同、默认 Client 与 ImageIO 原有单元测试。
