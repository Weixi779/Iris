# Iris 当前架构方向

> 本文记录项目早期已经讨论形成的方向共识，用于防止后续遗忘或偏航。它不是实施方案；类型命名、协议签名、线程模型和具体算法仍可在实现阶段调整。

## 项目定位

Iris 希望成为一个面向 Swift 6.2 及以后版本的现代网络图片库。

- 使用 async/await、结构化并发和 Sendable 作为主要并发模型。
- 默认实现应当稳定、可靠，同时允许关键能力被替换。
- 不使用一个全局单例和一份可热插拔 Config 贯穿所有行为。Pipeline 应配置完成后通过依赖注入传递；开箱即用的共享实例只能是便利能力。
- `ImageContainer` 对动画语义具有一等表达能力；播放则是可选的展示扩展，而不是 Core 的默认行为。
- 支持 SwiftUI，并提供必要的 UIKit 能力。
- 明确不支持视频。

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
- 阶段级观测和性能分析。

## 存储与缓存

缓存是 Iris 的核心设计点，而不是某个具体 LRU 容器的包装。Iris 以缓存处在 Pipeline 中的位置和承载的值区分一级、二级缓存，而不以“内存”“磁盘”等物理介质命名能力。

- 一级图片缓存与二级数据缓存具有不同的成本、并发模型与生命周期，不要求用一套对称接口强行统一。
- 对外边界首先保证可替换和可观测，具体实现不应绑死 Pipeline。
- 两类缓存都保留可定制的 Key，但 Value 由 Iris 固定：一级图片缓存固定为最终可展示的 `PlatformImage`，二级数据缓存固定为原始 encoded `Data`。用户不能将 Value 替换为 `ImageContainer` 或其他业务模型。
- “一级”和“二级”只表示 Pipeline 的访问语义。具体实现可以使用进程内存、文件、SQLite、远端存储或组合方案；只要满足对应协议，Iris 不关心其物理介质。
- HTTP Cache 不作为 Iris 移动端缓存体系的默认核心；必要时可以由具体网络实现使用。
- 淘汰、准入与过期策略属于具体存储算法。通用缓存协议不强制 TTL、TTI 或 LRU，因为某些算法本身已经共同决定准入和淘汰。
- 容量预算应交给具体实现长期运行，而不是先提供巨大空间，再依赖通用过期规则补救。
- encoded data 与 decoded/processed image 是不同成本的对象，应允许采用不同的存储和 Key 语义。
- `ImageContainer` 是 Pipeline 的运行时交付模型，不是缓存模型。Pipeline 根据最终结果决定是否写入存储，但不把动画、Consumer 或播放状态下沉给存储。
- 最终 `ImageAnimation` 为 `poster` 时，Pipeline 可以将 `container.image` 写入一级图片缓存；为 `animated` 时，整个结果跳过一级图片缓存，包括其中的 `image`。
- 一级图片缓存命中只可能代表确定的静态最终结果，因此 Pipeline 可以安全地将其重建为 `ImageContainer(image: cachedImage, animation: .poster)`。
- 动态图片的原始 encoded data 可以正常写入二级数据缓存；后续请求从数据重新解码 `image` 与动画信息。
- 存储观测至少应能回答命中、未命中、写入、淘汰、拒绝和 IO 成本；最终事件模型尚未确定。

Latte 可以继续独立发展。Iris Core 当前不计划强制依赖 Latte；未来可以通过适配层或独立集成模块接入，而不让两个项目相互锁死。

## 请求与网络

Iris 的顶层图片来源是 `URL`，而不是调用方预先构造的 `URLRequest`。`URL` 表达要加载的图片资源；最终 `URLRequest` 是网络层根据资源和当前运行环境生成的执行产物。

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

## ImageDecoder 与格式扩展

格式支持冻结为一条从 encoded data 到领域结果的扩展边界：

```text
Encoded Data + ImageDecodingContext<Recipe>
    ↓ ordered ImageDecoder chain
ImageContainer
```

### ImageDecoder

ImageDecoder 负责将编码数据直接转换为能够承载静态或动态内容的 `ImageContainer`。默认实现优先使用系统 ImageIO，并在非主线程执行。

