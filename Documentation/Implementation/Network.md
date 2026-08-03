# Network 实施方案

> 状态：基础实现已完成并通过测试。当前已落地请求构造、默认 URLSession Transport、进行中请求合并和 encoded-byte 准入；Pipeline stage 仍是 internal，等待未来公开 `ImagePipeline` 组合。

相关文档：[当前架构方向](../../ARCHITECTURE.md) · [Work Pool 实施方案](WorkPool.md) · [Decoding 实施方案](Decoding.md)

## 模块边界

Network 位于单一 `Iris` target 的 `Sources/Iris/Network/` 目录。它只依赖 Foundation 与 internal Work Pool，不依赖 Decoding、`PlatformImage`、`ImageContainer`、Cache、Processor 或 UI。

```text
URL
↓
Request Builder
↓
Prepared Network Request
↓ optional Request Work Pool
Transport
↓
Provider Response (Data + URLResponse?)
↓ Pipeline binds one encoded-value work identity
Network Data Output
```

Provider 的终点是 encoded `Data`。Pipeline-scoped Network stage 再把最终 bytes 与一次进程内工作身份原子绑定；Data 的持久资源身份、解码方式和最终图片语义仍由后续编排决定。

## 首版范围

- 从 `URL` 异步构造最终 `URLRequest`；
- 内置固定 GET 的请求构造器；
- 请求构造阶段允许异步添加 Header、Token、签名或调整最终 URL；
- 独立替换 Request Builder 与 Transport；
- 提供基于 `URLSession` 的默认 Transport；
- 默认 Transport 对单个响应实施配置完成的 encoded-byte 上限，并在累计阶段取消超限任务；
- 使用可选 Request Work Identity 合并正在进行的网络工作；
- 支持每个 Consumer 独立取消；
- 返回原始 Data 与 URLResponse；
- 保留底层错误，不包装成全局 `ImageError`。

## 首版不做

- 内置 POST、HTTP body、上传或下载文件语义；
- Attempt、RetryPolicy 或退避；
- HTTP Cache 作为 Iris 缓存核心；
- Data Cache、Decode 或图片处理；
- Progress 广播；
- 自动刷新 Token 后重放请求；
- 自动序列化或哈希任意 `URLRequest`；
- 全局 URLSession、全局 Provider 或全局 Request Pool；
- 跨并发请求的总内存预算、内存压力联动或 Work Pool 背压；
- 允许普通 modifier 偷换内置 GET 的 method/body。

## 具体能力边界

### Prepared request

请求构造的结果同时携带最终执行描述和可选合并身份：

```swift
public struct PreparedImageRequest<Request: Sendable>: Sendable {
    public let request: Request
    public let workIdentity: RequestWorkIdentity?

    public init(request: Request, workIdentity: RequestWorkIdentity?)
}
```

`PreparedImageRequest` 是一次执行计划，不是图片资源模型，也不进入持久缓存。默认 HTTP Provider 的 `Request == URLRequest`；完整自定义 Provider 可以使用其他不可变、Sendable Request 类型。

### Request Builder

```swift
public protocol ImageRequestBuilder: Sendable {
    func request(for url: URL) async throws -> PreparedImageRequest<URLRequest>
}
```

- Builder 负责快照 URL、Header、Token、Method 与 Body 等请求级响应差异，并可随 Prepared Request 提供候选 Work Identity；
- 配置完成的 Provider 才是合并承诺的最终作者，因为只有它同时知道 Builder 与 Session/Delegate/Transport 的隐藏状态；
- Builder 必须在 Transport 开始前完成所有异步认证和签名；
- Builder 返回的值必须可重复执行，不持有已经消费的 stream、Task 或一次性 continuation；
- Builder 抛出的认证或构造错误直接结束本次 Load，不进入 Request Pool；
- Builder 自身可以是长期配置好的值，并持有异步 Token Provider 等依赖。

首版内置 Builder：

