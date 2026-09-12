# Iris 当前架构方向

> 本文记录项目早期已经讨论形成的方向共识，用于防止后续遗忘或偏航。它不是实施方案；类型命名、协议签名、线程模型和具体算法仍可在实现阶段调整。
>
> 发布边界：`v0.1.0-beta.1` 不提供统一 Profiler/Event、内建 metrics 或 logging 集成；下文相关内容只冻结未来的所有权与非侵入边界，不构成本次发布门禁。

## 项目定位

Iris 希望成为一个面向 Swift 6.2 及以后版本的现代网络图片库。

- 使用 async/await、结构化并发和 Sendable 作为主要并发模型。
- 默认实现应当稳定、可靠，同时允许关键能力被替换。
- 不使用一个全局单例和一份可热插拔 Config 贯穿所有行为。Pipeline 应配置完成后通过依赖注入传递；开箱即用的共享实例只能是便利能力。
- `ImageContainer` 对动画语义具有一等表达能力；播放则是可选的展示扩展，而不是 Core 的默认行为。
- 支持 SwiftUI，并提供必要的 UIKit 能力。
- 明确不支持视频。

## Target 边界

Iris 按运行职责拆成四个产品 SwiftPM target；这不是源码目录的机械映射：

```mermaid
flowchart BT
    Cache["IrisCache"] --> Core["Iris"]
    Presentation["IrisPresentation"] --> Core
    Animation["IrisAnimation"] --> Core
    Animation --> Presentation
```

- `Iris` 是无 UI 的图片引擎与产品语言：共享的 Request、PixelSize、Container、Platform Image 与 `ImageAnimation` / Source / Session 合同集中在 Core；Network、ImageIO 静态/GIF Decoding、Pipeline 与 WorkPool 围绕这套语言工作。它同时拥有 `ImageCache` / `ImageDataCache` facade、package-only Cache port/access identity，以及静态图片准入。
- `IrisCache` 依赖 `Iris`：拥有 Cache Key/Store 公共合同与配置完成 endpoint 的构造，并通过 `DefaultImageCaches` 提供自有 LRU Memory/Disk Store、基本预算、过期配置和缓存管理。
- `IrisPresentation` 依赖 `Iris`：拥有 URL/point-target 解析、加载替换与取消、静态默认展示，以及 UIKit/SwiftUI 共用的 Renderer 接口和 Host。
- `IrisAnimation` 依赖 `Iris` 与 `IrisPresentation`：实现 Timeline、Player、animated UIKit/SwiftUI Renderer，以及每个展示 Consumer 的播放、平台时钟和 active 生命周期。

`IrisCache` 与 `IrisPresentation` 彼此不依赖；`IrisAnimation` 只在选择动画 Renderer 时叠加到 `IrisPresentation` 之上。应用或上层组合入口先用 `IrisCache` 构造 Cache facade 并注入 `ImagePipeline`，再把配置完成的 Pipeline 交给 `IrisPresentation`；需要播放时额外导入 `IrisAnimation` 并选择 animated Renderer。当前不建立只装类型的 `IrisDomain` target；图片与动画 Source/Session 领域语言直接属于 `Iris`。

测试按产品 target 拆为 `IrisTests`、`IrisCacheTests`、`IrisPresentationTests` 与 `IrisAnimationTests`。`IrisTestSupport` 只承载跨测试 target 共享的 gate、图片 fixture 等辅助代码，不是产品 target，也不定义产品所有权。

## 总体流程

当前对加载主流程的理解是：

```text
ImageRequest
    ↓
Cache Lookup
    ↓ miss
Network Fetch
    ↓
Decode
    ↓
Process
    ↓
Cache Store / Result Delivery
```

流程中的每一个节点不必对应一个公开类型或插件。只有存在真实替换需求的能力才提供公开插槽。

Pipeline 负责把这些阶段组成一个闭环，并拥有：

- 缓存命中与未命中的控制流；
- 相同工作的合并与结果分发；
- Consumer 的加入、移除、取消和优先级变化；
- 各阶段 Task Pool 与资源调度；
- 未来阶段级观测和性能分析的关联边界；`v0.1.0-beta.1` 尚未实现该能力。

运行时保持 cache-first：同步 Image Cache 先查，之后由 Cached Image Load Work 合并 Data Store read → Decode；只有完整 Cache-only miss 才让每个 Consumer 准备 Provider Request，再由 Network-capable Image Load Work 编排 Network、Decode 与回写。未配置某类 Cache 时直接退化对应路径，不创建空 Stage 或空 Work。

## 存储与缓存

缓存是 Iris 的核心设计点，而不是某个具体 LRU 容器的包装。Iris 以缓存处在 Pipeline 中的位置和承载的值区分一级、二级缓存，而不以“内存”“磁盘”等物理介质命名能力。

