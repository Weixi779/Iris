# Presentation / Animation 实施方案

> 状态：首个 checkpoint 已落地，并已按依赖成本拆分为通用静态展示 `IrisPresentation` 与可选播放扩展 `IrisAnimation`。

相关文档：[总体架构](../../ARCHITECTURE.md) · [Pipeline 技术架构](../Architecture/Pipeline.md) · [Decoding 实施方案](Decoding.md)

`IrisPresentation` 单向依赖无 UI 的 `Iris`，拥有 URL/point-target 解析、加载替换与取消、通用 Renderer 边界和默认静态 UIKit/SwiftUI 展示。`IrisAnimation` 同时依赖 `Iris` 与 `IrisPresentation`，拥有 Timeline、Player、animated Renderer 和平台播放生命周期。两者都不依赖 `IrisCache`；缓存能力已经封装在调用方交付的 `ImagePipeline` 中。

## 边界

`IrisPresentation` 保存 URL/point-target 意图或接收已解析的 `ImageRequest`，再通过配置完成的 `ImagePipeline` 取得 `ImageContainer`：

```text
“URL + point target + UI environment” / resolved ImageRequest
→ resolved ImageRequest
→ ImagePipeline.image(for:)
→ ImageContainer
→ Platform Presentation
```

`IrisPresentation` 负责：

- 同一展示目标上的请求替换、取消和迟到结果隔离；
- 立即展示 `container.image`；
- 把 UIKit/SwiftUI 生命周期转换为明确的加载状态；
- 定义动画扩展复用的 UIKit/SwiftUI Renderer 接口与 Host。

`IrisAnimation` 在调用方选择 animated Renderer 时为包含动画的结果创建独立 FrameReader，把平台 active 生命周期转换为播放状态，并更新当前平台图片。两个展示 target 都不解释缓存来源、Decoder、GIF/WebP/APNG 等具体格式，也不参与 Pipeline Work 合并。Pipeline 成功交付 `ImageContainer` 后，后续播放失败不能反向改写这次 Load 的终值。

## 动画时间线

`ImageAnimation` 保存不可变的帧时长和循环规则，Player 依据它建立绝对 Timeline，掉帧时可以直接确定目标帧。

领域签名为：

```swift
public struct ImageAnimation: Sendable {
    public let frameDurations: [Duration]
    public let repetition: ImageAnimationRepetition
    public let estimatedRetainedByteCount: Int?
    public var frameCount: Int { get }

    public init(
        frameDurations: [Duration],
        repetition: ImageAnimationRepetition,
        estimatedRetainedByteCount: Int? = nil,
        estimatedDecodedByteCount: (Int) -> Int? = { _ in nil },
        makeFrameReader: @escaping @Sendable () -> any ImageFrameReader
    ) throws

    public func estimatedDecodedByteCount(at index: Int) -> Int?
    public func makeFrameReader() -> any ImageFrameReader
}

public protocol ImageFrameReader: Actor {
    func frame(at index: Int) async throws -> PlatformImage
}
```

- `frameCount` 由 `frameDurations.count` 得到，不保留两份可能冲突的事实；
- `ImageAnimation` 校验至少两帧、时长均为正值且总时长可安全表达，并对每个有效索引读取一次成本估算；
- 默认 `ImageDecoder` 在构造动画前由配置中的 `maximumAnimationFrameCount` 执行 metadata 准入，默认上限为 4,096 且配置值必须大于零；
- 默认 Decoder 在分配 durations 等 O(n) metadata 容器前拒绝超限帧数，逐帧 metadata 扫描期间检查 Task cancellation，且不保留 ImageIO property dictionary；自定义 Decoder 为自己生成的动画校验帧数和像素；
- `IrisAnimation` 只消费已准入的时间线，不二次扫描 metadata，也不用网络字节上限代替帧数准入；
- 构造时提供的非空帧成本必须大于零，`nil` 表示无法可靠估算。后续 `estimatedDecodedByteCount(at:)` 查询读取构造时记录的成本；
- cost 是预取调度与保留的启发式预算，不是资源安全上限；真正的像素准入仍由 Decoder policy 负责；
- `ImageFrameReader.frame(at:)` 跨 actor 直接交付已解码的 `PlatformImage`；
- GIF 和动态 WebP 先读取帧元数据，各自的 FrameReader 按需解码像素。每帧保留成本按输出画布的 `width × height × 4` 估算，溢出时返回 `nil`；
- `container.image` 是立即可展示图片，但公共合同不保证它等于动画第零帧，因此正式播放仍必须向 FrameReader 请求 frame 0。

这是动画播放本身所需的 Core 领域签名调整。它不引入新的 Pipeline Stage、Descriptor 公共类型或格式专用接口。

## 所有权