- 输入完整 URL，保留 query；
- 固定 `httpMethod = "GET"`；
- 不设置 body；
- 使用完整最终 URL 形成候选 Request Work Identity；只有与 Iris 自己创建的无隐式用户状态 Transport 组成默认 HTTP Provider 时，该候选值才会被保留；
- 不开放能改变 method/body 的 modifier；
- 不提供含糊的 Header/Token modifier。需要认证 Header 时实现自定义 Builder，由它同时返回正确 Identity 或明确禁用合并。

如果 Header 或认证身份会改变响应内容，扩展 Builder 必须把相应稳定语义纳入 Identity，或者返回 `nil` 禁止合并。Iris 不猜测 `Authorization`、Cookie 或任意自定义 Header 的业务含义。

### Request Work Identity

```swift
public struct RequestWorkIdentity: Hashable, Sendable {
    public init<Value: Hashable & Sendable>(_ value: Value)
}
```

以上表示一种类型安全的进程内 Hashable 擦除；实现不得把 `hashValue` 本身当作 equality 或持久值。

擦除后的 equality 必须同时比较原始值的动态类型和值；两个不同 Key 类型即使碰巧产生相同 hash，也不能相等。

被擦除值必须是请求语义的不可变 snapshot，其 equality/hash 在对应 Request Work Entry 生命周期内不能变化。`Hashable & Sendable` 的可变引用对象不自动满足该合同；Token、账号或配置会变化时，应捕获不泄漏秘密的 generation/scope 值，而不是直接持有可变 Provider 状态。

两个 Identity 相等表示：在同一个 Pipeline-scoped Request Work Pool 内，两次正在执行的请求可以安全共享完全相同的 `NetworkResponse`。

- Identity 只服务进行中的 Request Work Pool；
- 它不是资源 signature、Data Cache Key 或 Decode Identity；
- 内置 GET Key 使用完整最终 URL 的结构化相等性，不先转成哈希字符串；
- URL query 天然属于 URL，因此 CDN 的 `@200x200`、query size 等无需另建字段；
- 自定义 Builder 可以用自己的 Hashable & Sendable 值；
- `nil` 表示独立执行，不生成 UUID 占位；
- Iris 不从 `URLRequest` 自动推导 Identity。

每个 Pipeline 持有自己的 Request Work Pool，因此 Provider scope 首版由 Pipeline/Pool 实例隐含隔离，不重复写入每个 Key。同一个配置好的 Provider 可以注入多个 Pipeline，但它们默认不会跨 Pipeline 合并工作。

### Transport

```swift
public protocol ImageNetworkTransport: Sendable {
    func send(_ request: URLRequest) async throws -> ImageNetworkResponse
}

public struct ImageNetworkResponse: Sendable {
    public let data: Data
    public let urlResponse: URLResponse?

    public init(data: Data, urlResponse: URLResponse?)
}
```

Transport：

- 只消费已经准备完成的 URLRequest；
- 不读取原始 URL、Image Request 或 Merge Identity；
- 不决定缓存和解码；
- 负责底层任务生命周期、原始 Response、Data 与 cancellation；
- 原样抛出 `URLError`、认证挑战失败等底层错误；
- 不负责判断 HTTP status 是否为图片请求成功；
- 可以由 Alamofire 等 URLRequest/URLResponse 传输适配器实现。

默认 `URLSession` 实现是长生命周期引用类型，拥有配置完成的 Session 与内部 chunk delegate：

```text
URLSessionImageTransport
├── URLSession
├── URLSessionConfiguration（只在创建 Session 时使用）
├── internal URLSessionDataDelegate
└── delegate queue
```

它只接受 configuration snapshot、delegate queue 与不可变资源上限，由 Transport 创建并拥有 Session。配置在初始化后不热插拔；不提供外部现成 `URLSession` 或调用方 `URLSessionDelegate` 构造。

