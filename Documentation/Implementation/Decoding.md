# Decoding 实施方案

> 状态：实施中。当前 foundation checkpoint 已完成 Decoder 插件链、严格 Decode Work Identity、ImageIO 静态解码与 GIF 动画；SVG、APNG/WebP/HEICS 动画及公开 `ImagePipeline` 仍未完成。

相关文档：[当前架构方向](../../ARCHITECTURE.md) · [Work Pool 实施方案](WorkPool.md) · [Network 技术架构](../Architecture/Network.md)

## 当前实施检查点

已经落地并验证：

- `PlatformImage`、`ImageContainer`、`ImageAnimation` 及最小 Source / Session / Frame 领域接口；
- 强类型 Recipe、ordered Decoder chain、registration scope 与插件扩展；
- `EncodedDataWorkIdentity + Target + Recipe + Decoder scope` 组成的 Decode Work Identity；
- 带单输出画布像素准入、orientation 和 Target downsample 的 ImageIO 静态解码；
- GIF poster、独立 Actor Session、逐帧准入和缓存清理；
- Network Data 到目标尺寸 `ImageContainer` 的 internal 端到端链路。

尚未落地：

- SVG Decoder 迁移及 SwiftDraw delivery gate；
- APNG、WebP、HEICS 的动画 Source 与合成语义；当前识别到这些多帧资源时明确抛出 `animatedImageSupportUnavailable`，不静默退化为 `.poster`；
- 面向普通使用者的公开 Pipeline / Facade，以及 Cache-origin data stage。

因此本文的“首版范围”仍是产品目标，不等于当前 checkpoint 已全部完成。

## 模块边界

Decoding 位于单一 `Iris` target 的 `Sources/Iris/Decoding/` 目录。它依赖 Foundation、CoreGraphics、ImageIO、平台图片框架与 internal Work Pool，但不依赖 Network、URL、URLRequest、URLResponse、Cache、Processor 或 UI。

```text
Encoded Image Data + ImageDecodingContext
↓
Decode Work Identity
↓
Decode Work Pool
↓
ordered Decoder chain
↓
ImageContainer
```

Network 和未来二级缓存只负责提供 encoded Data。Pipeline 在进入 Decoding 前把 Data 与当前 encoded value 的 Identity 绑定；Decoding 不关心 Data 来自哪里。

## 首版范围

- 跨 Apple 平台的 `PlatformImage`；
- `ImageContainer` 与非空 `ImageAnimation`；
- Target 驱动的 source-aware downsample / Vector rasterization；
- 强类型 `ImageDecodeRecipe`；
- ordered Decoder chain 及一次内部类型擦除；
- 严格 `DecodeWorkIdentity` 与 Decode Work Pool；
- 默认 ImageIO Decoder；
- SVG Decoder 的迁移与接入；
- 静态图片和可识别动态图片的领域表达；
- 格式不支持、格式已接管后失败与取消的明确区分。

## 首版不做

- Network、Cache lookup 或 HTTP response 解释；
- Processor、圆角、裁切或滤镜；
- 渐进式公开 API、partial Data 或 preview；
- 独立 Detector、Preflight、ImageRepresentation 阶段；
- 通过 Context 选择 only-first-frame；
- 播放时钟、帧预取、循环控制或 UI 生命周期；
- compatible-size 复用；
- QOI 内置实现；
- 允许 `[String: Any]`、字符串 Option 字典或手写的第二份 cache identifier。

## PlatformImage

`PlatformImage` 是公共编译期别名，不是运行时包装：

```swift
#if canImport(UIKit)
public typealias PlatformImage = UIImage
#elseif canImport(AppKit)
public typealias PlatformImage = NSImage
#endif
```

- iOS、tvOS、watchOS、visionOS 与 Mac Catalyst 走 UIKit 分支；
- 原生 macOS 走 AppKit 分支；
- 具体 Decoder 可以使用条件编译只支持部分平台，不要求一个源码文件同时实现 UIImage 与 NSImage；
- Iris 内置 ImageIO Decoder 必须覆盖 Package 声明的全部平台；
- Core 解码优先围绕 `CGImage` 工作，最终一步才建立 PlatformImage。

