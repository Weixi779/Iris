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

网络自定义分为“请求构造”和“网络传输”两个可独立替换的能力。配置完成的 Network Provider（最终命名待定）组合这两个能力，并作为一个稳定依赖传入 Pipeline；当前不引入第三个 Attempt 层级。

### 请求构造

请求构造发生在每次加载期间，负责从 `URL` 和不可变的请求上下文异步生成最终 `URLRequest`：

- Iris 首版内置实现固定使用 GET，不提供 HTTP body；
- URL 中的完整 query 是资源地址的一部分，CDN 尺寸等参数无需额外抽象；
- 请求构造可以异步添加 Token、Header 和签名，也可以调整最终 URL；
- 图片资源的 signature 表达资源版本，不属于 HTTP 请求本身，也不会自动成为网络合并身份；
- 请求描述必须不可变、`Sendable`、可重复执行，不能持有已经消费过的流、Task 或其他一次性状态。

默认请求构造插槽不能修改 HTTP method 或注入 body。Iris 不提供一个表面上是 Request Modifier、实际上能够把内置 GET Provider 偷换成 POST 的入口，否则 POST 会不明确地继承 GET 的缓存、任务合并和失败语义。

### 网络传输

网络传输是长生命周期能力，负责：

- 持有 URLSession 与 URLSessionConfiguration；
- 持有 URLSessionDelegate，以及认证挑战、重定向和指标等会话行为；
- 执行已经构造完成的 URLRequest；
- 管理网络任务、Response、Data、Progress、Cancellation 和底层传输生命周期。

网络传输不解释 URL、Header、Token 或 Merge Key 的业务含义。只修改请求构造规则不应要求接管 URLSession；替换 Session / Delegate 也不应要求重写请求构造。

### 完整 Network Provider 替换

配置完成的 Network Provider 组合请求构造与网络传输。需要 POST、Moira、Alamofire、响应解密、特殊认证或私有协议的二次封装，可以替换其中一个能力或提供完整实现，并自行拥有超出 Iris 内置 GET 合同的请求与传输语义。

自定义 Provider 向 Iris 交付标准化的 encoded `Data` 后，结果重新进入统一的二级缓存、Decode、Process、一级缓存与 UI Pipeline。Iris 因此不原生承诺 POST，却不会封死非 GET 数据来源。

### 网络请求合并

网络任务合并发生在最终请求构造完成之后、Transport 真正开始执行之前。合并层位于 Transport 之上，因此替换 URLSession 或整个传输实现时仍可以复用 Iris 的 Consumer 分发、取消和优先级能力。

请求构造结果在概念上同时携带最终请求与一个可选 Merge Key；具体 Swift 类型和名称留到实施阶段决定。

- Iris 内置 GET 请求自动提供 Merge Key；具体组成和 Provider scope 尚待后续细化；
- 自定义请求默认不提供 Merge Key，因此绕过 Request Work Pool，独立执行；
- 自定义请求可以显式提供 Merge Key，从而加入 Iris 的网络工作合并；
- 不需要为“不合并”生成 UUID。没有 Key 本身就表示创建独立工作；
- Key 的生成责任属于请求构造侧，因为只有它知道 URL、Header、Token、Method 与 Body 对响应语义的影响；
- Transport 只消费最终请求，不推断或修改 Merge Key；
- Iris 不自动序列化或哈希任意 URLRequest 来推导合并关系。

两个 Merge Key 相等，表示两个同时进行的网络请求可以安全共享同一份响应 Data。这是一项由 Key 提供者承担的等价性承诺。Merge Key 只服务进行中的网络工作，不自动充当资源 signature、二级数据缓存 Key、Decode Key 或最终图片缓存 Key。

用户提供的资源 Id 或缓存 Key 不能自动授权 Iris 合并网络执行。自定义请求若希望合并，必须在请求构造边界明确提供 Merge Key。

### 不设计 Attempt

Iris 不提供 Attempt、RetryPolicy 或 RetryStrategy：

- UI 或上层封装收到失败结果及原始 ImageRequest 后，可以再次执行完整请求；
- 再次执行会重新检查缓存，并在满足内置 GET 合并条件时参与新一轮工作合并；
- 重试次数、退避、用户点击重试等属于调用方策略；
- 连接恢复、协议级重传等透明行为属于 Network Provider、URLSession 等底层传输实现。

同一个 ImageRequest 再次执行是一轮新的 Load，不是旧 Load 中公开可见的第二次 Attempt。

## Decode 与 Process

图像转换部分只保留两个有明确扩展意义的插槽：

```text
Encoded Data
    ↓ ImageDecoder
Image Container
    ↓ ImageProcessor(s)
Image Result
```

### ImageDecoder

ImageDecoder 负责将编码数据转换为能够承载静态或动态内容的图像结果。默认实现优先使用系统 ImageIO，并在非主线程执行。

Decoder 是公开、可替换的能力，以支持新的格式、特殊解码行为或第三方实现。

目标尺寸、scale、颜色空间等属于解码输入或上下文，可以帮助 ImageIO 在解码阶段直接 downsample，避免先解出完整大图。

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