- Session 由 Transport 拥有；task 创建并登记与 shutdown 的 closed transition 在同一生命周期边界线性化，不能留下“系统已经完成、operation 尚未登记”的窗口；
- 显式 shutdown 是幂等终止操作：先拒绝新工作并完成所有已登记 operation，再取消任务和 invalidate Session；shutdown 后的新 send 明确失败，deinit 只做同一路径的兜底清理；
- 内部 Delegate 独占 response disposition、Data chunk、完成与取消桥接的回调所有权，并避免形成 Transport ↔ Session retain cycle；
- shutdown 不属于每次 Request，也不能由单个 Consumer 触发。

需要复用特殊 Session 行为、认证挑战、重定向、metrics 或第三方网络栈时，实现完整 `ImageNetworkTransport`。Iris 不用 Delegate proxy 猜测多个 owner 的回调组合语义，也不提供逐字节累计的大响应后备路径。

默认 Transport 还持有不可变的 `maximumResponseByteCount`。首版实现候选默认值为：

```text
min(200 MiB, physicalMemory / 10)
```

该候选值沿用当前 Nuke 对单响应下载累计 Data 的默认上限，足以先实施真实累计、取消与边界测试；发布前仍需用 Iris 的设备与并发 benchmark 校准具体数字。冻结的产品合同是“默认有限、正值、配置完成且按实际累计裁决”，不是必须永远等于这个候选公式。最终采用的值在 Transport 创建时求值并冻结，允许构造时改成另一个正整数，但默认路径不存在运行中热改或隐式 unlimited。它只约束**单个响应最终交付给 Provider 的累计 Data**，不宣称是精确 RSS 上限，也不解决多个并发响应的总内存。

准入必须发生在最接近字节累计的位置：

- 收到 response headers 后，正 `expectedContentLength` 若已超过上限就保守地提前取消；它只是提前拒绝路径，不能代替对实际累计量的检查；
- 无 `Content-Length`、chunked response、错误或恶意声明都必须按实际收到的字节累计；每次追加前使用无溢出的 `incomingCount > limit - accumulatedCount` 判断；
- 恰好等于上限允许完成，多一个字节立即取消底层 `URLSessionTask`、释放部分 buffer，并抛出明确的 response-too-large 错误；
- 不能按一个尚未验证的巨大 `Content-Length` 直接 reserve 同等容量；
- 默认实现必须使用能够逐步观察字节的 URLSession streaming/delegate 路径，不能先由 convenience API 物化完整 Data 再检查；
- 超限失败不返回部分 Data，也不会进入 HTTP policy、创建 `EncodedDataWorkIdentity` 或启动 Decode。

自定义 Transport 或完整 Provider 负责自己在累计边界实施适合其协议的限制。首版 Iris 不在 Pipeline 对它们返回的完整 `Data` 再增加一个貌似通用的 admission：这种事后检查最多只能拒绝结果，无法消除已经发生的内存峰值。因而本节的流式资源安全保证只属于默认 URLSession Transport，不伪装成对任意扩展都有效的全局保护。

Iris 自己创建的默认 Session 使用无隐式用户状态的固定配置：

- 以 `.ephemeral` 为基线；
- `httpCookieStorage = nil` 且 `httpShouldSetCookies = false`；
- `httpCookieAcceptPolicy = .never`；
- `urlCredentialStorage = nil`；
- `urlCache = nil`，并使用不读取本地 URL Cache 的 request cache policy；
- `httpAdditionalHeaders = nil`，不注册自定义 `URLProtocol`；
- 最终 URLRequest 明确使用 `.reloadIgnoringLocalCacheData`，不使用会要求 CDN/代理重新验证的 `.reloadIgnoringLocalAndRemoteCacheData`；
- 内部 Delegate 只实现 Iris 的响应准入、chunk 累计、完成与取消桥接，其他认证、重定向和 server trust 行为使用系统默认值；不提供 HTTP credential、client certificate，不修改 redirect request 或 cached response；
- 配置在 Session 创建后不可热修改。

这些限制不是宣称“相同 URL 永远返回相同内容”，而是消除 Builder 看不到、却可能让两个并发请求产生不同结果的客户端隐式状态。只有这套默认组合自动启用完整最终 URL 合并。