UIKit/AppKit 图片类型的编译器 Sendable 状态不能决定领域边界。`ImageContainer` 将以不可变值方式交付，并在实现中集中审计必要的 `@unchecked Sendable`；不能让每个 Decoder 各自散落 unchecked 声明。

Iris 把 Container 中的 PlatformImage 视为构造后不可变。内置 Decoder 不再修改或复用可变 backing storage；调用方若要修改 NSImage 等引用对象，必须先复制，不能一边跨并发域共享一边原地修改。

## Encoded input 与 Work Identity

```swift
struct EncodedDataWorkIdentity: Hashable, Sendable { /* opaque */ }

struct EncodedImageData: Sendable {
    let data: Data
    let workIdentity: EncodedDataWorkIdentity
}
```

`EncodedImageData` 把 bytes 与其 Work Identity 绑定，避免调用链分别传递后错配。它是 Pipeline data stage 与 Decoding 的 internal 交接值，不是缓存容器，也不改变二级缓存的固定 `Data` Value 类型。

`EncodedDataWorkIdentity` 是进程内的共享证明，不是资源身份或内容摘要。Identity 相等是一项严格承诺：两个输入来自已经证明相同的、不可变的 encoded-value snapshot，因此下游 Decode Work 可以安全合并；Identity 不等不表示 bytes 必然不同。

- 一个共享 encoded-data producer 在最终 bytes 确定后只创建一次 Identity，并把 Data 与 Identity 作为一个值原子发布；
- Pipeline 的共享 Network operation 在 Provider 解密、解压或响应转换全部结束后创建 token，因此同一 Request Work 的全部 Consumer 得到同一 Identity；
- 新 Network work generation 必须创建新 token，即使 URL 或 Request Work Identity 与上一代相同；
- Decoder 不通过哈希 Data 自行补 Identity；
- 二级缓存没有可信 entry revision 时，每次读取创建新 token；这可能少合并，但不会错合并；
- Store 只有能原子交付同一 snapshot 的 Data 与 revision，并保证 `store scope + entry identity + revision` 在当前进程内不跨 entry、删除重建或仍存活的 snapshot 证明发生 ABA 复用时，Pipeline 才能据此复用 Work Identity；新进程会建立新的 opaque token 域，不要求持久 revision 跨进程证明 token equality；
- mmap 等 backing storage 如果能在 token 生命周期内原地变化，Store adapter 必须复制或 pin 住对应 snapshot；
- Identity 不由 URL、缓存 Key **单独** 或 Swift `hashValue` 推导，不序列化，也不进入最终图片或二级数据的持久缓存 Key。可信 Store revision 路径使用的是同一原子 snapshot 的完整 `store scope + entry identity + revision` 证明。

实现可用一个由值自身强持有、按引用相等的 opaque token；不能只保存可能在对象释放后复用的裸 `ObjectIdentifier`。构造权限保持在 Iris internal upstream data stage：它先消费绑定完成的 `EncodedImageData`、建立 `DecodeWorkIdentity`，再只把其中的 `Data` 交给实际 `ImageDecoder`。公共 Decoder 和普通调用方不能拿 URL 或逻辑资源 Id 任意签发“同一 encoded value”的证明。首版 Decoding 要求非空 Identity，因此每次工作都能进入 Decode Work Pool；跨来源 token 不相等是安全且预期的。

## ImageDecodingTarget

首版 Context 唯一内置通用结果意图是 Target：

```swift
public struct ImageDecodingTarget: Hashable, Sendable {
    public let size: CGSize
    public let scale: CGFloat

    public init(size: CGSize, scale: CGFloat) throws
}
```

- Context 中 `target == nil` 表示按原始尺寸解码；
- size 使用 point，scale 把它解析为最大像素边界；
- 两个值必须有限且大于零，并检查像素乘法溢出；
- Target 只表达最大边界，不是精确输出尺寸；ImageIO 或第三方 Decoder 产生保持宽高比且未越界的更小结果是合法的；
- 默认保持原始宽高比；
- Raster 默认只缩小、不放大；
- Vector 可以按 Target 放大或缩小后栅格化；
- 最终逻辑 point size 由实际像素尺寸与 Target scale 一致推导：UIKit 设置 UIImage scale，AppKit 设置 NSImage 逻辑 size 并保持正确 backing pixel dimensions；没有 Target 时使用稳定平台默认；
- 动态图片的 `image` 和后续各帧遵守同一 Target。