- 一级图片缓存与二级数据缓存具有不同的成本、并发模型与生命周期，不要求用一套对称接口强行统一。
- 对外边界首先保证可替换；未来引入观测时，不应要求具体实现绑死 Pipeline。
- `IrisCache` 中的 `ImageStoring<Key>` 与 `ImageDataStoring<Key>` 是已知完整 Key 后的 keyed mechanism：前者同步保存确定的静态 `PlatformImage`，后者异步读写 encoded `Data`。Store 拥有状态、并发安全、准入、淘汰、过期与 I/O；未来的细粒度观测也归属于 Store，但 Store 不认识 `ImageRequest`。
- `Iris` 中的 `ImageCache` 与 `ImageDataCache` 是 request-facing `final class` facade。`IrisCache` 提供 Key Provider、Store 合同与 configured endpoint construction，通过 `Iris` 的 package-only port 将实现绑定为一个 scope；Pipeline 只持有配置完成的 facade。首版不再提供一个可替换整套 endpoint 语义的高层 Cache protocol。
- 一个 `ImageCache` endpoint 与其 backing Store 的逻辑 keyspace 共同构成 final-result compatibility domain。相同 Image Key 必须在 Decoder 链、解码配置、有序 Processor 语义以及 Provider / 账号 / 资源 scope 上都代表可互换的最终图片。Pipeline 会在 Provider 准备 Token、Header 和认证上下文之前查询 Image Cache，因此 Network Request Identity 不能补救错误的图片 keyspace。若同一 URL 在不同 scope 下可能产生不同最终图片，必须使用带稳定 scope namespace 的 Resource Key 或独立物理 Store/keyspace；仅创建不同 endpoint 只隔离进程内 Work，不能阻止共享 Store 上的物理 Key 冲突。
- 一个 `ImageDataCache` endpoint 与其 backing Store 的逻辑 keyspace 共同构成 encoded-resource compatibility domain。Pipeline 会在 Provider 准备 Token、Header 和认证上下文之前查询 Data Cache；共享 endpoint 或物理 keyspace 表示相同 Data Key 对相关 Provider 与账号 scope 都代表可互换的 encoded bytes。不兼容的 scope 必须使用稳定 namespaced Data Key 或不同 Store，独立 endpoint scope 同样不能隔离相同物理 Key。
- 两类 Cache endpoint 的 Resource Key namespace 都只隔离 keyed access；共享同一 configured Store 同时表示共享 `removeAll` 的 bulk-clear domain。需要独立清空时必须使用不同 Store，或由具体 Store 自己拥有 namespace/物理目录及其清理范围。
- 两类缓存都保留可定制的 Key，但 Value 由 Iris 固定：一级图片缓存固定为最终可展示的 `PlatformImage`，二级数据缓存固定为原始 encoded `Data`。用户不能将 Value 替换为 `ImageContainer` 或其他业务模型。
- “一级”和“二级”只表示 Pipeline 的访问语义。具体实现可以使用进程内存、文件、SQLite、远端存储或组合方案；只要满足对应协议，Iris 不关心其物理介质。
- HTTP Cache 不作为 Iris 移动端缓存体系的默认核心；必要时可以由具体网络实现使用。
- 淘汰、准入与过期策略属于具体存储算法。通用 Store 协议不强制 TTL、TTI 或 LRU，因为某些算法本身已经共同决定准入和淘汰。
- 容量预算应交给具体实现长期运行，而不是先提供巨大空间，再依赖通用过期规则补救。
- encoded data 与 decoded/processed image 是不同成本的对象，应允许采用不同的存储和 Key 语义。
- `ImageContainer` 是 Pipeline 的运行时交付模型，不是缓存模型。Pipeline 根据最终结果决定是否写入存储，但不把动画、Consumer 或播放状态下沉给存储。
- 最终 `ImageAnimation` 为 `poster` 时，Pipeline 可以将 `container.image` 写入一级图片缓存；为 `animated` 时，整个结果跳过一级图片缓存，包括其中的 `image`。
- `ImageStoring` 的 Value 合同只允许静态图片。`ImageCache` 在 endpoint 边界拒绝系统平台能够识别的动态图写入，并把动态读取视为 miss；无法通用探测的自定义 `PlatformImage` 子类或 opaque representation 仍由 Store conformer 保证静态语义。
- 一级图片缓存命中只可能代表确定的静态最终结果，因此 Pipeline 可以安全地将其重建为 `ImageContainer(image: cachedImage, animation: .poster)`。
- 动态图片的原始 encoded data 可以正常写入二级数据缓存；后续请求从数据重新解码 `image` 与动画信息。
- 每个公开 Load 先生成至多一次 Image Cache access snapshot 并完成 fast lookup；只有 miss 后才生成至多一次 Data Cache access snapshot。两类 snapshot 各自贯穿后续重查、读写和外层 Work Identity。持久 Cache Key 只负责定位值，不能单独授权 Network 或 Decode 工作合并。
- 未来若加入存储观测，至少应能回答命中、未命中、写入、淘汰、拒绝和 I/O 成本；最终事件模型尚未确定。