需要外部 `URLSession`、自定义认证/重定向 Delegate、Cookie/Credential Storage、Session additional headers、自定义 `URLProtocol`，或其他隐藏响应状态时，调用方实现完整 `ImageNetworkTransport`。自定义 Transport 的 convenience 组合默认禁用 URL-only 自动合并；要重新启用合并，配置者必须在完整 Provider 边界显式提供能够快照全部响应差异的 `RequestWorkIdentity`。动态状态无法稳定快照时必须返回 `nil`。

默认执行行为：

- Iris-owned 默认路径使用内部 `URLSessionDataDelegate` 按 Data chunk 累计；
- Swift Task cancellation 必须传递到底层 URLSessionTask；
- 返回 URLSession 提供的原始 URLResponse，不在 Transport 内固定 HTTP status policy；
- 不启用 Iris 自己的 Retry；URLSession 的协议级透明行为保持有效。

## 配置完成的 Provider

`ImageNetworkProvider` 是可完整替换的两阶段能力。关联的 Request 类型允许 HTTP 实现使用 URLRequest，也允许 Moira 或私有协议使用自己的不可变执行描述：

```swift
public protocol ImageNetworkProvider: Sendable {
    associatedtype Request: Sendable

    func request(for url: URL) async throws -> PreparedImageRequest<Request>
    func response(for request: Request) async throws -> ImageNetworkResponse
}
```

Iris 提供默认 HTTP Provider，它组合 `ImageRequestBuilder` 与 `ImageNetworkTransport`，并在 Transport 返回原始 response 后执行内置 HTTP policy：

- HTTP status 接受 `200..<300`，否则抛出保留 status code 与 URLResponse 的错误；
- 非 HTTP URLResponse 允许通过；
- 空 Data 允许通过，后续内容解释不属于 Network；
- Builder 与 Transport 可以分别替换。

默认 HTTP Provider 对 Request Builder 给出的候选 Work Identity 再施加一次 Transport safety policy。构造矩阵冻结为：

| Request Builder | Transport | 最终 Request Work Identity |
| --- | --- | --- |
| 内置 GET Builder | Iris-owned stateless Transport | 保留完整最终 URL 候选 Identity |
| 自定义 Builder | Iris-owned stateless Transport | 保留 Builder 显式给出的候选 Identity；Builder 返回 `nil` 时仍为 `nil` |
| 任意 Builder | 任意自定义 Transport 的 convenience | 一律收窄为 `nil` |
| 完整自定义 Provider | Provider 自己选择的 Transport | Provider 对最终 Identity 承担全部承诺 |

Iris-owned stateless Transport 的意义是 Transport 一侧已经没有 Builder 看不到的响应差异，因此自定义 Builder 对 URL、Header、Token 等显式状态给出的 snapshot 可以保留。Iris 不读取或哈希自定义 Transport 内部的 Session configuration、Delegate、Cookie jar 等状态来猜测安全性；需要在这些路径恢复合并时，必须升级到完整 Provider，由其 `request(for:)` 明确给出 Identity。

这项收窄只会造成少合并，不会改变实际请求。Transport 仍不读取或修改 Work Identity。

自定义 Provider 可以完全不使用 URLRequest、URLSession 或 URLResponse，但仍必须返回标准 `ImageNetworkResponse`；没有 URLResponse 时令 `urlResponse == nil`。

Pipeline 初始化时把配置好的 Provider 擦除一次为 internal `AnyImageNetworkProvider`，不让 `ImagePipeline` 泛型化。擦除保留 Provider 自己的 Request 类型配对，外部不能把一个 Provider 准备的 Request 交给另一个 Provider 执行。

Pipeline-scoped Network stage 持有 erased Provider 与 Request Work Pool，只做编排：

```text
build request
→ workIdentity == nil ? direct send : requestPool.subscribe
→ Provider 产出最终 Data 后创建一次 EncodedDataWorkIdentity
→ 原子发布 NetworkDataOutput
```

Work Pool 不属于 Provider。Provider 只拥有请求构造与执行依赖；Pipeline 拥有合并域和 Consumer 生命周期。

## 合并与取消时序