Decoder 是公开、可替换的能力，以支持新的格式、特殊解码行为或第三方实现。

默认 ImageIO Decoder 必须在创建像素前执行配置完成的输出像素准入：先结合源 metadata 与 Target 得到输出画布上界，再按单帧 pixel count 拒绝超限结果。解码后继续检查 scalar、Target 逐轴上界与 pixel limit，但允许 ImageIO 产生更小的安全缩略图；Target 不是精确输出尺寸。该配置属于 Decoder Identity，不属于逐请求 Context；首版不据此声称已经解决总帧数、动画总成本或并发 Decode 总内存。

Decoder 按配置顺序尝试。当前 Decoder 不识别 Data 时返回“不接管”，Pipeline 继续尝试下一个；已经确认格式属于自己但解析或解码失败时返回错误，不再回退给其他 Decoder 掩盖真实失败。自定义 Decoder 可以排在默认 ImageIO Decoder 之前，ImageIO 作为覆盖绝大多数系统格式的兜底实现。

网络返回的 Data 与二级数据缓存命中的 Data 进入同一条 Decoder 链。格式扩展不再拆成 `ImageDataDecoder` 与 `ImageContainerProvider`，也不增加独立 Detector 或 ImageRepresentation 阶段；具体 Decoder 在内部完成格式探测、Platform Image 解码和 animation source 构造。

首版明确提供 ImageIO 与 SVG 支持。SVG 使用现有公开解析与栅格化方案迁移，并按最终 Target 产生静态 `ImageContainer`；QOI 作为 ImageIO 完全不支持的 Raster 格式，用来验证第三方 Decoder 边界，但不要求首版内置。

ImageDecoder 协议可以跨平台，具体实现不强制覆盖全部平台。`PlatformImage` 是公共的编译期平台别名，在 UIKit 平台等同于 `UIImage`，在 AppKit 平台等同于 `NSImage`；仅支持 UIKit 的 Decoder 可以只在对应平台编译和注册，不需要同时实现 NSImage 路径。

### ImageDecodingContext

`ImageDecodingContext` 只表达调用方稳定、并且会改变最终 `ImageContainer` 的输出意图。它不是网络信息、源图片事实、执行策略或 Decoder 运行状态的通用容器。

首版唯一的内置通用字段是 Target。具体类型名仍可调整，语义冻结为：

- 没有 Target 表示按原始尺寸解码；
- Target 由显示尺寸与 scale 共同表达最大像素边界；
- Target 只规定最大边界，不承诺 ImageIO 或第三方 Decoder 精确产出该尺寸；保持宽高比且未越界的更小结果是合法的；
- 默认保持原始宽高比；
- Raster 图片默认不放大，Vector 图片可以按 Target 栅格化；
- 最终 `PlatformImage` 的 scale，以及动态图片各帧采用的目标，都必须与同一 Target 语义一致。

Target 属于 Decoder，而不是解码后的普通缩放 Processor。ImageIO、SVG 或第三方 Decoder 可以结合源图片信息，在 `Data -> ImageContainer` 内部直接 downsample 或栅格化，避免先产生完整大图。

以下内容不进入稳定 Context：

- Data、URL、URLRequest、URLResponse 与缓存来源；
- 探测后才能得到的格式、原始尺寸、orientation、alpha、帧数等源图片事实；
- `isFinal`、渐进式 scan、incremental source、prior frame 等 Decoder Session 状态；
- priority、executor、取消、内存预算、缓存读写策略和 Consumer 是否订阅 preview；
- UI transition、播放进度或具体 View/展示对象；`ImageDecodingTarget` 是像素结果意图，不是 UI 对象。

首版自动应用源图片 orientation，颜色与 HDR 使用 Pipeline/系统的固定默认策略；Decoder 能保留动画时产生 `.animated`，否则产生 `.poster`，调用方不通过 Context 选择 only-first-frame 或 animation preference。未来若把 HDR、颜色、orientation 等开放成逐请求结果语义，对应字段必须在加入 Context 的同时自动进入 Decode identity。

### ImageDecodeRecipe