```mermaid
flowchart TD
    Pipeline["configured ImagePipeline"] --> Container["ImageContainer"]
    Container --> Image["immediate PlatformImage"]
    Container -->|"animation present"| Animation["shareable ImageAnimation"]

    UIKitHost["IrisPresentation UIKit Host + Load Token"] --> UIKitRenderer["IrisAnimation animated Renderer"]
    SwiftUIHost["IrisPresentation SwiftUI Loader + Load Token"] --> SwiftUIRenderer["IrisAnimation animated Renderer"]
    UIKitRenderer --> UIKitPlayer["Player instance"]
    SwiftUIRenderer --> SwiftUIPlayer["Player instance"]

    Animation --> UIKitReader["independent FrameReader"]
    Animation --> SwiftUIReader["independent FrameReader"]
    UIKitReader --> UIKitPlayer
    SwiftUIReader --> SwiftUIPlayer
    UIKitPlayer --> FramePool["shared ImageAnimationFramePool"]
    SwiftUIPlayer --> FramePool

    DisplayLink["CADisplayLink"] --> UIKitPlayer
    TimelineView["TimelineView"] --> SwiftUIPlayer
    UIKitPlayer --> UIKitOutput["UIKit image update"]
    SwiftUIPlayer --> SwiftUIOutput["SwiftUI state update"]
```

- Container 与 ImageAnimation 可以被共享；它们不持有 Timer、当前帧或播放进度；
- `ImageAnimation` 的副本共享一个进程内实例身份，重新构造时获得新身份。SwiftUI 动画 Renderer 用它判断是否重建 Presentation Model，帧池用它判断哪些 Player 在播放同一个动画；
- 每个实际展示 Consumer 独占一个 Player；
- 每个 Player 从 ImageAnimation 创建自己的 `ImageFrameReader`；
- `IrisPresentation` 的加载 Token 与 `IrisAnimation` 的 Player/帧 Token 都属于展示实例，不进入 Pipeline 或 Cache；
- UIKit 与 SwiftUI 共享 Player 实现，不共享平台生命周期对象。

`ImageContainer`、`PlatformImage` 与 ImageAnimation/FrameReader 合同保留在 `Iris`，因此第三方 Decoder 不需要依赖展示 target。加载 Token、请求解析、Host 和通用 Renderer 接口属于 `IrisPresentation`；Player、Timeline、animated Renderer、帧 Token 与播放生命周期属于 `IrisAnimation`。

## 公共展示入口

静态与动态内容使用同一个 `NetworkImageView` / `NetworkImage` 入口。调用方可以为任意 URL 长期使用动画 Renderer，不需要预先判断格式。

UIKit 公共形态：

```swift
@MainActor
public protocol ImageViewRendering: AnyObject {
    var contentView: UIView { get }

    func display(_ container: ImageContainer)
    func reset()
}

@MainActor
public final class NetworkImageView: UIView {
    public convenience init(pipeline: ImagePipeline)

    public convenience init(
        pipeline: ImagePipeline,
        placeholderView: UIView?,
        failureView: (@MainActor (any Error, (@MainActor () -> Void)?) -> UIView)? = nil
    )

    public convenience init(
        pipeline: ImagePipeline,
        renderer: some ImageViewRendering
    )

    public init(
        pipeline: ImagePipeline,
        renderer: some ImageViewRendering,
        placeholderView: UIView?,
        failureView: (@MainActor (any Error, (@MainActor () -> Void)?) -> UIView)? = nil
    )

    public func setImage(with url: URL?, target: CGSize? = nil)
    public func setImage(_ request: ImageRequest?)
    public func cancelImageRequest()
    public func reset()
}
```

SwiftUI 公共形态：

```swift
@MainActor
public protocol NetworkImageRendering {
    associatedtype Content: View

    @ViewBuilder
    func content(for container: ImageContainer) -> Content
}

@MainActor
public struct NetworkImage<Renderer: NetworkImageRendering>: View {
    public init(
        _ url: URL?,
        target: CGSize? = nil,
        pipeline: ImagePipeline,
        renderer: Renderer
    )

    public init(
        request: ImageRequest?,
        pipeline: ImagePipeline,
        renderer: Renderer
    )

    public init<Placeholder: View, Failure: View>(
        _ url: URL?,
        target: CGSize? = nil,
        pipeline: ImagePipeline,
        renderer: Renderer,
        @ViewBuilder placeholder: @escaping @MainActor () -> Placeholder,
        @ViewBuilder failure: @escaping @MainActor (any Error, (@MainActor () -> Void)?) -> Failure
    )

    public init<Placeholder: View, Failure: View>(
        request: ImageRequest?,
        pipeline: ImagePipeline,
        renderer: Renderer,
        @ViewBuilder placeholder: @escaping @MainActor () -> Placeholder,
        @ViewBuilder failure: @escaping @MainActor (any Error, (@MainActor () -> Void)?) -> Failure
    )
}

public extension NetworkImage where Renderer == StaticNetworkImageRenderer {
    init(_ url: URL?, target: CGSize? = nil, pipeline: ImagePipeline)
    init(request: ImageRequest?, pipeline: ImagePipeline)

    init<Placeholder: View, Failure: View>(
        _ url: URL?,
        target: CGSize? = nil,
        pipeline: ImagePipeline,
        @ViewBuilder placeholder: @escaping @MainActor () -> Placeholder,
        @ViewBuilder failure: @escaping @MainActor (any Error, (@MainActor () -> Void)?) -> Failure
    )

    init<Placeholder: View, Failure: View>(
        request: ImageRequest?,
        pipeline: ImagePipeline,
        @ViewBuilder placeholder: @escaping @MainActor () -> Placeholder,
        @ViewBuilder failure: @escaping @MainActor (any Error, (@MainActor () -> Void)?) -> Failure
    )
}
```