Request 构造一定先于合并，因为最终身份只能由 Provider 的 request 阶段判断：

```text
Consumer A ─ request ─ identity K ─┐
                                   ├─ Request Work K ─ Provider response ─ NetworkDataOutput
Consumer B ─ request ─ identity K ─┘
```

- 每个 Consumer 都重新执行 Provider request；默认 HTTP Provider 因此会重新运行 Builder，以获取当下 Token/签名并形成真实 Identity；
- Identity 相等后才共享 Provider response 工作；
- 取消 A 只结束 A 的 Subscription；
- B 仍存在时底层工作继续；默认 HTTP 路径中的 URLSessionTask 也继续；
- 最后一个 Consumer 离开时 Work Pool 取消执行 Provider response 的 Task；
- 同 Key 新请求在旧工作被移除后创建新 generation；
- `NetworkDataOutput` 在共享 operation 内只构造一次，因此 A、B 得到相同的 `EncodedDataWorkIdentity`；不能在各 Consumer 收到裸 Data 后分别包装。

无 Identity 时：

```text
request → direct provider response
```

此路径的 cancellation 由调用者 Task 直接传给 Provider，不建立临时 Pool Entry。成功得到最终 Data 时同样只为这次输出创建一次新的 `EncodedDataWorkIdentity`。Network stage 在调用方 Task 已取消时统一抛出 `CancellationError`；Provider 自行产生的底层 cancelled 错误在调用方仍存活时保持原样。

## 与 Decoding 的唯一交接

Provider 的公共返回值保持简单；Pipeline 在 Provider 的解密、解压或其他响应转换全部完成、即将把最终 encoded bytes 交给 Decoder 时，建立 internal 交接值：

```text
NetworkDataOutput
├── encodedData: EncodedImageData
│   ├── data
│   └── workIdentity: EncodedDataWorkIdentity
└── urlResponse?
```

`EncodedDataWorkIdentity` 是对“这一次共享 producer 已经交付同一份最终不可变 bytes”的进程内证明，不是 URL、资源身份、内容摘要或持久缓存 Key。新 Request Work generation 即使 Request Identity 相同，也必须创建新 token。Identity 相等允许下游 Decode Work 合并；Identity 不等不表示 bytes 必然不同。

该 token 与 Data 必须作为一个不可拆分的值发布并共同保持生命周期，不建立全局 Registry。`urlResponse` 留给 HTTP policy、Profiler 或诊断，不成为 Decoder 输入。类型放在单一 target 的 Pipeline/data-stage 目录，不要求 Network 与 Decoding 形成 target 依赖。

## 错误语义

错误保持来源可辨别：

- Builder 错误：请求无法形成，例如 Token 或签名失败；
- Transport 错误：URLSession、连接、取消或自定义传输失败；
- Transport 已关闭错误：显式 shutdown 后提交的新工作立即失败，不创建底层 task；
- Response admission 错误：默认 Transport 在累计 Data 时超过配置上限，保留 limit、已接收或即将追加的字节信息，但不携带部分 Data；
- HTTP 状态错误：默认 HTTP Provider 收到不可接受的 HTTP response；
- `CancellationError`：当前 Consumer 主动取消，由 Subscription 边界归一；
- Transport 在 Consumer 仍存活时自行返回的 `URLError.cancelled` 保留为底层错误；
- Data 内容无效不是 Network 错误，由 Decoding 判断。

首版不建立一个吞掉底层信息的统一错误 enum。Pipeline 未来可以为 UI 结果增加领域映射，同时保留 underlying error。

## 测试方案

### Request Builder

- 内置请求固定为 GET 且 body 为 nil；
- 完整 URL 与 query 保留；
- 相同最终 URL 产生相等 Identity；
- 不同 CDN/query URL 不合并；
- 异步 Token 构造发生在合并前；
- 会改变响应的认证上下文能够进入自定义 Identity；
- 自定义 Builder 可以显式返回 nil；
- 自定义 Builder 与 Iris-owned stateless Transport 组合时保留其显式候选 Identity；
- 自定义 Builder 与 Iris-owned stateless Transport 组合时，`nil` 候选仍然不合并；
- 内置 GET 与 Iris-owned stateless Transport 才自动按完整最终 URL 合并；
- 自定义 Transport 的便利组合默认返回 nil Identity；
- 完整自定义 Provider 只有显式快照所有响应差异后才允许恢复合并。