Target 属于 Data → ImageContainer 的解码语义。ImageIO 应直接 downsample，SVG 应直接按 Target 栅格化，不能先生成完整 PlatformImage 再交给 Processor 缩小。

## Context 与 Recipe

```swift
public struct ImageDecodingContext<Recipe: ImageDecodeRecipe>: Sendable {
    public let target: ImageDecodingTarget?
    public let recipe: Recipe?

    public init(target: ImageDecodingTarget?, recipe: Recipe?)
}

public protocol ImageDecodeRecipe: Hashable, Sendable {
    static var identity: ImageDecodeRecipeIdentity { get }
}

public struct NoImageDecodeRecipe: ImageDecodeRecipe {
    public static var identity: ImageDecodeRecipeIdentity {
        ImageDecodeRecipeIdentity(
            namespace: "Iris.NoImageDecodeRecipe",
            semanticVersion: 1
        )
    }

    public init()
}
```

`ImageDecodeRecipeIdentity` 使用稳定 namespace 与语义版本表达 Recipe 类型，不使用 `ObjectIdentifier`。`ImageDecoderIdentity` 包含稳定 namespace、语义版本，以及一个类型安全擦除的 `Hashable & Sendable` 配置值；动态类型和值共同参与 equality。`DecoderScopeIdentity` 由 ordered registration Identity 列表确定性组成，每个 registration 同时绑定 Decoder Identity 与它声明消费的 Recipe Identity。首版先使用这些结构值完成进程内 equality，持久编码留给图片缓存实施。

所有被 Identity 擦除的配置值，以及 Recipe 自身的 equality/hash，都必须是不可变 snapshot，并在相关 Work/Scope 生命周期内稳定。`Hashable & Sendable` 不足以让一个会原地修改哈希字段的引用对象变安全。

```swift
public struct ImageDecodeRecipeIdentity: Hashable, Sendable {
    public let namespace: String
    public let semanticVersion: UInt

    public init(namespace: String, semanticVersion: UInt)
}

public struct ImageDecoderIdentity: Hashable, Sendable {
    public init<Configuration: Hashable & Sendable>(
        namespace: String,
        semanticVersion: UInt,
        configuration: Configuration
    )
}

struct DecoderRegistrationIdentity: Hashable, Sendable {
    let decoder: ImageDecoderIdentity
    let recipe: ImageDecodeRecipeIdentity
}

struct DecoderScopeIdentity: Hashable, Sendable {
    let registrations: [DecoderRegistrationIdentity]
}
```

这不是两份互不相关的列表：Decoder 与 Recipe 的绑定关系本身就是路由语义。相同 `[Decoder A, Decoder B]` 分别绑定 `[Recipe X, Recipe Y]` 和 `[Recipe Y, Recipe X]` 时，registration 列表不同，Scope 也必须不同。registration 的顺序同样参与 identity，因为 ordered chain 的优先级会改变结果。

internal `AnyImageDecodeRecipe` 同时保存 Recipe Identity、具体 Swift 类型 token 与擦除后的值。类型 token 只用于安全反解，不进入持久 Identity；Hashable 擦除同时比较动态类型和值。相同 Recipe Identity 若对应不同具体 Swift 类型属于 identity collision，必须在配置建立时明确失败，因此运行时类型 token 不需要再进入 Scope Identity。

Recipe 是会改变输出的强类型纯值：

- 每次请求最多携带一个 Recipe；
- 多个参数由具体 Recipe 自己组合；
- Recipe 不持有闭包、Task、Session、Decoder 或可变 Service；
- 长生命周期服务由配置好的 Decoder 实例持有；
- 会改变输出的服务必须在 Decoder scope 内不可变，或把其稳定 revision 捕获进 Decoder Identity；服务更新时重建 Decoder/configuration，不在相同 scope 下热改结果语义；
- Recipe 的稳定类型 Identity 与完整值自动进入 Decode Work Identity；
- 使用者不再维护另一份 identifier 字符串。

`ImageDecodingContext` 不包含：URL、Response、缓存来源、探测格式、原始尺寸、orientation、帧数、priority、executor、内存预算、播放设置或具体 View/展示对象。`ImageDecodingTarget` 是像素结果意图，不是 UI 对象。