两端省略 `renderer` 时使用内置静态 Renderer，仍可传入自定义占位和失败内容。SwiftUI 的两个 `@ViewBuilder` 均可返回 `EmptyView`。UIKit 的 `placeholderView` 可传 `nil`，`failureView` 可省略。

导入 `IrisAnimation` 后，内置动画能力通过可直接构造的 Renderer 接入，不要求调用方实现 Player：

```swift
@MainActor
public final class AnimatedImageViewRenderer: NSObject, ImageViewRendering {
    public var playsAnimation: Bool

    public init(
        playsAnimation: Bool = true,
        prefetchByteLimit: UInt = 16 * 1024 * 1024
    )
}

@MainActor
public struct AnimatedNetworkImageRenderer: NetworkImageRendering {
    public init(
        playsAnimation: Bool = true,
        prefetchByteLimit: UInt = 16 * 1024 * 1024
    )
}
```

- `playsAnimation` 表达调用方意图，不是 Player 当前是否正在 tick 的状态；`false` 保留当前图片，`true` 在 active 时按动画的 repetition 播放；
- UIKit 属性变化直接同步给当前 Player；SwiftUI Renderer 值变化同步给其 Presentation Model，不重新加载图片；
- `prefetchByteLimit == 0` 关闭预取，只保留当前展示图片；
- Player 仍是 internal 实现细节，调用方不需要也不能绕过 Renderer 直接驱动它。

`IrisPresentation` 两端都提供默认静态 Renderer 的便利初始化；`IrisAnimation` 的 Renderer 也遵守同一通用边界，收到 `animation == nil` 的容器时正常静态展示。首个 checkpoint 由两个 target 的内置实现共同验证 Renderer 是静态与动画展示共享的替换边界；Player 自身不抽协议。

Pipeline 在 Host 构造时注入并保持不变。首个 checkpoint 不增加全局 Pipeline、Environment Pipeline、自动 View 尺寸测量或运行中热换配置。

### URL 意图与 displayScale

Core `ImageRequest` 是已解析的 Pipeline 请求：保存可选的最终 `pixelTarget`、独立的 `displayScale` 与有序 `processors`，不保存 point target，也不猜测屏幕或 UI 环境。`ImageRequest(url:)` 是无 pixel target 的确定性 convenience，表示保留原始像素并以 `@1x` 构造 PlatformImage。

Presentation 的 URL convenience 保存 `URL + optional point target` 意图，由具体展示环境解析 scale 后再构造 Core Request：

- 内部先将 URL 意图解析为 `.none`、`.deferred`、`.resolved(ImageRequest)` 或 `.failed(PresentationRequestError)`；只有 `.resolved` 产生 `PresentationLoadIdentity` 并进入 Pipeline，未校验的 `CGSize` / `CGFloat` 不直接成为 Load Identity；
- `.none` 执行 reset；`.deferred` 保留 URL/target 意图，但会取消旧 Load、reset 当前 Renderer 并清空旧图，在有效 environment scale 出现前不创建 Load Token 或调用 Pipeline；若安装 animated Renderer，它在 reset 时停止自己的 Player；
- UIKit 从 Host View 所在 window 的 Trait Environment 读取 `displayScale`；detached URL intent 延迟 Load，进入具体 window 时重新解析，之后 trait scale 变化会形成新的 resolved Request；播放 active 状态由 `IrisAnimation` Renderer 自己从其 content view 的 window/scene 生命周期取得；
- SwiftUI initializer 只保存 URL/target 意图，View body 取得 `EnvironmentValues.displayScale` 后才形成 resolved Request，不在 Environment 注入前提前猜测；
- `IrisPresentation` 逐边以 `ceil(target × displayScale)` 解析正整数 pixel target。target 非法或乘法溢出时清空旧图并进入 `.failed`。UIKit 和 SwiftUI 都在调用 Pipeline 前结束解析，并将错误交给调用方的失败内容，此时 `retry` 为 `nil`。
- 相同的确定性解析错误不自动循环重试；URL、target 或有效 environment scale 变化时重新执行纯解析，解析成功后才启动 Load；
- scale 变化会改变 resolved pixel target、`request.displayScale` 与 Presentation Load Identity，因此重新加载正确像素结果；
- 显式 `ImageRequest` overload 将调用方给定的 pixel target 与 display scale 视为已解析事实，不随 UI scale 变化重写；
- 不读取全局 main screen、focus screen、thread-local current trait，也不在 Pipeline 中安装动态 scale provider。