### Provider 与 Request Work Pool

- 相同 Identity 的并发请求只调用一次 Provider response；
- 不同 Identity 并行执行；
- nil Identity 每次独立执行；
- 一个 Consumer 取消不取消其他 Consumer；
- 最后一个 Consumer 取消会取消 Provider response Task；
- 相同 URL 但不同自定义 Identity 不合并；
- Provider request（默认路径中的 Builder）失败不会创建 Pool Entry；
- 同一 Request Work 的全部 Consumer 得到相同 Encoded Data Work Identity；
- 同一 Request Identity 的新 generation 得到新的 Encoded Data Work Identity；
- nil Identity 的两次独立执行不会凭 URL 偶然共享 Encoded Data Work Identity。

### URLSession Transport 与默认 HTTP Provider

- 通过专用测试 configuration 注册 `URLProtocol`，返回确定 Data/Response 且不访问公网；
- Transport 返回完整 Data 与原始 URLResponse；
- 默认 response byte limit 是有限正值，并在 Transport 创建后不可热改；
- `Content-Length` 超限会提前取消，但合法或缺失的声明仍由实际累计量最终裁决；
- 无 `Content-Length`/chunked response 在恰好达到 limit 时成功，下一个字节到达时取消底层任务并且不返回部分 Data；
- 欺骗性的较小 `Content-Length` 不能绕过实际累计检查，欺骗性的巨大值不会触发无界 reserve；
- response-too-large 不创建 Encoded Data Work Identity，也不启动 Decode；
- 默认 HTTP Provider 接受 2xx，并对非 2xx 抛出保留 response 的错误；
- URLError 原因不丢失；
- Task 取消能够到达 URLProtocol/URLSessionTask；
- shutdown 与 task 创建登记线性化；即使关闭发生在登记之后、continuation 安装之前，已登记工作也必须确定完成而不悬挂；
- shutdown 后的新 send 明确失败，重复 shutdown 不产生新副作用；
- 默认 stateless Session 的 configuration snapshot 不使用 Cookie Storage、Credential Storage 或 URL Cache；
- 默认 Session 不设置 additional headers 或自定义 URLProtocol；
- 需要自定义 Session/Delegate 行为时必须实现完整 Transport，convenience 组合不会自动获得 URL-only Identity。

测试不依赖真实服务器、sleep 或执行顺序。

## 实施顺序

1. 定义 response、generic prepared request 与 Request Work Identity；
2. 定义完整 Provider 协议及一次关联 Request 类型擦除；
3. 定义 HTTP Builder/Transport 能力和内置 GET Builder；
4. 以候选默认值实现带累计字节准入和取消桥接的 URLSession Transport，再实现默认 HTTP response policy；
5. 实现 Pipeline-scoped Network stage 并接入 Request Work Pool；
6. 用 mock Provider 验证合并、独立取消与完整替换；
7. 用 URLProtocol 验证默认 HTTP 路径，并在稳定默认值前完成设备与并发 benchmark 校准。

Network 完成不依赖 Decoding 完成。它的验收终点是 Provider 可靠地产生 `ImageNetworkResponse`，并由 Pipeline Network stage 原子地产生 `NetworkDataOutput`。

## 本轮保留的问题

- Progress 与 URLSessionTask metrics 的事件模型；
- 动态 priority 如何同步给已经运行的 URLSessionTask；
- Pipeline 是否需要暴露 response metadata 给 Profiler；
- 非 GET Provider 是否需要未来独立产品，而不是扩充内置 Builder；
- 是否需要跨并发响应的 Pipeline 总预算、内存压力联动与背压。

这些问题不阻塞首版 GET、单响应有限准入、Transport 替换与 Request Work 合并。