默认缓存由 `IrisCache` 自己拥有内存 LRU、文件系统边界、磁盘索引和串行 I/O，不依赖 Latte。Latte 仅作为设计参考，完整缓存仍可通过现有 Store 合同替换。默认磁盘初始化失败会报告并退回内存组合，加载时的读写失败由 Pipeline 报告并降级；主动清理保留失败结果。

具体的 Store/endpoint 合同、五个 Work Identity 与 cache-first 运行流程见 [Caching 技术架构](Documentation/Architecture/Caching.md)。

## 请求与网络

Iris 的顶层图片来源是 `URL`，而不是调用方预先构造的 `URLRequest`。`URL` 表达要加载的图片资源；最终 `URLRequest` 是网络层根据资源和当前运行环境生成的执行产物。

`ImageRequest` 是公开加载入口，只保存调用方已经解析完成的结果意图：最终 URL、可选的 `pixelTarget`、`displayScale` 与有序 `processors`。`pixelTarget` 是正整数像素表示的最大输出边界，不是精确输出尺寸；输出可以更小，但不能超过任一边。内置 Raster Decoder 保持源宽高比且不放大，Vector Decoder 可以在边界内按目标栅格化。`pixelTarget == nil` 表示保留源像素，`displayScale` 仍独立决定最终 `PlatformImage` 的逻辑尺寸。

无 UI 环境的 Core convenience `ImageRequest(url:)` 明确定义为“保持原始像素、`@1x` representation”，不猜测全局主屏幕。SwiftUI/UIKit URL convenience 从实际 Environment/Trait 取得 scale，把可选 point target 逐边按 `ceil(target × displayScale)` 解析一次，再构造只含最终 `pixelTarget` 与独立 `displayScale` 的 Core Request。环境 scale 改变会形成新的 pixel target、display scale 与 Load identity。Request 不携带原始 point target、Decoder、Recipe、Work Identity、Cache Key 或 UI 状态。

网络自定义不再拆成公共的“请求构造”与“网络传输”插槽。配置完成的 `ImageNetworkProvider` 完整拥有请求准备、Identity、执行与响应转换，并作为一个稳定依赖传入 Pipeline；当前不引入第三个 Attempt 层级。

### 单一 Network Provider

Network 只保留一个公共替换边界：`ImageNetworkProvider`。每次加载时，Provider 从最终 URL 与自己的配置、认证和请求上下文异步准备一个闭包型 `ImageNetworkRequest`：

```text
URL
→ Provider.request(for:)
→ Request（RequestIdentity + cold operation）
→ Work Pool
→ operation
→ Response（Data + URLResponse?）
```

Provider 完整拥有 Token、Header、签名、具体网络栈、发送、认证、重定向、Retry、响应验证和转换。`request(for:)` 可以异步准备上下文，但返回前不能启动产生 Response 的真实工作；真实执行只能从 Work Pool 选中的 operation 开始。冷执行是 Provider 合同，不能由 Request 类型自动证明，默认实现和第三方适配器必须用测试固定。

Request 是 Iris 自有的闭包型类型擦除值，不是公共协议。当前 Work Pool 只需要 Identity 和一次异步 Response operation；把相同两个成员改成协议不会增加能力，反而会引入外部 conformer 与未来协议演进负担。只有真实出现不同事件模型、独立运行中控制生命周期，或 Pipeline 必须调用的新能力时才重新讨论。

Iris 不再公开 RequestBuilder 或 Transport 协议。它们确实能提供局部替换与复用，但当前没有真实生产消费者证明这些能力值得成为公共架构；需要认证 GET、POST、Alamofire、自定义 Session/Delegate、响应解密或私有协议时，实现完整 Provider。自定义 Provider 交付标准 encoded `Data` 后，结果重新进入统一的缓存、Decode、Process 与 UI Pipeline。

### IrisNetworkProvider 与内部 IrisSessionTransport

`IrisNetworkProvider` 是固定 GET 的默认实现。它使用完整 URL 作为默认 Request Identity，关闭 URL Cache、Cookie/Credential Storage 和 additional headers，并在 operation 内执行 HTTP 2xx 验证。

默认 Provider 内部持有一个引用语义的 `IrisSessionTransport`。每次 operation 创建一个 task-specific `IrisResponseCollector`，由它接收该请求的 response、chunk 和 completion；Session 不维护 Task Registry，也不承担请求级终态路由。这两个具体类型保留为 internal 默认实现，不成为公共 Transport 插槽。

Provider 长期持有 transport；返回的 Request operation 也强持有它，因此 Provider 被释放后存活 operation 仍可完成。每个 URLSessionTask 在完成前强持有自己的 Collector，请求完成后自然释放；当前没有确定性手动关闭的真实消费者，因此不提供 internal 或 public shutdown 生命周期。