首版固定自动应用 orientation，并使用系统默认颜色/HDR 行为。未来如果允许调用方逐请求改变这些结果语义，必须同时加入 Context 与 Identity，不能只增加一个运行选项。

## Decoder 协议

```swift
public protocol ImageDecoder: Sendable {
    associatedtype Recipe: ImageDecodeRecipe = NoImageDecodeRecipe

    var identity: ImageDecoderIdentity { get }

    func decode(
        _ data: Data,
        context: ImageDecodingContext<Recipe>
    ) async throws -> ImageDecodingResult
}

public enum ImageDecodingResult: Sendable {
    case unsupported
    case decoded(ImageContainer)
}
```

语义：

- `.unsupported`：Decoder 确认自己不识别该完整 Data，继续尝试下一个；
- `.decoded`：成功产生完整领域结果；
- `throw`：Decoder 已识别或接管格式，但内容损坏、超出安全限制或解码失败，链立即停止；
- 所有 Decoder 都 `.unsupported`：返回明确的 unsupported-format 错误；
- Consumer cancellation：只结束该 Consumer 的 Subscription；只有最后一个 Consumer 离开后，Work Pool 才取消 underlying decode Task，Decoder 只观察这次底层 Task cancellation。

首版输入永远是完整 Data，因此不增加 `.needMoreData`。未来渐进式解码需要独立 Decoder Session 和三态 probe，不能把 partial/final 状态塞回这个终值协议。

Decoder `identity` 描述配置好的实现及会改变输出的长期配置。内置 Decoder 使用 Iris 稳定 namespace 与语义版本；自定义 Decoder 的配置若改变输出，其 Identity 也必须改变。

严格确定性合同是：同一 Encoded Data Work Identity、同一 Context 与同一 Decoder Scope 必须产生同一领域结果。Decoder 不得在相同 Identity 下依赖时间、随机值、可变远端资源或未进入 revision 的可变 Service；否则 Decode Work 合并与后续缓存身份都不成立。

## Decoder chain 与 Recipe 路由

配置对象持有 ordered type-erased Decoder：

```text
ImageDecoderConfiguration
├── DecoderScopeIdentity
└── [AnyImageDecoder]
```

类型擦除只发生一次，并保留：

- Decoder Identity；
- Recipe 类型 Identity；
- Recipe 值的类型安全检查；
- decode 调用；
- `.unsupported` 与失败语义。

路由规则：

1. 没有 Recipe 时，按注册顺序尝试全部 Decoder；每个 Decoder 收到自身 Recipe 类型、但 `recipe == nil` 的 Context；
2. 携带 Recipe 时，只有声明相同 Recipe Identity 且能安全还原具体 Recipe 类型的 Decoder 可以消费该值；多个 Decoder 可以共享同一 Recipe 类型并继续按注册顺序尝试；
3. 找不到匹配 Decoder 时明确失败，不能静默忽略 Recipe；
4. 匹配 Decoder 返回 `.unsupported` 后，不允许无 Recipe 的默认 Decoder 忽略调用方意图并产生另一种结果；
5. 同一 Recipe Identity 映射到不同具体 Recipe 类型属于配置冲突；相同具体 Recipe 类型由多个 Decoder 使用是合法的 ordered chain。

没有 Recipe 的格式扩展仍按普通 ordered chain 工作。内置顺序首版为 SVG Decoder 在前、ImageIO Decoder 兜底。

## Decode Work Identity

```text
DecodeWorkIdentity
= EncodedDataWorkIdentity
+ ImageDecodingTarget
+ erased Recipe Identity and value
+ DecoderScopeIdentity
```

具体值使用结构化 `Hashable`，不先压成不可逆哈希字符串。

- 源格式、原始尺寸、orientation 和帧信息由同一 encoded value 确定，不重复进入 Identity；
- priority、取消和运行时 Decoder Session 不进入 Identity；
- Work Pool 只合并严格相等的 Identity；
- “大图可以满足小图”属于未来 Cache compatible lookup，不属于 equality；
- Decoder scope 由 ordered `(Decoder Identity, Recipe Identity)` registration 及 Decoder 的结果相关配置形成；
- `DecodeWorkIdentity` 含进程内 opaque token，整体不可序列化，也绝不复用为最终图片缓存 Key；
- 最终图片缓存身份未来由稳定资源/缓存身份、Target、Recipe、Decoder scope 与 Processor 语义独立构造；Target、Recipe 与 Decoder scope 的语义事实可以复用，但类型与生命周期不能和 Work Identity 混为一体。