## 加载生命周期

已解析请求在 `DefaultImageCaches` 的一级缓存中命中完整 `ImageContainer` 时，两端在进入异步加载前直接展示成功内容。UIKit 在绑定时读取，SwiftUI 在为当前请求身份创建 Loader 时读取。首绘未命中时，异步 Pipeline 会重新检查一级缓存，以便接收两次读取之间写入的结果。自定义 Store 只由异步加载路径读取。

UIKit 与 SwiftUI 各自维护加载状态，并遵循相同的请求切换顺序。

```text
new request
→ replace Load Token
→ cancel old Task
→ reset old Renderer
→ start pipeline.image(for:)
→ completion checks Task cancellation + exact Token
→ only current result may update UI
```

- 两端使用相同的 `PresentationLoadIdentity = ObjectIdentifier(pipeline) + request.url + request.pixelTarget + request.displayScale + request.processorIdentifiers`；同 URL 改变加工链也会重新 Load。它不是 Network Work Identity 或 Cache Key；
- Loader 分开保存 requested Identity 与 execution state；相同 Identity 只在当前仍为 loading 或已成功交付时幂等，已 canceled/failed 的 execution 再次进入则创建新 Token 并重启；
- Task cancellation 用于释放资源；Token 相等才是结果仍有权更新该展示目标的证明；
- Token 使用私有引用身份，不使用可溢出的计数器，也不成为 Work Identity；
- UIKit 在 resolved Request 改变，或 canceled/failed 的相同 Request 再次设置时创建新 Token；`nil` 代表 reset；
- SwiftUI 使用 resolved Identity 和显式重试标识控制 `.task(id:)`，Loader 内仍以当前 Token 校验返回结果。
- 新 execution 启动前清空旧展示。UIKit 调用 Renderer 的 `reset()`。SwiftUI 清空 Loader 的 Container，使旧 content 退出层级并显示调用方提供的占位。animated Renderer 随旧 content 释放自己的 Model 和 Player；
- UIKit 和 SwiftUI 都把失败内容交给调用方。已经解析的请求失败时，重试动作绑定该次失败，首次调用后恢复占位并执行同一 resolved Request。UIKit 由 Binding 启动新 Task，SwiftUI 重新执行原有的 view task。解析失败时只提供错误，取消时显示占位。
- Pipeline 在 Host 生命周期内不变；Client 或账号 scope 改变时，Host 必须改用新的配置完成 Pipeline；`ObjectIdentifier(pipeline)` 只形成新的 Presentation Load Identity，不承担缓存隔离。若相同 URL 在新旧 scope 下不能产生可互换的 encoded bytes 或最终图片，新 Pipeline 还必须为对应的 Image/Data Cache 使用稳定 scope-namespaced Key，或使用独立物理 Store/keyspace；仅创建新的 Cache endpoint 不能隔离共享 Store 中的相同物理 Key；
- 新结果展示前已 reset 旧 Renderer；结果回调仍需检查 exact Token，避免旧 Renderer 或旧 Load 覆盖当前状态；animated Renderer 内部另用 Player Token 拒绝迟到帧；
- 单个 UI Consumer 取消只取消自己的 Pipeline 等待，Pipeline 仍按 KeyedTaskCoalescer 合同保护其他 Consumer；
- 动图首图来自成功加载的 `ImageContainer`。在视图持续展示同一请求时，加载失败会停留在失败态，等待调用方触发重试。

调用方可以提供占位和失败内容。封面尺寸由调用方的布局决定，成功内容仍由 Renderer 展示。UIKit Host 在 Renderer 之上安装占位或失败视图，同一时刻保留一层。

### SwiftUI 离屏与重新出现

`.task(id:)` 随视图离开而取消。`.onDisappear` 使在途请求的 Token 失效，并清除失败状态下的重试动作。内置动画 Renderer 同时暂停播放并释放该 Player 的帧等待和预取。

返回时，如果 SwiftUI 保留了同一个 Loader，且 `PresentationLoadIdentity` 相同，`NetworkImage` 会直接用 Renderer 展示 Loader 保留的 `ImageContainer`。同一已解析请求上次加载失败或取消时，再次出现会从占位重新加载。视图被销毁后重建，或 `PresentationLoadIdentity` 变化时，新的有效请求会走 Pipeline，并按缓存规则取图。

### UIKit 取消、离开 window 与 reset