Iris 首版提供强类型的逐请求 Decoder 扩展能力，但不使用 `[String: Any]`、字符串 Key 或公开的异构 Options 字典。扩展形态是一个由具体 Decoder 关联的 `ImageDecodeRecipe`：

```swift
public protocol ImageDecodeRecipe: Hashable, Sendable {
    static var identity: ImageDecodeRecipeIdentity { get }
}

public protocol ImageDecoder: Sendable {
    associatedtype Recipe: ImageDecodeRecipe = NoImageDecodeRecipe

    func decode(
        _ data: Data,
        context: ImageDecodingContext<Recipe>
    ) async throws -> ImageDecodingResult
}
```

以上是概念签名，具体命名、返回枚举和类型擦除实现仍可在编码时调整，但以下契约已经确定：

- Recipe 是会改变输出结果的强类型纯值，不是可被忽略的 hint；
- Recipe 必须满足 `Hashable & Sendable`，不能持有闭包、Task、Session、可变服务或其他运行时状态；
- 每个请求最多携带一个 Recipe。一个插件需要多个参数时，应把它们组合成自己的 Recipe 值，而不是演化成多个松散 Option；
- 字体服务、资源解析器、安全限制等长生命周期能力由配置好的 Decoder 实例持有；viewport、主题等真实的逐请求结果差异才属于 Recipe；
- Decoder scope 内会改变结果的 Service 必须不可变，或把稳定 revision 纳入 Decoder Identity；相同 Data、Context 与 Decoder scope 不允许随时间或隐藏状态产生不同领域结果；
- Recipe 的稳定类型 identity、语义版本与完整值自动参与 Decode 工作和结果身份，不能要求调用方再维护另一份手写 cache identifier；
- 请求携带 Recipe 却没有已注册且类型匹配的 Decoder 时必须明确失败，不能静默忽略 Recipe 后交给其他 Decoder 产生不同语义的结果；
- Pipeline 内部可以用 `AnyImageDecodeRecipe` 与 `AnyImageDecoder` 完成一次类型擦除，使用者和 Decoder 实现者仍面对完整静态类型。

概念上的 Context 形态因此是：

```text
ImageDecodingContext<Recipe>
├── target
└── recipe: Recipe?
```

### Decode identity

Decode 阶段不再让 Context、插件参数和 Key 各自维护一份可能漂移的字段列表。概念关系冻结为：

```text
DecodeWorkIdentity
    = EncodedDataWorkIdentity
    + ImageDecodingContext(target + erased recipe identity)
    + DecoderScopeIdentity
```

- `EncodedDataWorkIdentity` 是进程内的共享证明，不是 URL、资源身份、内容摘要或持久缓存 Key；共享的 encoded-data producer 在最终不可变 bytes 形成后创建一次，并把 Data 与 Identity 原子交付给全部 Consumer；
- Request Work Pool 的共享输出必须已经包含该 Identity，不能让每个 Network Consumer 收到 Data 后分别生成；二级 Store 没有可信的原子 entry revision 时每次读取生成新 Identity，允许少合并但绝不猜测相等；
- 同一份 encoded value 推导出的格式、原始尺寸与帧信息不重复进入 Identity；
- Decoder Session、`isFinal`、priority 和其他执行策略不进入结果 Identity；
- Pipeline 内 Work Pool 使用结构化相等性和 `Hashable` 做严格合并，不把兼容尺寸复用冒充 equality；
- `DecodeWorkIdentity` 含进程内 opaque token，整体不可持久化，也不复用为最终图片缓存 Key；
- `DecoderScopeIdentity` 由 ordered `(Decoder Identity, Recipe Identity)` registration 组成；Decoder 顺序和 Recipe 路由绑定都会改变 Scope。在 Pipeline 自己持有独立 Work Pool 时它可以是隐含隔离域，但 Work Identity 仍显式保留它以防未来所有权变化造成错合并；多个 Pipeline 共享最终图片缓存时，另以稳定、可版本化的 Decoder 配置身份隔离结果；
- Swift 的 `hashValue` 只服务当前进程中的哈希表，不能作为持久缓存身份。Recipe 与 Decoder scope 的确定性持久编码仍由后续 Key 设计落地。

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