配置完成的 Decoding 组件拥有独立 Decode Work Pool。即使当前 Pool 隔离已经能保证进程内安全，Identity 仍显式保留 Decoder scope，防止未来共享 Pool 或重构所有权时意外跨 Decoder 配置合并；共享最终图片缓存则使用上面独立的持久身份。

## ImageContainer 与动画交接

```swift
public struct ImageContainer: @unchecked Sendable {
    public let image: PlatformImage
    public let animation: ImageAnimation

    public init(image: PlatformImage, animation: ImageAnimation)
}

public enum ImageAnimation: Sendable {
    case poster
    case animated(AnyImageAnimationSource)
}

public protocol ImageAnimationSource: Sendable {
    var frameCount: Int { get }
    var repetition: ImageAnimationRepetition { get }
    func makeSession() -> any ImageAnimationSession
}

public struct AnyImageAnimationSource: ImageAnimationSource {
    public init<Source: ImageAnimationSource>(_ source: Source) throws
}

public protocol ImageAnimationSession: Actor {
    func frame(at index: Int) async throws -> ImageAnimationFrame
}

public struct ImageAnimationFrame: @unchecked Sendable {
    public let image: PlatformImage
    public let duration: Duration

    public init(image: PlatformImage, duration: Duration) throws
}

public enum ImageAnimationRepetition: Hashable, Sendable {
    case infinite
    case finite(additionalRepeatCount: UInt)
}
```

- `image` 始终可以立即展示；
- `.poster` 表示确定的静态结果；
- `.animated` 表示 Decoder 同时产出了格式无关、可供播放器消费的动画源；
- animated 不表示正在播放；
- Container 不持有 Request、Timer、播放器、UI Target 或 Consumer 播放进度；
- 不使用装有全部帧的 `UIImage.animatedImage...` 作为 `image`；
- 仅当 source 实际只暴露一张可解码图片，或当前 Decoder/系统能力从未接管该格式的动画语义时，可以返回 `.poster`；一旦 Decoder 已识别 `frameCount >= 2` 并接管动画，animation source 构造失败就是解码错误，不能静默退化为 `.poster`；
- 连 image 都无法得到时一定失败。

这是 Decoding 与未来播放器之间的最小交接：

- Source 不保存某个播放器的当前位置；
- 每个播放器创建独立 Session；
- Session 是独立 Actor，负责把格式依赖、组合帧和 prior-frame 状态隐藏在 `frame(at:)` 后；重叠调用是合法的，但必须在 Session 内线性化会读写组合状态的步骤；
- Actor 方法跨 `await` 仍可能重入。实现若把像素工作移出 Actor，必须先快照/预留所需状态，并以明确顺序提交结果，不能让两个 `frame(at:)` 交错破坏 prior-frame state；
- `frameCount >= 2`，index 越界明确失败；
- Frame duration 必须为正，格式中的零值/非法值由具体 Decoder 在建 Source 时规范化；
- repetition 只承载源文件的有限次数或无限循环 metadata；`.finite(0)` 表示只播放首次，格式特有 loop count 在 Decoder 内规范化为 additional repeat count，播放器是否遵守由展示层决定；
- `AnyImageAnimationSource` 只做一次类型擦除，并在初始化时快照、校验 `frameCount` 与 repetition metadata；
- 播放时钟、当前 index、预取窗口、暂停/恢复和 UI 生命周期仍不属于这里。

随机 index 的外观不要求底层 codec 真正随机访问；Session 可以顺序推进或重建内部状态，但不同 Session 不能共享可变播放进度。

## 默认 ImageIO Decoder

ImageIO Decoder 使用完整 Data 创建 `CGImageSource`，并在实现内部进行最小 claim 判断：