| 操作 | 加载与展示行为 |
| --- | --- |
| `cancelImageRequest()` | 只取消进行中的 Task，使其 Token 失效，保留请求身份。成功态保留图片，失败态保留失败视图和重试动作。取消后的同一请求可通过再次绑定重启。 |
| 离开 window（detach） | Host 保留当前请求、在途加载和重试动作。内置动画 Renderer 将 Player 设为 inactive，暂停并保留当前画面。再次进入 window 时，Host 重新解析保留的 URL 意图。 |
| `reset()`、`setImage(nil)` 或 `setImage(with: nil)` | 取消在途加载，清除 URL 意图、请求身份、错误、重试动作和当前图片。配置了占位视图时恢复占位。内置动画 Renderer 同步停止并释放该视图的 Player。 |

列表在 `willDisplay` 绑定当前请求。可见 cell 更换 URL 时重新绑定，在 `didEndDisplaying` 和 `prepareForReuse` 调用 `reset()`。再次显示时会重新绑定，Pipeline 可以按缓存规则提供已有图片。

## 默认展示与动画接管

所有 Renderer 收到结果后先展示 `container.image`：

```text
ImageContainer
├── animation == nil
│   └── display image
└── animation holds an ImageAnimation
    ├── display image immediately
    └── animated Renderer creates Player + FrameReader
```

- `IrisPresentation` 的默认静态 Renderer 永远只使用 `container.image`；即使结果是 animated，也稳定停留在该图片；
- `IrisAnimation` 的 Renderer 根据 `container.animation` 决定是否启动播放；
- 未安装动画 Renderer 不构成 Load 失败；
- animated Renderer 在创建 Player 前就必须完成即时图片展示；
- 替换、reset 和销毁时由 `IrisAnimation` Renderer 先 `stop()` Player，再释放 FrameReader 与平台时钟。

## ImageAnimationPlayer

`ImageAnimationPlayer` 是 `IrisAnimation` 中 `@MainActor` 的 internal concrete class。它不加锁、不实现公共协议，也不持有 `CADisplayLink`、`TimelineView` 或系统 Accessibility 状态。

Player 拥有：

- 一个独立 `ImageFrameReader`；
- ImageAnimation 的 frame durations 与 repetition；
- 当前展示图片、最新 Timeline 目标帧和累计 active elapsed；
- 一个 demanded-frame Task 与私有 Frame Token；
- 至多一个按 byte limit 接纳的未来预取帧；
- 调用方播放意图、目标 active 状态与 ready/preparing/playing/paused/finished/failed phase。

`requiresTicks` 是派生事实：

```text
phase == playing && isActive && isPlayRequested
```

```mermaid
stateDiagram-v2
    [*] --> Ready
    Ready --> PreparingFrame0: active + play requested
    PreparingFrame0 --> Playing: frame 0 delivered
    PreparingFrame0 --> Ready: inactive or pause
    PreparingFrame0 --> Failed: demanded frame 0 fails
    Playing --> Paused: inactive or pause
    Paused --> Playing: active + play requested
    Playing --> Finished: finite endpoint committed
    Playing --> Failed: demanded frame decode fails
    Finished --> Ready: playsAnimation false → true
    Failed --> Ready: playsAnimation false → true
    Ready --> [*]: stop
    PreparingFrame0 --> [*]: stop
    Paused --> [*]: stop
    Playing --> [*]: stop
    Finished --> [*]: stop
    Failed --> [*]: stop
```

### 时钟与 Timeline

- 生产实现使用单调时间，不使用 `Date` 计算播放进度；
- 初次进入 `Ready` 时展示 `container.image`；finished/failed 后重播进入
  `Ready` 或等待于 `PreparingFrame0` 时保留当前展示图片；尚无成功动画帧时，
  当前展示图片即 `container.image`。新的真实 frame 0 成功交付后才替换它；
  `PreparingFrame0` 期间不开时钟；
- frame 0 成功且 Task、Token、active 与播放意图仍有效时，先发布 frame 0，再把 elapsed 置零并进入 `Playing`；
- inactive/pause 时间不进入 elapsed，恢复后从暂停位置继续；
- tick 使用绝对 elapsed 映射目标帧，掉帧时直接追到当前目标，不补播已经过期的帧；
- `.finite(additionalRepeatCount: 0)` 表示只播放一遍；自然结束后停在最后成功展示的帧；
- finite 结束采用两阶段提交：Timeline 到达终点时，若当前成功展示的 index 已是最后一帧，则直接进入 `finished`；否则保持非终态并把最后一帧设为最终 demand，只有它成功发布后才进入 `finished`；进入 `finished` 时停止 ticks，并取消、失效其他 demanded/prefetch work；
- finite 终止通过当前 cycle index 与 `additionalRepeatCount` 比较，不计算 `(additionalRepeatCount + 1) * iterationDuration`，避免 `.finite(.max)` 溢出；
- finished/failed 后，`playsAnimation` 从 `false` 再切回 `true` 时从头开始；
  inactive 时先停在 `Ready` 并保留当前展示图片，active 后才请求真实
  frame 0；持续保持 `true` 不会自行循环重启；
- Player 从构造到 stop 只绑定一个 Container 及其动画，不支持重绑；新 Container 由 Host 停止旧 Player 后创建新 Player；
- 测试通过 internal clock seam 精确推进时间，该 seam 不成为公共插件。