默认 transport 必须在累计响应 bytes 的位置实施配置完成的单响应上限：`Content-Length` 只用于提前拒绝，实际累计量才是最终裁决；超限立即取消底层任务，不返回部分 Data，也不创建下游 Work Identity。该边界不扩张为跨并发请求的总内存预算；自定义 Provider 负责自己的流式准入和取消桥接。

### 网络请求合并

网络任务合并发生在 Provider 完成 Request 准备之后、Request operation 真正开始执行之前。Request 同时携带一个不可空的 `ImageNetworkRequestIdentity`。

- Iris 自己创建的无 Cookie Storage、Credential Storage、URL Cache、Session additional headers 或自定义 URLProtocol 的 stateless GET 组合，按当前 Provider/Pipeline scope 内的完整最终 URL提供 Identity；
- Provider 负责根据 URL、Header、Token、Method、Cookie、认证和底层配置等完整响应语义生成 Identity；
- 无法稳定快照动态响应状态时，每次请求构造必须使用 `ImageNetworkRequestIdentity.unique()`；每次调用产生新的进程内身份，因此仍进入 Work Pool，但不会加入其他工作；
- 所有 Provider 都必须发布稳定 Identity 或每次使用 `.unique()`，不存在无 Identity 的 direct-send 路径；
- Merge Key 必须捕获不可变快照，并在对应 Work Entry 生命周期内保持 equality/hash 稳定；`Hashable & Sendable` 不会自动让可变引用状态满足这一点；
- Iris 不自动序列化或哈希任意 URLRequest 来推导合并关系。

两个 Request Identity 相等，表示两个同时进行的请求通过这个已配置 Provider 执行时，可以安全共享同一份响应 Data。这是一项由 Provider 生成并承担的等价性承诺。Identity 只服务进行中的网络工作，不自动充当资源 signature、二级数据缓存 Key、Decode Key 或最终图片缓存 Key。

用户提供的资源 Id 或缓存 Key 不能自动授权 Iris 合并网络执行。Iris 不检查自定义 Provider 的隐藏状态，也不验证用户 Identity 是否正确；安全默认由内置 Provider 负责，自定义 Provider 的正确性由实现者负责。

### 不设计 Attempt

Iris 不提供 Attempt、RetryPolicy 或 RetryStrategy：

- UI 或上层封装收到失败结果及原始 ImageRequest 后，可以再次执行完整请求；
- 再次执行会重新检查缓存，并在满足内置 GET 合并条件时参与新一轮工作合并；
- 重试次数、退避、用户点击重试等属于调用方策略；
- 连接恢复、协议级重传等透明行为属于 Network Provider、URLSession 等底层实现。

同一个 ImageRequest 再次执行是一轮新的 Load，不是旧 Load 中公开可见的第二次 Attempt。

## ImageDecoding 与格式扩展

格式支持只有一条公开扩展边界：

```text
Data + pixelTarget? + displayScale
    ↓ Pipeline-owned ordered [any ImageDecoding]
ImageContainer
```

### ImageDecoding

`ImageDecoding` 将完整 Data 直接转换为能够承载静态或动态内容的 `ImageContainer`：

```swift
public protocol ImageDecoding: Sendable {
    func decode(
        _ data: Data,
        pixelTarget: PixelSize?,
        displayScale: CGFloat
    ) async throws -> ImageContainer?
}
```

- `nil` 表示不识别当前 Data，Pipeline 继续下一个 Decoder；
- 返回 Container 表示完成；
- 识别格式后的损坏、资源拒绝或解码失败必须抛错并终止 fallback；
- `pixelTarget` 是可选的最大像素边界，不是精确输出尺寸。安全的 undersize 合法，Raster 默认只缩小，Vector 可以按目标栅格化；
- `displayScale` 始终存在。Poster 和延迟动画帧都必须遵守它，即使 `pixelTarget == nil`。

Pipeline 初始化时取得完整、有序的 Decoder 数组；自定义数组是完整替换，不会隐式追加 `ImageDecoder`。Decoder 实例在 Pipeline 生命周期内复用，可能被多个 Decode Work 并发调用，其输出配置不得热变更。

网络返回的 Data 与二级数据缓存命中的 Data 进入同一条 Decoder 链。格式扩展不再拆成 `ImageDataDecoder` 与 `ImageContainerProvider`，也不增加独立 Detector 或 ImageRepresentation 阶段；具体 Decoder 在内部完成格式探测、Platform Image 解码和 animation source 构造。

V1 的格式范围到当前内置的 ImageIO 静态解码与 GIF 动画为止。SVG、QOI 等额外格式不属于 V1：本版本不实现对应 Decoder，不引入格式插件或注册表，也不承担第三方格式依赖的多平台门禁。未来只有出现真实 Consumer 后，才基于现有有序 Decoder 数组重新评估具体格式。

