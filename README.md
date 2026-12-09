# Iris

Iris 是一个面向 Swift 6.4 的 Apple 平台网络图片库。它使用 async/await、
结构化并发与 Sendable 构建 cache-first 图片 Pipeline，并将缓存、通用展示和
动画播放拆成可独立选择的 Swift Package 产品。

> Iris 目前处于 `0.1.0-beta.2` 阶段。beta 用于外部接入与公开边界验证，后续 beta
> 仍可能包含 source-breaking 调整。
> 开发分支的迁移说明与验证进度见 [v0.1.0-beta.3 发布说明](Documentation/Release/v0.1.0-beta.3.md)。

## 产品

| Product | 职责 |
| --- | --- |
| `Iris` | Core Request、默认网络、ImageIO 静图及 GIF／动态 WebP 解码、有序加工、批次预取与工作合并 |
| `IrisCache` | Cache Key、Store 合同、默认 LRU 内存/磁盘缓存与配置入口 |
| `IrisPresentation` | SwiftUI/UIKit 加载 Host、静态默认展示与 Renderer 边界 |
| `IrisAnimation` | 可选的动画播放、Timeline、Player 与 animated Renderer |

只使用 `IrisPresentation` 时，动态结果会稳定显示即时图片（`container.image`）；
需要播放时再额外依赖 `IrisAnimation`。

## 要求