如果 source 实际只暴露一张可解码图片，或当前 Decoder/系统能力从未接管该格式的动画语义，Container 可以作为 `.poster` 返回，并由 Profiler 记录能力事实；一旦 Decoder 已识别多帧并接管动画，animation source 构造失败就是解码错误，不能静默退化为 `.poster`。Iris 不为这种差异增加 `posterOnly` 第三状态；连 `image` 也无法得到时同样是解码失败。

解码扩展与播放扩展必须保持职责分离：

- Decoder 负责格式识别、Platform Image 解码，以及构造格式无关的 animation source；
- 播放扩展负责时钟、帧调度、播放生命周期和 UI 更新；
- Decoder 不认识具体 UI Target、播放器或时间轴；
- 播放器不认识 GIF、WebP、APNG 或具体 Decoder；
- 两者共同依赖 Core 中的 Container 契约，但彼此不形成依赖。

Container 不持有 `ImageRequest`、UI Target、播放器、Timer 或某个 Consumer 的播放进度。逻辑职责已经确定，是否拆成独立 Swift Package target 仍留到实施阶段决定。

### ImageProcessor

ImageProcessor 如果继续存在，负责基础 `ImageContainer` 产生后的像素变换，例如裁切、圆角或滤镜。为了目标内存尺寸而进行的 source-aware downsample 或 Vector 栅格化属于 Decoder，不由普通 Processor 在完整解码后补做。

Processor 的逻辑身份需要能够参与缓存 Key；具体操作可以在内部与 Decode 融合执行，但物理融合不能抹掉两者不同的结果语义。

动态图片与 Processor 的兼容性必须明确；不支持时不能静默退化为静态结果。

ImageProcessor 是否继续作为独立公共插槽、它与 Decoder 的阶段边界，以及动态图片的处理语义尚未由本轮格式插件调研冻结。

### 不设计 ImageRepresentation

当前没有独立消费者、生命周期或实现边界能够证明 ImageRepresentation / Representer 的必要性，因此不把它作为类型或 Pipeline 阶段。

最终缓存身份可以直接由稳定资源/缓存身份、`ImageDecodingContext`、Decoder scope 与 Processor 身份共同推导，不需要额外的 Representation 抽象，也不复用含临时 token 的 Decode Work Identity。

## 任务合并、调度与优先级

这是 Iris 真正需要重点设计的核心区域。

- 同一份网络、解码或处理工作应能够按合适的阶段合并，而不是让每个 View 重复执行。
- Iris 明确区分四类身份，不能复用一个万能 Key：
  - `ImageNetworkRequestIdentity` 只服务当前进程中正在执行的网络工作且不可空；稳定相等值允许共享响应，`.unique()` 为一次独立工作建立单元素等价类；所有请求都参与 Request Pool；
  - 持久 Data Cache Identity/Key 只负责定位、隔离和更新二级 encoded `Data`，允许用户定制；它本身不能证明某次读取拿到的 bytes 与另一份 snapshot 完全相同；
  - `EncodedDataWorkIdentity` 是不可持久化的 snapshot 证明，由共享 producer 在最终不可变 bytes 形成后创建；它服务 Decode/Process 等当前进程下游工作合并，不是 Cache Key；
  - 最终 Image Cache Identity 服务 `PlatformImage` 缓存，由稳定资源/缓存身份、Decode Context、Decoder scope 与 Processor 等结果语义构造；它不包含临时 encoded token。