默认 Decoder 的 `maximumAnimationFrameCount` 在读取 source frame count 后、分配 durations 等 O(frameCount) metadata 容器或逐帧扫描前做动画准入；默认值为 `4_096` 且必须为正数。扫描每一帧前检查 Task cancellation。该限制只约束 Iris 自有的 O(frameCount) metadata 工作，不声称能中断同步的 `CGImageSourceGetCount`，也不代表整个动画解码的累计内存预算。

ImageDecoding 协议可以跨平台，具体实现不强制覆盖全部平台。`PlatformImage` 是公共的编译期平台别名，在 UIKit 平台等同于 `UIImage`，在 AppKit 平台等同于 `NSImage`；仅支持 UIKit 的 Decoder 可以只在对应平台编译和注册，不需要同时实现 NSImage 路径。

### Decode identity

每个 Pipeline 拥有独立 Decode Work Pool，且 Decoder 链在初始化后不变，因此 Decoder 配置由 Pool 的所有权隔离，不需要调用方再提供 Recipe Identity：

```text
DecodeWorkIdentity
    = EncodedDataWorkIdentity
    + pixelTarget
    + displayScale
```

- `EncodedDataWorkIdentity` 是进程内的共享证明，不是 URL、资源身份、内容摘要或持久缓存 Key；共享的 encoded-data producer 在最终不可变 bytes 形成后创建一次，并把 Data 与 Identity 原子交付给全部 Consumer；
- Network Work Pool 的共享输出必须已经包含该 Identity，不能让每个 Consumer 收到 Data 后分别生成；二级 Store 没有可信的原子 entry revision 时每次读取生成新 Identity，允许少合并但绝不猜测相等；
- 已规范化的 `pixelTarget` 与 `displayScale` 都参与严格相等性；即使没有 pixel target，不同 scale 也不能合并；
- URL 不进入 Decode Key，encoded snapshot 已经证明本次 Data 来源；
- Decoder Session、priority 和执行策略不进入结果 Identity；
- Work Identity 整体不可持久化，也不复用为最终图片缓存 Key；最终结果兼容性由配置完成的 Image Cache endpoint 与 backing logical keyspace 边界承担。

Pipeline 在 Decode 之外使用两个彼此独立、不是继承关系的完整 Load Identity：

```text
CachedImageLoadWorkIdentity
= ImageDataCacheAccessIdentity
+ ImageCacheAccessIdentity?
+ pixelTarget
+ displayScale
+ ordered Processor identifiers

NetworkImageLoadWorkIdentity
= ImageNetworkRequestIdentity
+ ImageDataCacheAccessIdentity?
+ ImageCacheAccessIdentity?
+ pixelTarget
+ displayScale
+ ordered Processor identifiers
```

`CachedImageLoadWorkIdentity` 只在配置 Data Cache 时存在，共享 Cache-only read → Decode → Process；`NetworkImageLoadWorkIdentity` 独立组合本次实际配置的 Cache access，共享回源、Decode、Process 与回写。仅配置 Image Cache 时不存在 Cached Load，但完整 Load Identity 仍包含 Image Cache access。不同 pixel target、display scale 或加工链的 Load 仍可在内部共享同一 Network Work。

两个 Load Identity 都只服务当前 Pipeline 中进行中的工作，不是持久图片身份或 Cache Key。未配置 Cache 时，Network-capable Identity 自然退化为 Network Request Identity + pixel target + display scale + Processor identifiers。

### ImageContainer 与 ImageAnimation

当前冻结的领域形态是：`ImageContainer` 始终携带一个可展示的 `PlatformImage`，以及一个非空的 `ImageAnimation`。

```text
ImageContainer
├── image: PlatformImage
└── ImageAnimation
    ├── poster
    └── animated(animation source)
```

`ImageAnimation` 只表达两种事实：

- `poster`：当前结果是确定的静态结果，只展示 `image`；
- `animated`：当前结果同时具备格式无关的动画数据或取帧能力。

`animated` 表示“能够播放”，不表示“正在播放”。这个状态由实际解码结果决定，而不是由 URL 后缀、MIME 猜测或原文件格式决定。

`image` 就是 `image`，它在公共语义上不叫 poster 或封面。对于静态结果，它是最终图片；对于动态结果，它是无需播放器也能立即展示的 Platform Image，通常来自首帧，但不把“第零帧”写死为公共契约。Iris 不使用装有全部动画帧的 `UIImage` 作为这个字段。

如果 source 实际只暴露一张可解码图片，或当前 Decoder/系统能力从未接管该格式的动画语义，Container 可以作为 `.poster` 返回，未来 Profiler 可以记录这一能力事实；一旦 Decoder 已识别多帧并接管动画，animation source 构造失败就是解码错误，不能静默退化为 `.poster`。Iris 不为这种差异增加 `posterOnly` 第三状态；连 `image` 也无法得到时同样是解码失败。