以下为开发分支要求。beta.2 的工具链和最低系统见 [版本迁移说明](Documentation/Release/v0.1.0-beta.3.md#从-beta2-迁移)。

- Swift 6.4+（Xcode 27+）
- iOS 18+
- macOS 15+
- tvOS 18+
- watchOS 11+
- visionOS 2+

SwiftUI 展示支持上述全部平台；UIKit 展示支持 iOS、tvOS 和 visionOS。

## 安装

在 `Package.swift` 中加入：

```swift
dependencies: [
    .package(
        url: "https://github.com/Weixi779/Iris.git",
        exact: "0.1.0-beta.2"
    ),
]
```

在 Xcode 中使用 **File → Add Package Dependencies…**，输入
`https://github.com/Weixi779/Iris.git`，将 Dependency Rule 设为 **Exact Version**，
填写 `0.1.0-beta.2`。Swift Package Manager 支持预发布版本及带 `v` 前缀的 Git tag，
无需填写 commit，也无需改用 branch。

然后按需选择产品：

```swift
.target(
    name: "YourApp",
    dependencies: [
        .product(name: "Iris", package: "Iris"),
        .product(name: "IrisPresentation", package: "Iris"),
        // 需要动画播放时添加：
        .product(name: "IrisAnimation", package: "Iris"),
        // 使用默认缓存或接入自定义 Store 时添加：
        .product(name: "IrisCache", package: "Iris"),
    ]
)
```

## Core

本节示例对应安装步骤中的 `0.1.0-beta.2`。使用开发分支时，通过 `ImagePipeline(networkClient: URLSessionClient())` 创建 Pipeline。

```swift
import Foundation
import Iris

let pipeline = ImagePipeline(networkProvider: IrisNetworkProvider())

func loadImage(at url: URL) async throws -> ImageContainer {
    try await pipeline.image(for: ImageRequest(url: url))
}
```

`ImageRequest(url:)` 保留原始像素并使用 `@1x` representation。无 UI 的 Core
不会猜测主屏幕 scale；需要目标尺寸时，应传入已经解析完成的 `PixelSize` 与
`displayScale`。

## SwiftUI

### 静态默认展示（`0.1.0-beta.2`）

```swift
import Foundation
import Iris
import IrisPresentation
import SwiftUI

private let imagePipeline = ImagePipeline(
    networkProvider: IrisNetworkProvider()
)

struct RemoteCover: View {
    private let imageURL = URL(
        string: "https://example.com/image.jpg"
    )!

    var body: some View {
        NetworkImage(
            imageURL,
            target: CGSize(width: 160, height: 160),
            pipeline: imagePipeline
        )
    }
}
```

`target` 使用 point 表达展示意图；`IrisPresentation` 会结合当前环境的
display scale，将它解析为最大输出像素边界。

### 80 pt 封面（开发分支）

固定尺寸封面可以使用同一个入口展示静图、GIF 和动态 WebP。将应用在 [Cache](#cache) 一节装配的 Pipeline 传给封面。

```swift
import Foundation
import Iris
import IrisAnimation
import IrisPresentation
import SwiftUI

struct AnimatedRemoteCover: View {
    let imageURL: URL?
    let pipeline: ImagePipeline

    var body: some View {
        let size = CGSize(width: 80, height: 80)
        NetworkImage(
            imageURL,
            target: size,
            pipeline: pipeline,
            renderer: AnimatedNetworkImageRenderer(pipeline: pipeline)
        ) {
            Image(systemName: "photo")
                .accessibilityHidden(true)
        } failure: { _, retry in
            if let retry {
                Button("重试", action: retry)
                    .buttonStyle(.borderless)
            } else {
                Text("封面不可用")
            }
        }
        .resizable()
        .scaledToFill()
        .frame(width: size.width, height: size.height)
        .background(Color.secondary.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}
```

调用方提供占位和失败内容，`NetworkImage` 提供同一请求的重试动作。URL 为空、等待有效的展示环境或加载中时显示占位。
请求解析失败时，失败内容收到错误，重试动作为 `nil`。加载成功后，Renderer 收到完整的 `ImageContainer`。
两个内置 SwiftUI Renderer 都支持 `NetworkImage.resizable()`。`target` 仍表示解码尺寸上限，缩放和裁切由视图布局决定。

## UIKit

### 80 pt 封面（开发分支）

列表复用同一个 Pipeline。每个 cell 装配自己的 `NetworkImageView`，用 Auto Layout 固定为 80 × 80 pt。
静图、GIF 和动态 WebP 使用同一个 Renderer。

```swift
import Iris
import IrisAnimation
import IrisPresentation
import UIKit

@MainActor
func makeCover(pipeline: ImagePipeline) -> NetworkImageView {
    let renderer = AnimatedImageViewRenderer(pipeline: pipeline)
    let placeholder = UIImageView(image: UIImage(systemName: "photo"))
    placeholder.contentMode = .center

    let cover = NetworkImageView(
        pipeline: pipeline,
        renderer: renderer,
        placeholderView: placeholder
    ) { _, retry in
        if let retry {
            var configuration = UIButton.Configuration.plain()
            configuration.title = "重试"
            return UIButton(configuration: configuration, primaryAction: UIAction { _ in retry() })
        }
        let label = UILabel()
        label.text = "封面不可用"
        label.textAlignment = .center
        return label
    }
    cover.contentMode = .scaleAspectFill
    cover.clipsToBounds = true
    return cover
}
```

在 `willDisplay` 用当前 item 的 URL 调 `cover.setImage(with:target:)`，`target` 为 80 × 80 pt。
可见 cell 换 URL 时重新绑定。`didEndDisplaying` 和 `prepareForReuse` 都调用 `cover.reset()`，
同时结束旧的加载、重试动作和动画播放。失败视图的 `retry` 只对该次失败有效，尺寸解析错误时为 `nil`。
配置了 `DefaultImageCaches` 时，两个平台都能在首次展示同一已解析请求时直接使用命中的一级缓存结果。

## Cache

`0.1.0-beta.2` 提供 `DefaultImageCaches`，内置 Iris 自有的 LRU 内存与文件缓存。
缓存由应用创建并注入，没有共享单例。

```swift
import Foundation
import Iris
import IrisCache

let caches = try await DefaultImageCaches(
    memoryByteLimit: 64 * 1024 * 1024,
    disk: .init(
        directory: URL.cachesDirectory.appendingPathComponent("AppImages"),
        byteLimit: 256 * 1024 * 1024
    )
)
let pipeline = ImagePipeline(
    networkProvider: IrisNetworkProvider(),
    imageCache: caches.imageCache,
    dataCache: caches.dataCache
)

let diskBytes = await caches.diskUsage
// 用户主动清理时：
try await caches.removeAll()
```

静图与动图共用内存预算，计入图片 bitmap 和动图 Source 的驻留估算。磁盘预算按缓存数据文件的已观测分配空间计算，
不包含临时写入和目录元数据。`diskUsage` 等待此前文件操作完成后取快照，
没有可用磁盘缓存时返回 `nil`。磁盘配置支持可选的 `timeToLive` / `timeToIdle`，
默认都不启用。省略 `disk` 时只创建内存缓存；目录应位于应用 Caches 下，
由一个缓存实例独占，账号或资源语义不兼容时使用不同实例和目录。

磁盘初始化失败会报告错误并保留内存缓存，可通过 `onDiskInitializationFailure`
接入工程日志，未传时使用系统日志。主动 `removeAll()` 会先清内存再等待磁盘清理，
磁盘失败会抛出；它不取消正在进行的图片加载，后续加载仍可能重新写入。

需要其他策略或 Key 规则时，可继续通过 `ImageStoring`、`ImageDataStoring`、
`CacheKeyProviding` 接入完整实现。默认缓存位于 `IrisCache`，不引入外部包依赖，
Core 与展示产品也不依赖具体缓存实现。

Pipeline 加载时，Data Cache 读取失败会继续走网络，写入失败仍交付已解码图片。
错误默认写入系统日志，也可通过 `ImagePipeline` 初始化参数 `onDataCacheFailure`
接入工程日志；回调包含读写阶段、请求 URL 和原始错误，可能并发调用，不保证主线程。
取消和解码失败仍会结束加载，直接调用 Cache 的读写及清理方法仍然抛错。

开发分支中，在 `MainActor` 上为一个 Pipeline 的 L1 创建一份 `ImageMemoryBudget`。
Pipeline 在构造动画 Renderer 时按需创建帧池，并把它加入同一份预算。

```swift
import Iris
import IrisAnimation
import IrisCache

let mib = 1024 * 1024
let configuration = try ImageMemoryConfiguration(
    total: .bytes(64 * mib),
    animationFrames: .fractionOfTotal(0.125)
)
let budget = ImageMemoryBudget(configuration: configuration)
let cache = try ImageCache(memory: budget)
let pipeline = ImagePipeline(networkClient: URLSessionClient(), imageCache: cache)

// 每个 UIKit 图片视图使用自己的 renderer。
let uiKitRenderer = AnimatedImageViewRenderer(pipeline: pipeline)
let swiftUIRenderer = AnimatedNetworkImageRenderer(pipeline: pipeline)
```

这套受管配置默认总额为 64 MiB，一级缓存分到 56 MiB，动图帧池分到 8 MiB。
UIKit 和 SwiftUI 复用同一个 `ImagePipeline` 时共用这份帧池，每个 Pipeline 单独计费。预算在存活期间自动订阅系统信号。
收到内存告警时清空两份内存缓存。支持 UIKit 的应用进入后台时也会清理，并暂停留存直到回到前台。
在途结果仍可交付，清理前开始或暂停留存期间开始的工作跳过回填。
需要磁盘缓存时用 `DefaultImageCaches(memory:disk:)` 装配，系统信号只影响内存。
自定义 Store 可以用 `ImageCache(memory:keyProvider:makeStore:)` 参与，按传入的 L1 额度计费并同步清空自己的键空间。

`total` 也支持 `.physicalMemoryFraction(0.015, maximumBytes: 128 * mib)`，先计算并限制总额，再分配给两个缓存。
`animationFrames` 支持 `.bytes(...)`。设为 `.bytes(0)` 时，帧池仍合并同帧解码，完成的帧不留在池内。
一级缓存沿用 LRU。帧池对活跃动图按整套帧的估算大小从小到大分配预算，逐帧留存入选动图在播放过程中解出的帧。
帧池按实际位图字节计费。最后一个活跃 Player 离开时取消在途解码，已解码帧继续计入同一个帧预算。
空间不足时按动图整组淘汰，先淘汰离屏动图，再淘汰落选的活跃动图，同类先淘汰整套帧更大的动图。
帧池在加入播放或写入帧时顺带回收来源已释放的离屏帧。
当前展示帧、单帧预取和解码临时内存属于播放开销。
单独调用 `DefaultImageCaches(memoryByteLimit:)` 仍配置一级缓存的独立上限。

## Processor

支持在请求中传入有序 `ImageProcessor`，在解码之后执行：

```swift
let processor = ImageProcessor(identifier: "com.example.avatar.v1.radius-12") { image in
    // 工程提供的像素变换；返回新静态图片，保持正确的 display scale。
    try await makeAvatar(image)
}
let request = ImageRequest(url: url, processors: [processor])
let result = try await pipeline.image(for: request)
```

identifier 应包含算法版本和全部结果参数，顺序也参与图片缓存与工作合并。
操作不能修改共享的输入图片。加工失败保留已缓存的原始数据，并返回包含
Processor identifier 和原始错误的 `ImageProcessingError`；取消仍按取消处理。
首版加工只支持静态图，动画带非空加工链会明确失败。具体变换由工程实现，
详见[加工合同](Documentation/Architecture/Processing.md)。

SwiftUI/UIKit 可以把这个 request 传给现有的 resolved-request 展示入口。
同 URL 改变加工链会重新加载。

## 预取

通过同一个 Pipeline 预热后续页面需要的图片：

```swift
let task = Task {
    try await pipeline.prefetch(requests, maxConcurrentRequestCount: 2)
}
let results = try await task.value
for result in results {
    if case let .failure(error) = result.result {
        print("Prefetch failed:", result.request.url, error)
    }
}
// 页面需求改变时，可以在任务完成前调用 task.cancel()。
```

每批按完整 Request 去重，返回顺序与第一次出现的顺序一致。单张失败会记入结果，
其他图片继续；批次取消会停止排队并取消本批 Consumer，可见请求的共享工作仍保留。
并发上限作用于当前批次，默认 2，不是整个 Pipeline 的全局上限。

预取会走解码和加工链，按配置预热 Image/Data Cache。开发分支的 L1 可以留存带动画数据的完整 `ImageContainer`，
逐帧解码由播放时的 Reader 完成。结果是否继续驻留由缓存准入和淘汰决定。批次返回值只记录各请求的结果。详见[预取合同](Documentation/Architecture/Prefetching.md)。

## 0.1.0-beta.2 范围

首个 beta 已包含 cache-first 加载、网络与解码工作合并、ImageIO 静态图/GIF
解码、SwiftUI/UIKit 静态展示，以及可选动画播放。

`0.1.0-beta.2` 在此基础上新增：

- 默认 LRU 内存与磁盘缓存；
- 有序静态图片加工；
- 有并发上限、可取消的批次图片预取；
- Data Cache 读写故障报告与容错：读取失败继续走网络，写入失败仍交付图片。

当前 beta 仍不包含以下能力：

- SVG、QOI 等额外格式及格式插件注册表；
- Progress、Profiler 与公开事件流；
- 自动重试、transition 和自动 View 尺寸测量；
- 视频加载与播放。

动画播放不会自动采用 Reduce Motion 策略；应用可以通过
`AnimatedNetworkImageRenderer(pipeline:playsAnimation:)` 自行决定是否播放。

这些能力只会在出现真实 Consumer 后重新评估。

## 设计文档

- [当前架构方向](ARCHITECTURE.md)
- [Pipeline](Documentation/Architecture/Pipeline.md)
- [Caching](Documentation/Architecture/Caching.md)
- [Network](Documentation/Architecture/Network.md)
- [Decoding](Documentation/Implementation/Decoding.md)
- [Presentation / Animation](Documentation/Implementation/Presentation.md)

## License

Iris 使用 [MIT License](LICENSE)。