- `DecodeWorkIdentity` 与未来 `ProcessWorkIdentity` 是由临时 `EncodedDataWorkIdentity` 加阶段结果语义形成的 Work Key，整体都不可持久化。
- 二级 Store 命中后，只有原子 snapshot revision 或一次共享读取 operation 能签发可复用的 `EncodedDataWorkIdentity`；单独的 Data Cache Key 永远不能授权 Decode Work 合并。
- 用户提供的资源 Id 或缓存 Key 只能参与持久数据或图片身份，不能声明两个网络执行等价，也不能伪造 encoded snapshot 相等。
- 自定义 Network Provider，包括内部使用 POST 的实现，必须选择稳定 Request Identity 或 `.unique()`；无论是否与其他请求合并，它返回 Data 后都可参与下游缓存、Decode 和 Process 的共享工作。
- 合并后的工作需要向多个 Consumer 分发结果和进度。
- Consumer 可以独立取消；只有没有 Consumer 继续需要结果时，底层共享工作才应结束。
- 预取图片变为可见图片、或高优先级 Consumer 加入共享工作时，可能需要动态提升优先级；Consumer 离开后的具体降级策略尚未冻结。
- Task Pool 和调度器属于 Pipeline 内部闭环，不作为一个万能 `any TaskExecutor` 公开给调用方。
- 外部扩展的是 Network Provider、ImageDecoder、ImageDecodeRecipe、ImageProcessor 和 Cache 等领域协议，而不是越过 Pipeline 直接接管所有任务执行。

### Work Pool 的并发边界

Iris 当前倾向只实现一种泛型 Work Pool，并由 Pipeline 持有多个类型化实例，分别协调 Request、Decode、Process 等阶段。它们共享实现，但不共享 Key、Value 或阶段语义。

Work Pool 并非无状态组件。只要支持工作合并，就必然维护正在执行的 `Key -> Work` 映射、Consumer 订阅、底层任务引用、优先级以及完成和取消时的清理状态。Iris 的决定是用 Actor 隔离这些状态，而不是使用 `NSLock`、`os_unfair_lock` 或让调用方负责同步。

- Actor 只协调登记、查找、合并、订阅、取消和清理，不承载网络、解码或处理等重工作；
- 首版不引入自定义 `TaskExecutor`、`ActorExecutor` 或 `SerialExecutor`，系统执行器足以执行实际工作；
- 不使用一个覆盖整个进程的全局 Actor。隔离域应归属于具体 Pipeline 或 Work Pool，避免互不相关的 Pipeline 被同一个全局协调器串行化；
- Actor 消除数据竞争，但不自动消除跨 `await` 的逻辑竞争。完成回调清理 Entry 时必须核对 Work identity 或 generation，防止旧工作移除同 Key 的新工作；
- 对外尽量维持 async 边界，避免为了同步读取任务状态再维护一份加锁的 nonisolated 状态镜像。

“Work Pool 不使用显式锁”只约束 Pipeline 的任务协调实现，不代表 Iris 及其所有扩展永远不需要锁。同步 Cache、URLSession Delegate 桥接或其他必须从任意线程同步访问的具体实现，仍可在自己的封装边界内选择合适的同步机制。

### Consumer 订阅与结果分发

Consumer 不直接等待共享底层 `Task.value`。取消一个等待共享 Task 的 Swift Task，并不会使这次等待立即结束；它仍可能挂起到共享工作完成。Iris 因此由 Work Pool 为每个 Consumer 建立独立 Subscription，并由 Actor 持有各 Subscription 的 continuation。

当前确认的概念形态是：

```text
WorkPool
└── Entry(key, generation)
    ├── underlyingTask
    └── consumers
        ├── Consumer A -> continuation
        ├── Consumer B -> continuation
        └── Consumer C -> continuation
```

- `Task` 只负责执行实际工作，不直接承担多 Consumer 分发；
- 每次订阅产生一个 Pool 内唯一的 Consumer Id，并返回独立的 `WorkSubscription`；
- Subscription 使用单元素 `AsyncThrowingStream` 承载终值。Stream 在这里首先用于 async 等待、取消感知和 continuation 生命周期，并不把一次终值虚构成领域上的多值流；
- Work 完成后回到 Actor。Actor 核对 key 与 generation，先从 Pool 移除 Entry，再向全部仍存活的 continuation 发送成功或失败终值并结束 Stream；
- Consumer Task 取消或 Subscription 被终止时，通过 Stream termination 回到 Actor，只移除对应 Consumer；
- 取消和完成可能并发发生，因此 unsubscribe 与 continuation 结束必须幂等；
- 取消与完成采用 consumer-cancellation-wins-until-delivery：`WorkSubscription.value()` 的最终 cancellation check 是 delivery 线性化点；检查前已取消则该 Consumer 得到 `CancellationError`，即使结果已经缓冲，检查后才到达的取消不追溯改写已选择的终值；
- 只有最后一个 Consumer 离开时，Pool 才取消底层共享 Task 并移除 Entry；之后到达的旧完成事件由 generation 检查拒绝；
- Actor 不直接执行 Consumer 提供的任意 callback，避免调用方代码在 Pool 的隔离域中运行或产生同步重入。

