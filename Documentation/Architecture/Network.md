# Network 技术架构

> 本文描述 Iris 当前已经冻结并实现的 Network 架构。它记录稳定边界、所有权和运行时合同，不再承担实施计划或待办清单。

相关文档：[总体架构](../../ARCHITECTURE.md) · [Work Pool 实施方案](../Implementation/WorkPool.md) · [Decoding 实施方案](../Implementation/Decoding.md)

## 职责边界

Network 只负责把一个 `URL` 转换成完整的 encoded byte response：

```text
URL
↓
ImageNetworkProvider.request(for:)
↓
ImageNetworkRequest
├── identity
└── cold operation
↓
ImageNetworkResponse
├── Data
└── URLResponse?
```

Provider 完整拥有请求准备、Identity、具体网络栈、执行、验证、转换和取消桥接。Network 不解释图片格式，也不拥有 Data Cache、Decode、Process 或 UI 语义。

当前稳定源码边界为：

```text
Sources/Iris/Network/
├── Domain/
│   ├── ImageNetworkRequest.swift
│   ├── ImageNetworkRequestIdentity.swift
│   └── ImageNetworkResponse.swift
├── ImageNetworkProvider.swift
└── IrisProvider/
    ├── IrisNetworkProvider.swift
    ├── IrisSessionTransport.swift
    └── IrisResponseCollector.swift
```

仓库中的 `NetworkStage` 是 Pipeline 尚未落地前的临时接线，用于验证 Work Pool 与 Decode 交接；它不属于最终 Network 架构，未来由 `ImagePipeline` 吸收。

## 公共 Provider

Network 只有一个公共替换边界：

```swift
public protocol ImageNetworkProvider: Sendable {
    func request(for url: URL) async throws -> ImageNetworkRequest
}
```

Provider 可以在 `request(for:)` 中异步获取 Token、添加 Header、签名或准备其他请求上下文，但必须返回一个冷 Request：方法返回前不能启动产生 Response 的真实工作。真实执行只能从 Request 的 operation 开始。

冷执行是 Provider 合同，不是类型系统能够证明的属性。默认实现和第三方适配器必须通过测试固定该行为。

Provider 的所有权包括：

- URL、Header、Token、签名与最终底层请求；
- Request Identity；
- URLSession、Alamofire、Actor Client 或第三方 SDK；
- 认证、重定向、Retry 和协议级行为；
- HTTP policy、解密、解压及 Response 转换；
- Swift Task cancellation 到底层工作的桥接；
- 在最接近字节累计的位置实施资源准入。

Iris 不再公开 RequestBuilder 或 Transport 协议。需要认证 GET、POST、自定义 Session/Delegate、私有协议或其他网络栈时，实现完整 `ImageNetworkProvider`。

## ImageNetworkRequest

`ImageNetworkRequest` 是 Iris 自有的闭包型、非泛型、可执行类型擦除值：

```swift
public struct ImageNetworkRequest: Sendable {
    public let identity: ImageNetworkRequestIdentity

    public init(
        identity: ImageNetworkRequestIdentity,
        operation: @escaping @Sendable () async throws -> ImageNetworkResponse
    )
}
```

创建 Request 不启动网络。operation 可以捕获 URLRequest、Session、配置或任意 Client，并在真正执行时建立底层请求。

执行方法保持 internal。外部 Provider 可以构造 Request，但普通调用方不能绕过 Pipeline-owned Work Pool 建立第二条执行路径。

Request 不是公共协议。当前编排只需要 Identity 和一次异步 Response operation；只有出现无法由闭包表达的事件模型、独立运行中控制生命周期，或 Pipeline 必须调用的新能力时才重新讨论协议化。

## ImageNetworkRequestIdentity

`ImageNetworkRequestIdentity` 是类型安全、进程内的 `Hashable` 擦除：

```swift
public struct ImageNetworkRequestIdentity: Hashable, Sendable {
    public init<Value: Hashable & Sendable>(_ value: Value)
    public static func unique() -> Self
}
```

两个 Identity 相等表示：在同一个 Pipeline-scoped Request Work Pool 内，通过这个配置完成的 Provider 执行时，可以安全共享同一份 Response。

Identity 合同：

- Provider 是 Identity 的唯一作者；
- equality 同时比较原始值的具体类型和值；
- equality 和 hash 在 Work Entry 生命周期内必须稳定；
- Identity 只服务当前进程中的进行中网络工作；
- 它不是 URL 哈希、资源 signature、Data Cache Key、Decode Identity 或最终图片缓存 Key；
- 无法稳定快照账号、Header、Cookie、认证或其他动态响应状态时，每次使用 `.unique()`；
- `.unique()` 仍进入 Work Pool，但不会加入其他工作；
- Iris 不分析 URLRequest，也不验证自定义 Provider 的 Identity 是否正确。

默认 Provider 使用完整 `URL` 的结构化相等性，因此 path、query 与 CDN 参数天然参与 Identity。

## ImageNetworkResponse

```swift
public struct ImageNetworkResponse: Sendable {
    public let data: Data
    public let urlResponse: URLResponse?
}
```

Response 表达 Provider 已完成策略处理后的完整 encoded bytes。空 Data 可以通过 Network，内容是否合法由 Decoder 判断。`URLResponse` 保留给 HTTP policy、Profiler 和诊断，不成为解码输入。

首版不公开 streaming、progressive response 或多事件模型。渐进式图片未来需要先冻结事件与缓存语义，不能通过提前协议化 Request 代替设计。

## Iris 默认实现

`IrisNetworkProvider` 是 Iris 内置的固定 GET 实现。它使用专有名称，避免把具体默认策略伪装成标准网络抽象。