### 帧请求与取消

- 第一次播放与重播必须真实请求 frame 0，不能把 `container.image` 冒充为 frame 0；Preparing 期间 pause/inactive 会取消并失效本次请求，恢复时重新请求；
- 当前 index 已经展示或正在请求时不重复创建 Task；
- 任何时刻至多只有一个 demanded Task in flight；tick 只更新最新目标 index，不因 Timeline 在解码期间继续前进而取消或替换该 Task/Token；
- demanded 帧完成后，只要 Task、Token、active 与播放意图仍有效，就接纳并发布该帧，即使 Timeline 已经指向更后的帧；随后立即重新计算最新目标并发起下一个 demand，以保证慢解码仍持续取得可见进展；
- pause、inactive、restart 和 stop 会取消 demanded Task 并替换 Frame Token；普通目标 index 变化不替换 Token；
- FrameReader 的同步 ImageIO 工作可能无法立即响应取消，因此 Task cancellation 只是资源提示；返回时必须同时检查 Task 与 Token；
- 只有被 pause、inactive、restart 或 stop 失效了生命周期 Token 的迟到帧不能更新当前图片；仅因 Timeline 目标已经前进而落后的当前 demand 仍是有效进度；
- Player teardown 同步失效 Token 和 callback，不在 deinit 中启动无结构清理 Task。

### Frame Buffer

每个 Player 管理自己的单帧预取：

- 当前展示帧由 Player/UI 持有；
- 只允许预取时间线上的一个未来帧；
- 预取受初始化完成的 byte limit 约束，`0` 关闭预取；
- byte cost 未知或单帧超过预算时不启动预取；demanded decode 不受预取预算限制；
- demanded frame 在逻辑上优先：若已完成的 buffered prefetch index 与最新 demand 相同，直接按 demanded frame 发布；若同 index 的 prefetch 仍 in flight，则把同一 Task 提升为 demanded，不取消、不失效也不创建第二次 FrameReader 调用，其成功结果按 demanded frame 发布，失败按 demanded failure 处理。这里的提升只改变完成语义，不承诺修改 Swift Task priority。只有 index 不匹配时才取消并失效旧预取，且不再排新预取；已经进入同一 serial FrameReader 同步 ImageIO 的不匹配工作无法抢占，Demand 可能等待它返回；
- Timeline 已无后继帧时，取消并失效未 promoted 的 speculative Task，同时丢弃未消费的 buffered frame；已 promoted 的 Task 已经是 demand，仍按慢帧进展合同完成；
- 已有 demanded Task in flight 时，tick 只记录最新目标，不再同时提升 prefetch 或创建第二个 demand；当前 demand 完成后重新计算目标，再使用匹配的 buffered/in-flight prefetch；
- inactive 与 stop 时丢弃预取，保留当前展示图片；
- Buffer 状态直接由 MainActor Player 持有，不再增加一个 Actor。

### 共享帧池

`ImagePipeline` 按需持有自己的帧池。UIKit 和 SwiftUI 的宿主把动画 Renderer 绑定到实际加载图片的 Pipeline。内置 GIF 和动态 WebP 按动画实例和帧索引共享已解码图片，自定义 Reader 继续由各自的 Player 调用。

- 帧池借用发起者的 Reader 解码。后续等待者加入同一任务，各自可以取消等待。最后一个等待者离开时取消底层任务，迟到结果由执行身份校验丢弃；
- Player 开始播放或恢复时加入，暂停、离屏、结束或停止时离开。最后一个活跃 Player 离开时取消在途解码，已解码的帧组仍可留在预算内；
- 帧池默认保留至多 8 MiB 的成品帧。按整组估算从小到大分配，入池按实际位图字节计费。空间不足时按组淘汰，优先淘汰离屏组，同类先淘汰较大的组。解码结果即使没有入池也会交付给正式需求；
- `ImageMemoryBudget` 默认将该 Pipeline 的 64 MiB 分给 L1 和帧池，分别为 56 MiB 和 8 MiB。系统回收作用于两份缓存，Player 持有的画面和单帧预取仍属于播放开销。

### 播放失败

Demanded frame 解码失败时：

- 当前 Consumer 的 Player 进入 failed terminal；
- 停止 ticks，取消 demanded/prefetch Task；
- 保留当前展示图片；尚无成功动画帧时，当前展示图片即 `container.image`；
- 不删除 Data Cache，不隐式回源，不改写已经完成的 Pipeline Load；
- `v0.1.0-beta.1` 不增加统一 Event 或公开 playback error stream；未来 Profiler 可以观察该事实。

Prefetch 的失败、取消和过期结果只会被丢弃，不改变 Player terminal reason，也不影响当前展示图片。

## 平台适配

### UIKit