如果 GIF、WebP、APNG 等资源只能成功解出一张 Platform Image，Container 仍可作为 `.poster` 返回；动画解析失败或能力缺失通过 Decoder 与 Profiler 的诊断表达，不再增加 `posterOnly` 之类的第三种公开状态。连 `image` 也无法得到时，才是解码失败。

解码扩展与播放扩展必须保持职责分离：

- Decoder 负责格式识别、Platform Image 解码，以及构造格式无关的 animation source；
- 播放扩展负责时钟、帧调度、播放生命周期和 UI 更新；
- Decoder 不认识具体 UI Target、播放器或时间轴；
- 播放器不认识 GIF、WebP、APNG 或具体 Decoder；
- 两者共同依赖 Core 中的 Container 契约，但彼此不形成依赖。

Container 不持有 `ImageRequest`、UI Target、播放器、Timer 或某个 Consumer 的播放进度。逻辑职责已经确定，是否拆成独立 Swift Package target 仍留到实施阶段决定。

### ImageProcessor

ImageProcessor 负责解码后的像素变换，例如缩放、裁切、圆角或滤镜。Processor 的身份需要能够参与缓存 Key，具体表达方式留到实施阶段。

动态图片与 Processor 的兼容性必须明确；不支持时不能静默退化为静态结果。

### 不设计 ImageRepresentation

当前没有独立消费者、生命周期或实现边界能够证明 ImageRepresentation / Representer 的必要性，因此不把它作为类型或 Pipeline 阶段。

最终缓存身份可以直接由资源身份、解码选项和 Processor 身份共同推导，不需要额外的 Representation 抽象。

## 任务合并、调度与优先级

这是 Iris 真正需要重点设计的核心区域。

- 同一份网络、解码或处理工作应能够按合适的阶段合并，而不是让每个 View 重复执行。
- 网络执行身份、原始数据身份与最终图片身份是三种不同语义，不能复用一个万能 Key：
  - 请求执行身份只服务正在执行的网络工作；内置 GET 由 Iris 自动生成，自定义请求必须显式提供，否则不参与 Request Pool；
  - 数据身份服务二级 `Data` 缓存及数据之后的复用，可以使用用户定制的 Key；
  - 图片身份服务最终 `PlatformImage` 缓存，需要包含数据、Decode 和 Processor 等结果语义。
- 用户提供的资源 Id 或缓存 Key 只能声明数据或图片身份，不能声明两个网络执行等价。
- 自定义 Network Provider，包括内部使用 POST 的实现，没有 Merge Key 时不参与 Iris 的网络任务合并；显式提供 Merge Key 时可以复用相同的 Work Pool。无论是否合并，它返回 Data 后都可参与下游缓存、Decode 和 Process 的共享工作。
- 合并后的工作需要向多个 Consumer 分发结果和进度。
- Consumer 可以独立取消；只有没有 Consumer 继续需要结果时，底层共享工作才应结束。
- 预取图片变为可见图片、或高优先级 Consumer 加入共享工作时，可能需要动态提升优先级；Consumer 离开后的具体降级策略尚未冻结。
- Task Pool 和调度器属于 Pipeline 内部闭环，不作为一个万能 `any TaskExecutor` 公开给调用方。
- 外部扩展的是 Network Provider、ImageDecoder、ImageProcessor 和 Cache 等领域协议，而不是越过 Pipeline 直接接管所有任务执行。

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
- 在内置 HTTP Provider 中提供 POST、HTTP body 或其他非 GET 请求语义；
- 允许普通 Request Modifier 改变内置 Provider 的 HTTP method；
- 自动分析、序列化或哈希任意 URLRequest 来推导网络合并关系；
- 将网络 Merge Key 自动复用为资源 signature、缓存 Key、Decode Key 或图片身份；
- 强制依赖 Latte 或其他远端图片库；
- 为架构图中的每个步骤制造对应协议。

## 仍待后续讨论

- 一级图片缓存与二级数据缓存的最小协议、Key、成本和观测事件；
- processed Platform Image 的缓存身份，以及不同 Pipeline 配置共享缓存时的隔离规则；
- 请求构造、网络传输和 Network Provider 的具体协议签名，以及 Merge Key 的 Swift 类型；
- 内置 GET Merge Key 的具体组成与 Provider scope；
- Decode、Process 等下游工作合并的 Key、阶段边界和 Consumer 状态机；
- Task Pool 的公平性、背压和动态优先级规则；
- Profiler 的事件模型与成本约束；
- `ImageAnimation`、animation source 与类型擦除的具体 Swift API；
- Processor 作用于动态图片时的语义、缓存身份与不支持策略；
- 播放扩展的模块归属、生命周期和公共 API；
- Decode Context 与 Processor identity 的最终表达；
- SwiftUI/UIKit 公共 API 的具体形状；
- 首版内置哪些 Decoder、Processor 与缓存实现。

这些问题仍是 Proposal 或 Unknown，不应在进入实施前被默认当作已经确认的 Requirement。
