# Iris

Iris 是一个面向 Swift 6.2 的 Apple 平台网络图片库。它使用 async/await、
结构化并发与 Sendable 构建 cache-first 图片 Pipeline，并将缓存、通用展示和
动画播放拆成可独立选择的 Swift Package 产品。

> Iris 目前处于 `0.1.0-beta.1` 阶段。首个 beta 用于验证公开边界，后续 beta
> 仍可能包含 source-breaking 调整。

## 产品

| Product | 职责 |
| --- | --- |
| `Iris` | Core Request、默认网络、ImageIO 静态图/GIF 解码、Pipeline 与工作合并 |
| `IrisCache` | Cache Key、Store 合同、默认 LRU 内存/磁盘缓存与配置入口 |
| `IrisPresentation` | SwiftUI/UIKit 加载 Host、静态默认展示与 Renderer 边界 |
| `IrisAnimation` | 可选的动画播放、Timeline、Player 与 animated Renderer |

只使用 `IrisPresentation` 时，动态结果会稳定显示即时图片（`container.image`）；
需要播放时再额外依赖 `IrisAnimation`。

## 要求

- Swift 6.2+
- iOS 16+
- macOS 13+
- tvOS 16+
- watchOS 9+
- visionOS 1+

SwiftUI 展示支持上述全部平台；UIKit 展示支持 iOS、tvOS 和 visionOS。

## 安装

在 `Package.swift` 中加入：

```swift
dependencies: [
    .package(
        url: "https://github.com/Weixi779/Iris.git",
        exact: "0.1.0-beta.1"
    ),
]
```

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

静态默认展示：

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

选择动画播放：

```swift
import IrisAnimation

struct AnimatedRemoteCover: View {
    let imageURL: URL

    var body: some View {
        NetworkImage(
            imageURL,
            target: CGSize(width: 160, height: 160),
            pipeline: imagePipeline,
            renderer: AnimatedNetworkImageRenderer()
        )
    }
}
```

UIKit 可使用 `NetworkImageView`，并通过 `AnimatedImageViewRenderer` 选择动画播放。

## Cache

当前开发分支提供 `DefaultImageCaches`，内置 Iris 自有的 LRU 内存与文件缓存。
这个入口尚未包含在已发布的 `0.1.0-beta.1` 中。缓存由应用创建并注入，没有共享单例。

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

内存预算按图片 bitmap 字节计算；磁盘预算按缓存数据文件的已观测分配空间计算，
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

## 已发布的 0.1 beta 范围

首个 beta 已包含 cache-first 加载、网络与解码工作合并、ImageIO 静态图/GIF
解码、SwiftUI/UIKit 静态展示，以及可选动画播放。

已发布的 `0.1.0-beta.1` 不包含以下能力；默认缓存已在当前开发分支补齐：

- 默认 Memory/Disk Cache Store；
- SVG、QOI 等额外格式及格式插件注册表；
- Image Processor；
- Progress、Profiler 与公开事件流；
- Retry、placeholder、transition 和自动 View 尺寸测量；
- 视频加载与播放。

动画播放不会自动采用 Reduce Motion 策略；应用可以通过
`AnimatedNetworkImageRenderer(playsAnimation:)` 自行决定是否播放。

这些能力不会阻塞 `0.1.0-beta.1`，只会在出现真实 Consumer 后重新评估。

## 设计文档

- [当前架构方向](ARCHITECTURE.md)
- [Pipeline](Documentation/Architecture/Pipeline.md)
- [Caching](Documentation/Architecture/Caching.md)
- [Network](Documentation/Architecture/Network.md)
- [Decoding](Documentation/Implementation/Decoding.md)
- [Presentation / Animation](Documentation/Implementation/Presentation.md)

## License

Iris 使用 [MIT License](LICENSE)。