- `IrisPresentation` 的 `NetworkImageBinding` 在 MainActor 持有 Load Token、Task 与 Renderer；
- `IrisPresentation` 的 `NetworkImageView` 安装 Renderer 的稳定 `contentView`，一个 Renderer 实例不能被多个 Host 共享；
- `IrisAnimation` 的 Animated Renderer 拥有 `UIImageView`、Player 和 `CADisplayLink`；
- DisplayLink 只在 `player.requiresTicks` 时存在，并加入 main run loop common mode；
- `NetworkImageView.didMoveToWindow` 在进入具体 window 时重新解析 URL 意图的 display scale；Animated Renderer 由自己的 content view window 与 `UIWindowScene.activationState` 决定 Player active，detach 只暂停并保留已展示图片，不声称精确判断 ScrollView 裁切后的屏幕可见性；
- static/animated 替换由通用 Binding 调用 Renderer；animated Renderer 内部先 stop 旧 Player，再设置新图片；
- UIKit 首版覆盖 iOS、tvOS 和 visionOS，不增加 WatchKit 或专用 AppKit View。

### SwiftUI

- `IrisPresentation` 的 `NetworkImageLoader` 是 MainActor Observable state，持有 Load Token 与当前 Container；
- `.task(id:)` 管理请求开始和结构化取消，Loader Token 拒绝迟到终值；
- `IrisAnimation` 的 Animated Renderer 返回带 `@StateObject` Presentation Model 的内容 View；Model 独占 Player；
- Animated Renderer 用即时图片引用、ImageAnimation 的 instance identity 与预取预算组成本地 View identity，因此即使脱离 `NetworkImage` 单独使用，替换动画也会销毁旧 Model/Player；
- `TimelineView(.animation(..., paused: !requiresTicks))` 只负责 tick 驱动；
- `onAppear`、`onDisappear` 与 `scenePhase` 转换为 Player active；
- presentation identity 改变时销毁旧 Model/Player，不能让旧帧写入新内容；
- 同一实现覆盖 SwiftUI 可用的 iOS、macOS、tvOS、watchOS 和 visionOS。

### Reduce Motion 与播放政策

Player 不读取 `UIAccessibility.isReduceMotionEnabled` 或 SwiftUI `accessibilityReduceMotion`。

Reduce Motion 是业务可以使用的环境信号，不是 Iris 对所有动画图片强制执行的政策：动画可能是装饰，也可能是内容本身。Animated Renderer 默认请求播放；应用可以把 Reduce Motion 映射为 `playsAnimation = false`、改用静态 Renderer，或明确忽略。Iris 不在 Player 内推断其中任何一种。

## 文件结构

```text
Sources/Iris/Cache/
└── ImageAnimationFramePool.swift

Sources/IrisPresentation/
├── PresentationLoadIdentity.swift
├── UIKit/
│   ├── ImageViewRendering.swift
│   ├── NetworkImageBinding.swift
│   └── NetworkImageView.swift
└── SwiftUI/
    ├── NetworkImageRendering.swift
    ├── NetworkImageLoader.swift
    └── NetworkImage.swift

Sources/IrisAnimation/
├── Animation/
│   ├── ImageAnimationTimeline.swift
│   └── ImageAnimationPlayer.swift
├── UIKit/
│   └── AnimatedImageViewRenderer.swift
└── SwiftUI/
    └── AnimatedNetworkImageRenderer.swift

Tests/
├── IrisTests/                  # Core、Pipeline、Network、Decoding、ImageAnimation/FrameReader
├── IrisCacheTests/             # Cache endpoint、Store contract 与 cache-first integration
├── IrisPresentationTests/      # request resolution、loading、static/common rendering
├── IrisAnimationTests/         # Timeline、Player、animated UIKit/SwiftUI rendering
└── IrisTestSupport/            # 非产品 target；跨测试 target 的 gate 与图片 fixture
```

静态 Renderer 与通用加载辅助类型留在 `IrisPresentation` 的对应文件；Player 与 animated Renderer 的私有辅助类型留在 `IrisAnimation`。两个 target 内都不再增加 Domain、Registry 或 Namespace 层。

## 实现组成

1. `ImageAnimation` 保存 frame durations，GIF 和动态 WebP 的 metadata 在构造前完成准入；
2. `IrisPresentation` 的 request resolution、Load Token、Binding/Loader、Host 与静态 Renderer 构成格式无关的加载展示层；
3. `IrisAnimation` 的 Timeline、MainActor Player、帧 Token 与单帧 Buffer 构成平台无关的播放内核；
4. UIKit animated Renderer 承接 window/scene active 与 DisplayLink，SwiftUI animated Renderer 承接 appear/scenePhase、TimelineView 与 Player Model 重建；
5. 四个按产品 target 划分的 test target 与非产品 `IrisTestSupport` 共同验证 target 边界。

## 验证

Iris / IrisAnimation Player：