- Data 不具有已知 ImageIO 格式签名且无法建立 source 时返回 `.unsupported`；
- Data 具有已知 PNG/JPEG/GIF/WebP/APNG 等签名但 source/status 创建失败时抛出损坏数据错误，不允许 fallback；
- 一旦 ImageIO 已识别格式，后续属性、尺寸或像素解码失败必须抛错；
- Target 存在时使用 ImageIO thumbnail/downsample API，并应用 orientation transform；`kCGImageSourceThumbnailMaxPixelSize` 只承诺最大宽高，不承诺精确产出预估尺寸；
- 没有 Target 时按原始尺寸创建 CGImage；
- 像素工作在 Decode Work Pool 的 `@concurrent` operation 中运行，不在 MainActor 或 Work Pool Actor 上运行；
- 最终一步按平台建立 UIImage/NSImage；
- 多帧 GIF 产生可展示 image，并通过已冻结的 source/session/frame 最小契约产生 `.animated`；APNG、WebP、HEICS 在对应 Source 落地前明确失败；
- ImageIO 支持范围以当前系统实际能力为准，不用扩展名或 MIME 预判。

默认 ImageIO Decoder 还持有配置完成的单输出画布像素准入。首版只冻结一个结果侧边界，不把它加入逐请求 Context：

```swift
public struct ImageIODecoderConfiguration: Hashable, Sendable {
    public let maximumOutputPixelCount: UInt64

    public init(maximumOutputPixelCount: UInt64) throws

    public static let defaultMaximumOutputPixelCount: UInt64 = 4_096 * 4_096
    public static let `default`: Self
}
```

`16_777_216` pixels 是首版实现候选默认值，接近一张 RGBA8 图片约 64 MiB 的量级。该数量级参考 Coil 默认 `maxBitmapSize` 的宽高各 4096，以及 SDWebImage 在 iOS 显式开启 scale-down 时采用的 60 MiB 估算阈值；Iris 只将其作为自身单输出画布 pixel admission 的初始参考，不继承 Coil 的按边自动缩放、SDWebImage 的按帧数预算与缩放语义，也不宣称它是跨格式的完整内存安全界限。冻结的产品合同是“默认有限、配置完成、按 Target 上界约束实际输出像素”；具体默认数字在稳定 API 前仍需由 Iris 的静态、HDR 与动画 fixtures 在代表性设备上校准。调用方可以在创建 Decoder 时给出另一个正值；零值由初始化拒绝。配置不可热改，并作为 `ImageDecoderIdentity` 的配置值参与 Decoder scope。

检查顺序冻结为：

1. 建立只读取 metadata 的 `CGImageSource`，取得源/画布尺寸与 orientation；
2. 结合 Target 算出此次输出允许使用的最大像素宽高；没有 Target 使用原始尺寸，有 Target 使用同一 aspect-fit、不放大规则形成准入上界；
3. 使用 `UInt64` 和无溢出乘法验证该上界的 `width * height <= maximumOutputPixelCount`；超限时在创建 CGImage/thumbnail 或栅格 buffer 前失败；
4. 像素创建后核对实际 CGImage 的 scalar、Target 逐轴上界与 `maximumOutputPixelCount`；任何越界都失败，但不要求实际尺寸接近预估上界，安全的 undersize 输出合法。

动态图片使用同一 Target 解析出的输出画布，因此 poster 与 Animation Session 产生的每一帧都受同一单帧像素上限约束。建立 animation source 前必须先验证画布；Session 在实际创建帧像素前继续执行同样的检查。超限是明确失败，不允许静默自动缩小、截断帧数或退化成 `.poster`。

这条限制故意不按**源文件总像素**拒绝：一个很大的 Raster 若有安全 Target，应直接 downsample 后通过。首版也不加入最大边长、总帧数、全部动画帧总像素、并发 Decode 总预算、动态内存压力或像素格式精确 byte cost；这些需要独立证据和调度策略，不能伪装成这一条 pixel admission 已经解决。

## SVG Decoder

SVG 是首版产品范围，并作为 `.poster` Decoder。现有迁移基线已经明确：

- `NetworkImage-iOS/Sources/SVG/SVGDocumentClassifier.swift`：安全识别 SVG 根元素与 namespace；
- `NetworkImage-iOS/Sources/SVG/SVGDecoder.swift`：encoded admission、SwiftDraw 解析，以及“已接管后失败不 fallback”；
- `NetworkImage-iOS/Sources/SVG/SVGRasterizer.swift`：按 Target aspect-fit 栅格化和跨平台 PlatformImage 建立；
- 现有 encoded 8 MiB、bitmap 32 MiB、单边 8192 像素限制迁移为配置完成的 Decoder policy，不进入逐请求 Context；
- 旧 `ImageDataDecoder`、`ImageRequest.Target` 与 `PlatformImage?` API 不迁移，只复用经过测试的内部算法和 fixtures。