解码扩展与播放扩展必须保持职责分离：

- Decoder 负责格式识别、静态结果编排，以及构造格式无关的 animation source；
- animation source 保存可重新打开的 encoded resource 与不可变解码输入，并为每个消费者创建独立 Session；
- 默认 ImageIO Session 的私有 `AnimationFrameReader` Actor 串行持有 `CGImageSource`，调用共享 primitive 逐帧解码；
- 播放扩展负责时钟、帧调度、播放生命周期和 UI 更新；
- Decoder 不认识具体 UI Target、播放器或时间轴；
- 播放器不认识 GIF、WebP、APNG 或具体 Decoder；
- 两者共同依赖 Core 中的 Container 契约，但彼此不形成依赖。

Container 不持有 `ImageRequest`、UI Target、播放器、Timer 或某个 Consumer 的播放进度。Container 与动画 Source/Session 合同属于 `Iris`；通用加载 Host 和 Renderer 接口属于 `IrisPresentation`；Player、Timeline、animated Renderer 与播放生命周期属于依赖前两者的 `IrisAnimation`。

### ImageProcessor

`ImageProcessor` 是包含稳定 identifier 与异步操作的值类型，负责解码之后的静态图片变换。请求持有有序数组，空链跳过加工。为了目标内存尺寸而进行的 source-aware downsample 或 Vector 栅格化继续属于 Decoder。

Processor identifier 必须包含所有结果参数，顺序参与 Image Cache Key、完整 Load Identity 与独立 Process Work Identity。操作不能修改共享输入图片；公共入口不预设裁切、圆角或滤镜集合。

非空加工链拒绝动画输入与系统可识别的动画输出，不能静默退化成静态结果。空链保留完整动画语义。加工失败保留已经写入的原始 Data，停止后续加工且不准入 Image Cache。

具体身份、错误与取消合同见[图片加工](Documentation/Architecture/Processing.md)。

### 不设计 ImageRepresentation

当前没有独立消费者、生命周期或实现边界能够证明 ImageRepresentation / Representer 的必要性，因此不把它作为类型或 Pipeline 阶段。

最终缓存身份可以直接由稳定资源/缓存身份、解码结果语义与 Processor 身份共同推导，不需要额外的 Representation 抽象，也不复用含临时 token 的 Decode Work Identity。

## 任务合并、调度与优先级

这是 Iris 真正需要重点设计的核心区域。

- 同一份网络、解码或处理工作应能够按合适的阶段合并，而不是让每个 View 重复执行。
- Iris 明确区分四个基础身份域，不能复用一个万能 Key：
  - `ImageNetworkRequestIdentity` 只服务当前进程中正在执行的网络工作且不可空；稳定相等值允许共享响应，`.unique()` 为一次独立工作建立单元素等价类；所有请求都参与 Network Work Pool；
  - 持久 Data Cache Identity/Key 只负责定位、隔离和更新二级 encoded `Data`，允许用户定制；它本身不能证明某次读取拿到的 bytes 与另一份 snapshot 完全相同；
  - 最终 Image Cache Key 在一个明确的 final-result compatibility domain 内，由包含 Provider / 账号 / 资源 scope 的稳定资源身份、pixel target、display scale 与有序 Processor 结果语义构造，只服务静态 `PlatformImage` 驻留；
  - `EncodedDataWorkIdentity` 是不可持久化的 snapshot 证明，由共享 producer 在最终不可变 bytes 形成后创建；它服务 Decode/Process 等当前进程下游工作合并，不是 Cache Key；
- 派生 Work Identity 只组合对应阶段所需的基础身份与结果语义：
  - `CachedImageLoadWorkIdentity = ImageDataCacheAccessIdentity + ImageCacheAccessIdentity? + pixelTarget + displayScale + ordered Processor identifiers`；
  - `NetworkImageLoadWorkIdentity = ImageNetworkRequestIdentity + ImageDataCacheAccessIdentity? + ImageCacheAccessIdentity? + pixelTarget + displayScale + ordered Processor identifiers`；
  - `DecodeWorkIdentity = EncodedDataWorkIdentity + pixelTarget + displayScale`；
  - `ProcessWorkIdentity = DecodeWorkIdentity + ordered Processor identifiers`，合并整条加工链。
  这些 Work Identity 整体都不可持久化，也不能代替 Cache Key。