- ImageAnimation 校验帧数、时长和成本，对每个有效索引读取一次成本。默认 Decoder 在分配逐帧元数据前检查帧数上限，扫描期间检查取消。内置 GIF 和动态 WebP 根据输出画布估算 RGBA 成本；
- Timeline 的帧边界、finite/infinite repetition 与大跨度掉帧追赶；
- `.finite(.max)` 不发生时长乘法溢出；终点到达时若当前展示 index 已是最后一帧，则不重复请求并直接进入 `finished`，否则最终 demanded frame 成功发布前不进入 `finished`；
- `container.image` 与 frame 0 不同时，Player 真实请求并展示 frame 0；
- frame 0 尚未交付时不启动 ticks，成功交付后 elapsed 才从零开始；
- pause/inactive 时间不进入 elapsed，恢复后从暂停位置继续；
- pause、替换、stop 后的迟到帧不能更新图片；
- restart 后的新 demand 完成时，旧 Frame Token 的迟到结果不能覆盖；
- 帧时长短于解码耗时时仍只保留一个 in-flight demand，每次有效完成都可见交付并继续追赶最新目标，不会永久停在 `container.image` 或 frame 0；
- 自然结束停止 ticks，`playsAnimation` 从 `false` 再切回 `true` 时从头重播；
  inactive 重播先停在 `Ready` 并保留当前展示图片；尚无成功动画帧时，
  当前展示图片即 `container.image`。active 后进入 `PreparingFrame0`，直到真实
  frame 0 交付才替换当前展示；
- demanded frame 失败停止当前 Player 并保留当前展示图片，prefetch 失败不终止播放；
- 两个 Player 从同一个 ImageAnimation 创建两个 FrameReader，进度互不影响；
- 单帧预取命中、关闭、超预算、未知 cost、失效和清理；in-flight prefetch 命中最新 demand 时提升为 demanded，同一 index 只调用一次 FrameReader 并按 demanded 语义完成。

IrisPresentation / IrisAnimation UIKit、SwiftUI：

- 同一入口和 animated Renderer 均可展示 static/animated Container；
- 默认 Renderer 对 animated 只显示 `container.image`，不创建 FrameReader；
- 相同 Presentation Load Identity 在 loading/loaded 时不重启，取消或失败后再次执行则替换 Token 并重启；
- URL convenience 从具体 UIKit/SwiftUI 环境解析 scale 与 pixel target；UIKit 在 scale 无效时延迟而非发起 `@1x` Load，attach 或 scale 变化后重载；非法 target 或像素换算溢出进入内部 failed resolution，清空旧展示、不调用 Pipeline 且不自动自旋重试，输入或有效 scale 变化后可重新解析；显式 ImageRequest 不被环境改写；
- URL 意图在 environment scale 无效时进入 deferred，会清空旧展示且不调用 Pipeline，attach 或 scale 有效后才开始 Load；
- 请求替换立即清空旧图，cancel 保留最后已显示图，reset 清除图片与 Identity，失败不恢复旧图；
- `playsAnimation` 更新只改变当前 Renderer/Player，不重新调用 Pipeline；
- 新 Load Token 阻止旧 Pipeline 终值更新 UI；
- animated → static 替换时，旧的即时展示图片或迟到帧不能覆盖新静态图；
- animated Renderer 将 UIKit window/scene 与 SwiftUI appear/scenePhase 映射为 active；单元测试验证 active policy，并在 iOS Simulator 覆盖真实 UIView attach/detach 回调与 scoped notification 路由；纯 Package test 没有 app host，不宣称覆盖真实 UIWindowScene identity/activation 或 SwiftUI 生命周期回调链路；
- 平台时钟只在 `requiresTicks` 时运行并在 reset/销毁后释放；
- Reduce Motion 环境变化不会在 Player 内隐式改变播放，业务显式映射时才改变。

验证门禁：

- macOS `swift test` 分别通过 `IrisTests`、`IrisCacheTests`、`IrisPresentationTests` 与 `IrisAnimationTests` 覆盖 Core 动画模型、Cache、通用加载和动画 Player/Renderer；
- `IrisTestSupport` 只提供共享测试 fixture，不作为产品能力接受测试；
- iOS Simulator 实际执行四个 test target；`IrisAnimationTests` 覆盖 UIView attach/detach 与可控 scene-notification routing。真实 UIWindowScene identity/activation、onAppear/onDisappear 与 scenePhase 链路仍需后续 app-hosted 集成测试；
- iOS、macOS、tvOS、watchOS、visionOS 与 Mac Catalyst 编译；
- `git diff --check`。

## 非目标

- `AnimatedNetworkImage`、`GIFImageView` 等格式专用网络入口；
- Player protocol、全局 Player/DisplayLink、共享播放进度或跨 Consumer Frame Coalescer；
- Core 强制执行 Reduce Motion；
- 全帧预解、公开 Frame Cache strategy 或通用播放 Event；
- 视频、渐进式动画数据 Provider、同步播放组或 seek API；
- 自动重试、transition、progress 与自动 View 尺寸测量；
- UIImage/NSImage subclass、associated-object 动画语义或全局 Coder Registry；