具体行为：

- 迁移现有 `SVGDocumentClassifier`，非 SVG 返回 `.unsupported`；
- 已识别但 XML/文档无效时抛错，不落到 ImageIO；
- 迁移 encoded byte、bitmap byte 与最大尺寸准入限制；
- 直接按 Target 栅格化为 CGImage，再建立 PlatformImage；
- 不经过普通 Processor；
- Decoder Identity 必须包含解析器/栅格化语义版本与结果相关配置。

当前依赖来源为 [swhitty/SwiftDraw](https://github.com/swhitty/SwiftDraw)，迁移基线是 `0.29.0`、resolved revision `82699f4bdf2f075793cfa0d392eb27c59b41a3fe`。其 Package 声明 macOS 10.15、iOS/tvOS 13、watchOS 6 与 visionOS 1，低于 Iris 部署目标；许可证为 zlib-style 宽松许可，直接依赖没有强 copyleft 风险，若未来 vendoring/复制其源码则必须保留声明并标记修改。

当前本地历史产物只能证明 macOS 与 iOS/tvOS/watchOS/visionOS Simulator 编译过，尚不能证明全部 device target 与 Mac Catalyst。因而依赖选择和 SVG 的首版验收仍有一个明确 delivery gate：在把 SwiftDraw 加入 Iris manifest 前确认继续直接依赖的决定，并对锁定 revision 执行 clean multi-platform build；device/Catalyst 未通过时必须回到依赖边界讨论，不能把“Package 声明支持”写成已经验证。这个 gate 不改变通用 Decoder 协议，也不阻塞 fake Decoder 与 ImageIO 主链实施。

QOI 不要求内置，但测试中提供一个极小 fake QOI Decoder，用来证明 ImageIO 完全不支持的格式可以通过同一接口产出 ImageContainer。

## 并发与取消

- Decoder 与 Recipe 必须 Sendable；
- 配置完成后 Decoder chain 不可变；
- 每个 Decoder 可能被并发调用，不能把一次工作的可变 session 放在共享实例属性中；
- 每个 Animation Session 是独立 Actor；同一 Session 的重叠取帧不得造成数据竞争或破坏 prior-frame state；
- Decode 重工作由 Work Pool 的 `@concurrent` runner 执行；
- 相同 Decode Identity 只执行一次，并向多个 Consumer 分发同一不可变 Container；
- 一个 Consumer 取消不影响其他 Consumer；
- 最后一个 Consumer 离开时取消底层 decode Task；
- 同步 ImageIO/CG 调用不一定立即响应 cancellation，因此 Decoder 应在昂贵阶段边界检查取消，但首版不虚构可中断的系统 API。

## 错误语义

Decoding 至少区分：

- 所有 Decoder 都不支持；
- Recipe 没有匹配 Decoder；
- Decoder 配置冲突；
- 已识别格式但数据损坏；
- Target 无效或像素尺寸溢出；
- 资源安全限制拒绝；
- PlatformImage 创建失败；
- Consumer cancellation。

具体 Decoder 可以保留自己的细粒度错误。Decoding 不把所有失败压成一个没有 underlying error 的 `.decodingFailed`。

## 测试方案

### Context 与 Identity

- 非法 size/scale 被拒绝；
- 相同 Encoded Data Work Identity、Target、Recipe 与 Decoder scope 产生相等 Decode Work Identity；
- 同一份 bytes 使用两个独立 opaque token 时不合并；Identity 不等不能被解释为 bytes 不同；
- 同一共享 producer 发布的 `EncodedImageData` 被多个 Consumer 传递时保持相同 Identity；
- 任一结果语义改变都会改变 Identity；
- priority 与取消不改变 Identity；
- Identity 使用结构化相等性，不依赖持久化 `hashValue`；
- 不同 Decoder 配置不会错误合并；
- 相同 Decoder 列表但 Recipe 绑定关系互换会产生不同 Decoder scope；
- registration 顺序改变会改变 Decoder scope。

### Decoder chain

- 前一个 `.unsupported` 后继续下一个；
- 已接管后抛错会停止，不被 fallback 掩盖；
- 全部 unsupported 产生明确错误；
- Recipe 精确路由到匹配 Decoder；
- Recipe 缺少匹配实现明确失败；
- 相同 Recipe Identity 映射到不同具体 Recipe 类型时配置失败；
- 多个 Decoder 使用相同具体 Recipe 类型是合法的，并保持注册顺序；
- fake QOI Decoder 能绕过 ImageIO 支持新格式。

### Decode Work Pool

- 同一 Identity 的并发请求只调用一次 Decoder；
- 不同 Target 或 Recipe 独立执行；
- 单个 Consumer 取消不影响共享结果；
- 最后取消会取消 decode Task；
- 旧 generation 完成不能污染新工作。

### ImageIO 与 SVG fixtures

- PNG/JPEG 原始尺寸与 Target downsample；
- Target 路径允许 ImageIO 产生小于预估上界的合法缩略图，同时继续拒绝任一轴或像素总数越界；
- orientation 应用正确；
- 不放大 Raster；
- GIF 按当前系统能力得到 poster 或 animated；
- APNG/WebP/HEICS 在动画 Source 落地前明确失败，落地后再补 poster/animated fixtures；
- source 实际只有单帧、或当前平台 Decoder 未接管动画能力时可以得到 poster；
- 已识别为多帧后，animation source 构造失败会抛错而不是降级为 poster；
- 无 Target 时，输出像素超过默认 ImageIO limit 会在像素创建前失败；
- 大源图提供安全 Target 时按目标输出像素准入，不因源尺寸本身被拒绝；
- 恰好等于 pixel limit 允许解码，超过一个像素明确失败；
- 动画 poster 与后续每一帧都遵守同一输出画布 limit，超限不静默降级为 poster；
- width × height 溢出或恶意 metadata 被安全拒绝；
- 损坏的已识别格式抛错；
- 合法 SVG 按 Target 栅格化；
- 非 SVG 不接管；
- 损坏 SVG 不回退；
- 资源限制可确定触发；
- 同一 fixture 在全部声明平台至少完成编译，平台相关像素断言放在对应测试条件内。

### Animation Session

- 两个重叠 `frame(at:)` 调用不会数据竞争或破坏 prior-frame state；
- 同一 Session 的状态转换满足实现声明的线性化顺序；
- 两个独立 Session 不共享播放进度或可变组合状态；
- 非法 index 与非正 duration 由公共构造/调用边界明确拒绝。

测试使用仓库内最小 fixture，不访问网络，不依赖 UI 播放时钟。

## 实施顺序

1. 定义 PlatformImage、Target、Encoded input 与基础错误；同步完成 SwiftDraw 依赖选择与 clean multi-platform delivery gate；
2. 定义 ImageContainer / ImageAnimation 的静态语义；
3. 定义 Recipe、Decoder 及一次类型擦除；
4. 定义 Decoder scope 与 Decode Work Identity；
5. 接入 Decode Work Pool，先用 fake Decoder 验证链和并发合同；
6. 实现带输出像素准入的静态 ImageIO Decoder 与跨平台图片适配；
7. 按相同像素准入和已冻结的最小 source/session/frame 契约实现 ImageIO 动态源；
8. delivery gate 通过后迁移现有 SVG 实现与 fixtures；
9. 完成 fixture、取消与全平台构建验证，并在稳定默认值前完成代表性设备的像素/内存校准。

Decoding 完成不依赖 Network 完成。测试直接构造 `EncodedImageData`，验收终点是稳定地产生 ImageContainer。

## 本轮保留的问题

- animation frame 的规范化时长下限与 repetition 的最终类型命名；
- SVG 是否继续直接依赖 SwiftDraw，以及 clean device/Catalyst 构建结论；
- 二级 Store 是否提供满足原子 snapshot、scope 与 ABA 要求的可选 entry revision；
- Recipe、Decoder scope 与最终图片缓存 Key 的规范持久编码；
- HDR、颜色与 orientation 何时从固定策略升级为逐请求结果语义；
- 渐进式 Decoder Session 与 Preview 广播；
- ImageIO 的总帧数、动画总像素、并发 Decode 总预算与动态内存压力策略。

这些问题保持显式，不通过万能 Context、Extras 或隐藏 fallback 提前解决。