这套 Subscription 首先冻结终值与取消语义。Network Progress、渐进式 Decode Preview 以及公开 `ImageTask.events` 的广播模型仍属于后续事件设计；首版不为了它们提前让通用 Work Pool 认识 UI、`ImageContainer` 或某种固定的领域 Event。

## 观测与 Profiler

可观测性是核心能力，不是后续附加日志。

Profiler 应能围绕一次 Load 观察缓存、排队、网络、解码、处理、工作合并和结果分发。具体事件结构尚未确定，但应遵守：

- 观测不能反向控制 Pipeline；
- 不为了观测引入公开 Task Registry 或 Attempt 模型；
- Cache 和 Network Provider 可以保留自己的更细粒度观测；
- 成功和失败结果都应能够关联回原始 ImageRequest。

## 展示层

- SwiftUI 和 UIKit 共享 ImageRequest、加载结果和 Consumer 生命周期语义。
- 默认展示只渲染 `container.image`；即使 Container 是 `animated`，没有播放扩展介入时也应稳定地停留在这张 Platform Image。
- 动画播放作为可选扩展接入。SwiftUI 可以使用 TimelineView；UIKit 可以使用 CADisplayLink。
- 同一个 Network Image 入口应接受任意受支持的图片格式，不要求调用方预先判断 GIF、WebP 或改用 `AnimatedNetworkImage` 一类的专用入口。
- 每个展示 Consumer 拥有自己的播放状态；播放器和播放进度不进入共享 Container 或缓存。
- 不为了动态图默认引入远端格式或播放器依赖，优先使用系统能力。
- placeholder、transition、View 级 content mode 和 View 圆角属于展示层。
- 如果圆角或裁切被烘焙进像素，则由 ImageProcessor 表达，并形成不同缓存结果；是否提供内置实现留待后续版本决定。
- 展示层不拥有一个可随时修改全局配置的 Pipeline；它接收已经配置完成的依赖。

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
- 在通用 Cache 协议中强制 TTL、TTI、LRU 或某一种淘汰策略；
- 在 `IrisNetworkProvider` 中提供 POST、HTTP body 或其他非 GET 请求语义；
- 允许普通 Request Modifier 改变内置 Provider 的 HTTP method；
- 自动分析、序列化或哈希任意 URLRequest 来推导网络合并关系；
- 将网络 Merge Key 自动复用为资源 signature、缓存 Key、Decode Key 或图片身份；
- 强制依赖 Latte 或其他远端图片库；
- 为架构图中的每个步骤制造对应协议。

## 仍待后续讨论

- 一级图片缓存与二级数据缓存的最小协议、Key、成本和观测事件；
- processed Platform Image 的缓存身份，以及不同 Pipeline 配置共享缓存时的隔离规则；
- Process 等尚未实施的下游工作合并 Key、阶段边界和 Consumer 状态机；
- Task Pool 的公平性、背压和动态优先级规则；
- Profiler 的事件模型与成本约束；
- `ImageAnimation`、animation source 与类型擦除的最终命名、可见性和细部 Swift API；其静态/动态领域语义及 Source/Session 并发边界已在 Decoding 方案冻结；
- Processor 作用于动态图片时的语义、缓存身份与不支持策略；
- 播放扩展的模块归属、生命周期和公共 API；
- Recipe 与 Decoder scope 在持久缓存 Key 中的规范编码、Processor identity 与最终图片身份的具体 Swift 表达；
- SwiftUI/UIKit 公共 API 的具体形状；
- 首版除 ImageIO、SVG 之外是否还内置其他 Decoder，以及内置哪些 Processor 与缓存实现。

这些问题仍是 Proposal 或 Unknown，不应在进入实施前被默认当作已经确认的 Requirement。