默认语义：

- 输入完整 URL，保留 path 与 query；
- 固定 GET，不设置 body；
- 使用 `.reloadIgnoringLocalCacheData`；
- Session 不使用 URL Cache、Cookie Storage、Credential Storage 或 additional headers；
- 完整 URL 作为 Request Identity；
- HTTP status 接受 `200..<300`；
- 非 HTTP `URLResponse` 允许通过；
- 返回完整 Data 与原始 Response。

需要不同的请求或 Session 语义时实现完整 Provider，不局部替换 internal transport。

## Session Transport 与响应收集

```text
IrisNetworkProvider
└── IrisSessionTransport
    ├── configuration snapshot
    ├── owned URLSession
    └── IrisResponseCollector per task
        ├── task-specific URLSessionDataDelegate
        ├── bounded Data buffer
        └── one terminal continuation
```

`IrisSessionTransport` 与 `IrisResponseCollector` 都是 internal 默认实现，不是公共扩展点。

生命周期合同：

- Provider 长期持有 transport；
- Request operation 强捕获 transport，Provider 释放后存活 Request 仍可完成；
- 每个 URLSessionTask 独占一个 Collector，不存在 Session 级 Registry；
- Collector 在 task resume 前安装 continuation；
- URLSession 的串行 delegate queue 独占该请求的可变收集状态；
- Swift Task cancellation 取消对应 URLSessionTask；
- response、chunk、超限和 completion 的终态由同一个 Collector 交付；
- 当前没有确定性手动关闭的真实消费者，因此不提供 shutdown API。

## 响应字节准入

默认 transport 在字节累计阶段实施构造时冻结的单响应上限。当前默认值为：

```text
min(200 MiB, physicalMemory / 10)
```

稳定合同不是公式本身，而是默认值有限且为正，并由实际累计量最终裁决：

- 正 `expectedContentLength` 超限时提前拒绝；
- 缺失、chunked 或不准确的 Content-Length 仍按实际累计检查；
- 追加前执行无溢出的剩余容量判断；
- 恰好达到上限可以完成，多一个字节立即取消任务；
- 不按未验证的 Content-Length 预留同等巨大容量；
- 超限释放部分 buffer，不返回部分 Data；
- 超限 Response 不进入 HTTP policy 或下游 Decode；
- 该上限只约束单响应 Data，不代表精确 RSS、全 Pipeline 预算或背压。

自定义 Provider 负责在自己的字节物化边界实施等价保护。

## 合并、取消与下游交接

Request Work 合并发生在 Provider 完成 Request 准备之后、operation 真正执行之前：

```text
Consumer A ─ Request Identity K ─┐
                                  ├─ shared operation ─ ImageNetworkResponse
Consumer B ─ Request Identity K ─┘
```

- 每个 Consumer 都执行一次 `request(for:)`，因为 Identity 只能在请求上下文准备完成后确定；
- Identity 相等后才共享 operation；
- 一个 Consumer 取消只结束自己的 Subscription；
- 最后一个 Consumer 离开时，Work Pool 取消 operation 所在 Swift Task；
- operation 必须将 Task cancellation 桥接到底层 Client；
- 同 Identity 的新 generation 重新执行并产生新的 encoded snapshot；
- `.unique()` 使用相同的 Entry、generation、取消和交付机制，只是不与其他请求共享。

Network 成功后，Pipeline 为最终不可变 bytes 签发一次 `EncodedDataWorkIdentity`：

```text
ImageNetworkResponse
↓ Pipeline boundary
EncodedImageData
├── data
└── EncodedDataWorkIdentity
```

`EncodedDataWorkIdentity` 是一次进程内 snapshot 证明，不是 Request Identity、Cache Key 或内容摘要。它属于 Pipeline 与 Decoding 的交接，不由 Provider 创建。

## 错误模型

`IrisNetworkProvider.Error` 只承载默认 Provider 主动产生的错误：

- 非法 response byte limit；
- 缺失 response；
- Content-Length 或实际累计超限；
- 不可接受的 HTTP status。

URLSession、自定义 Client、认证、签名、解密和转换错误保持原始类型。当前 Consumer 主动取消由 Subscription 边界归一为 `CancellationError`；Provider 自己返回的 cancelled error 在 Consumer 仍存活时保持底层语义。

## 明确不属于当前架构

- 公共 RequestBuilder 或 Transport 插件体系；
- 内置 POST、body、上传或文件下载；
- Attempt 或 Iris-owned RetryPolicy；
- HTTP Cache 作为图片缓存核心；
- progress、metrics、streaming 或 progressive response 公共模型；
- 外部 cancel、suspend、resume 句柄；
- 自动刷新 Token 并重放；
- 自动序列化或哈希任意 URLRequest；
- 全局 Session、Provider、Registry 或 Request Pool；
- 跨并发响应的总内存预算、背压或内存压力协调。

重新打开 Network 公共边界需要真实证据：至少两个消费者需要独立复用同一请求准备或传输能力，或者现有闭包 Request 无法表达已经出现的必要生命周期。

## 已验证的不变量

当前自动化测试固定了以下行为：

- Request 准备保持冷执行；
- 完整 URL 形成默认 Identity；
- stable 与 unique Identity 的合并行为；
- Provider 释放后的 Request 生命周期；
- 2xx、非 2xx、空响应和非 HTTP response；
- Task cancellation 到 URLSessionTask 的桥接；
- Content-Length 与实际累计两条 byte admission 路径；
- 每请求 Collector 的隔离、有序累计和单次终态交付；
- Network Response 到 encoded snapshot 的交接。