- 二级 Store 的每次独立命中都由拥有该读取的 producer 签发新的 `EncodedDataWorkIdentity`；只有同一原子 snapshot revision 或明确共享的读取 operation 才能复用 Identity，单独的 Data Cache Key 永远不能授权 Decode Work 合并。
- 用户提供的资源 Id 或缓存 Key 只能参与持久数据或图片身份，不能声明两个网络执行等价，也不能伪造 encoded snapshot 相等。
- 自定义 Network Provider，包括内部使用 POST 的实现，必须选择稳定 Request Identity 或 `.unique()`；无论是否与其他请求合并，它返回 Data 后都可参与下游缓存、Decode 和 Process 的共享工作。
- 合并后的工作需要向多个 Consumer 分发结果和进度。
- Consumer 可以独立取消；只有没有 Consumer 继续需要结果时，底层共享工作才应结束。
- 预取图片变为可见图片、或高优先级 Consumer 加入共享工作时，可能需要动态提升优先级；Consumer 离开后的具体降级策略尚未冻结。
- Task Pool 和调度器属于 Pipeline 内部闭环，不作为一个万能 `any TaskExecutor` 公开给调用方。
- 外部扩展的是 Network Provider、ImageDecoding、ImageProcessor、Cache Key Provider 与 keyed Store，而不是越过 Pipeline 直接接管所有任务执行。

### Work Pool 的并发边界

首版预取以 `ImagePipeline.prefetch` 提供有限并发、可等待和可取消的批次；每批去重并返回逐张结果，复用现有 Load 路径。并发上限只属于该批次，不改变 WorkPool 或整个 Pipeline 的调度合同。详见[预取合同](Documentation/Architecture/Prefetching.md)。

Iris 当前只实现一种泛型 Work Pool，并由 Pipeline 持有五个类型化实例：Cached Image Load、Network-capable Image Load、Network、Decode 与 Process。它们共享实现，但不共享 Key、Value 或阶段语义。

Work Pool 并非无状态组件。只要支持工作合并，就必然维护正在执行的 `Key -> Work` 映射、Consumer 订阅、底层任务引用、优先级以及完成和取消时的清理状态。Iris 的决定是用 Actor 隔离这些状态，而不是使用 `NSLock`、`os_unfair_lock` 或让调用方负责同步。

- Actor 只协调登记、查找、合并、订阅、取消和清理，不承载网络、解码或处理等重工作；
- 首版不引入自定义 `TaskExecutor`、`ActorExecutor` 或 `SerialExecutor`，系统执行器足以执行实际工作；
- 不使用一个覆盖整个进程的全局 Actor。隔离域应归属于具体 Pipeline 或 Work Pool，避免互不相关的 Pipeline 被同一个全局协调器串行化；
- Actor 消除数据竞争，但不自动消除跨 `await` 的逻辑竞争。完成回调清理 Entry 时必须核对该 Entry 的引用 token，防止旧工作移除同 Key 的新工作；
- 对外尽量维持 async 边界，避免为了同步读取任务状态再维护一份加锁的 nonisolated 状态镜像。

“Work Pool 不使用显式锁”只约束 Pipeline 的任务协调实现，不代表 Iris 及其所有扩展永远不需要锁。同步 Cache、URLSession Delegate 桥接或其他必须从任意线程同步访问的具体实现，仍可在自己的封装边界内选择合适的同步机制。

### Consumer 订阅与结果分发

Consumer 不直接等待共享底层 `Task.value`。取消一个等待共享 Task 的 Swift Task，并不会使这次等待立即结束；它仍可能挂起到共享工作完成。Iris 因此由 Work Pool 为每个 Consumer 建立独立 Subscription，并由 Actor 持有各 Subscription 的 continuation。

当前确认的概念形态是：

```text
WorkPool
└── Entry(key, token)
    ├── underlyingTask
    └── consumers
        ├── Consumer A -> continuation
        ├── Consumer B -> continuation
        └── Consumer C -> continuation
```

- `Task` 只负责执行实际工作，不直接承担多 Consumer 分发；
- 每次订阅产生一个 Pool 内唯一的 Consumer Id，并返回独立的 `WorkSubscription`；
- Subscription 使用单元素 `AsyncThrowingStream` 承载终值。Stream 在这里首先用于 async 等待、取消感知和 continuation 生命周期，并不把一次终值虚构成领域上的多值流；
- Work 完成后回到 Actor。Actor 核对 key 与 Entry token，先从 Pool 移除 Entry，再向全部仍存活的 continuation 发送成功或失败终值并结束 Stream；
- Consumer Task 取消或 Subscription 被终止时，通过 Stream termination 回到 Actor，只移除对应 Consumer；
- 取消和完成可能并发发生，因此 unsubscribe 与 continuation 结束必须幂等；
- 取消与完成采用 consumer-cancellation-wins-until-delivery：`WorkSubscription.value()` 的最终 cancellation check 是 delivery 线性化点；检查前已取消则该 Consumer 得到 `CancellationError`，即使结果已经缓冲，检查后才到达的取消不追溯改写已选择的终值；
- 只有最后一个 Consumer 离开时，Pool 才取消底层共享 Task 并移除 Entry；之后到达的旧完成事件由 Entry token 检查拒绝；
- Actor 不直接执行 Consumer 提供的任意 callback，避免调用方代码在 Pool 的隔离域中运行或产生同步重入。

这套 Subscription 首先冻结终值与取消语义。Network Progress、渐进式 Decode Preview 以及公开 `ImageTask.events` 的广播模型仍属于后续事件设计；`v0.1.0-beta.1` 不为了它们提前让通用 Work Pool 认识 UI、`ImageContainer` 或某种固定的领域 Event。

## 观测与 Profiler（`v0.1.0-beta.1` 延期）

可观测性仍是后续演进的核心架构能力，但 `v0.1.0-beta.1` 不提供统一 Profiler/Event、内建 metrics 或 logging 集成，也不以它们作为发布门禁。

未来若引入 Profiler，应能围绕一次 Load 观察缓存、排队、网络、解码、处理、工作合并和结果分发。具体事件结构尚未确定，但应遵守：

- 观测不能反向控制 Pipeline；
- 不为了观测引入公开 Task Registry 或 Attempt 模型；
- Cache 和 Network Provider 可以保留自己的更细粒度观测；
- 成功和失败结果都应能够关联回原始 ImageRequest。

## 展示层

- 通用展示与加载实现位于 `IrisPresentation`，它只依赖 `Iris`，不依赖 `IrisCache`；缓存实现通过已经配置完成的 `ImagePipeline` 间接参与加载。
- SwiftUI 和 UIKit 共享 ImageRequest、加载结果和 Consumer 生命周期语义。
- 默认展示只渲染 `container.image`；即使 Container 是 `animated`，没有播放扩展介入时也应稳定地停留在这张 Platform Image。
- 动画播放通过可选的 `IrisAnimation` 接入。它复用 `IrisPresentation` 的 Renderer 边界，在 SwiftUI 使用 TimelineView、在 UIKit 使用 CADisplayLink，并独立拥有 Player 与播放生命周期。
- 同一个 Network Image 入口应接受任意受支持的图片格式，不要求调用方预先判断 GIF、WebP 或改用 `AnimatedNetworkImage` 一类的专用入口。
- 每个展示 Consumer 拥有自己的播放状态；播放器和播放进度不进入共享 Container 或缓存。
- 不为了动态图默认引入远端格式或播放器依赖，优先使用系统能力。
- placeholder、transition、View 级 content mode 和 View 圆角属于展示层。
- 如果圆角或裁切被烘焙进像素，则由 ImageProcessor 表达，并形成不同缓存结果；是否提供内置实现留待后续版本决定。
- 展示层不拥有一个可随时修改全局配置的 Pipeline；它接收已经配置完成的依赖。

具体的通用加载、静态展示、动画 Timeline、Player、平台生命周期、Renderer 和验证边界见 [Presentation / Animation 实施方案](Documentation/Implementation/Presentation.md)。

## 当前明确不做

- 视频加载与播放；
- 公开的 Attempt / Retry 系统；
- 公开的万能 TaskExecutor；
- 自定义 ActorExecutor / SerialExecutor，以及进程级全局 Pipeline Actor；
- ImageRepresentation / Representer 层；
- Core 中默认播放动画，或强制所有 UI 引入播放能力；
- 按 GIF、WebP 等具体格式拆分展示入口；
- 为“原资源可能是动态图片，但本次只得到首帧”增加第三种公开 Container 状态；
- 在一级图片缓存或二级数据缓存中保存 `ImageContainer`、animation source 或播放状态；
- 将 animated 结果中的 `image` 单独作为终态写入一级图片缓存；
- 强制使用 HTTP Cache；
- 在通用 Store 协议中强制 TTL、TTI、LRU 或某一种淘汰策略；
- 在配置完成的 `ImageCache` / `ImageDataCache` 之上再增加一层可替换整套 endpoint 语义的高层 protocol；
- 在 `IrisNetworkProvider` 中提供 POST、HTTP body 或其他非 GET 请求语义；
- 允许普通 Request Modifier 改变内置 Provider 的 HTTP method；
- 自动分析、序列化或哈希任意 URLRequest 来推导网络合并关系；
- 将网络 Merge Key 自动复用为资源 signature、缓存 Key、Decode Key 或图片身份；
- 强制依赖 Latte 或其他远端图片库；
- 为架构图中的每个步骤制造对应协议。

## 仍待后续讨论

- 缓存的其他淘汰策略与完整观测事件；
- Task Pool 的公平性、背压和动态优先级规则；
- Profiler 的事件模型与成本约束；
- 动态图片的逐帧加工支持；当前非空加工链明确拒绝动画；
- placeholder、failure、transition、progress、completion 与自动 View 尺寸测量等当前展示 checkpoint 之外的外观 API；
- 未来版本是否基于真实 Consumer 增加额外 Decoder，以及内置哪些 Processor 与缓存实现。

这些问题仍是 Proposal 或 Unknown，不应在进入实施前被默认当作已经确认的 Requirement。
