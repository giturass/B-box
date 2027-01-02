# 与 sing-box-for-android 的差异

本文记录 Android 应用相对上游的当前差异。项目约束见 [AGENTS.md](AGENTS.md)，核心补丁见 [libbox.md](libbox.md)，Flutter 界面的来源及使用情况见 [flclash.md](flclash.md)。

## 比较基线与应用身份

| 项目 | 当前值 |
| --- | --- |
| 仓库 | [giturass/B-box](https://github.com/giturass/B-box) |
| Android 上游 | [SagerNet/sing-box-for-android](https://github.com/SagerNet/sing-box-for-android)，`dev` 分支 |
| 已合并的比较基线 | [`176cc080b440283b41133efaecd086ff4e3f34c3`](https://github.com/SagerNet/sing-box-for-android/commit/176cc080b440283b41133efaecd086ff4e3f34c3)，`1.15.0-beta.8` |
| B-box 版本 / versionCode | `1.0.6` / `754`，以 [version.properties](version.properties) 的 `VERSION_NAME` / `VERSION_CODE` 为准 |
| 应用名 / Gradle 根项目名 / APK 前缀 | `B-box` |
| 安装包名 / applicationId | `io.ericlee.bfa` |
| 源码 namespace / 包路径 | `io.nekohasekai.sfa` |
| Android / flavor | API 24（Android 7.0）起，`play` / `other` |

应用版本独立于 Android 上游基线、核心标签与 FlClash 参考提交；版本和更新规则见 [应用版本与应用内更新](#应用版本与应用内更新)。以上描述当前源码，不表示已有 Release 包含全部改动。

品牌、安装身份及组件约定：

- 应用标签、Gradle 根项目名和 APK 前缀统一使用 B-box。用户提供的黑白 B 字与开箱图形保存在 [artwork/bbox.png](artwork/bbox.png)，[GenerateLauncherIcons.java](tools/GenerateLauncherIcons.java) 支持方形 PNG/JPEG，统一保存 PNG 源图并生成普通/圆形、自适应、主题单色、通知、[商店](app/src/main/ic_launcher-playstore.png)及 Flutter 关于页图标；单色轮廓按颜色饱和度及暗部提取，白色背景和图案留空保持透明。保留上游许可和非官方分支说明，不改写真实来源名称。
- namespace、Kotlin/Java 类路径、AIDL 描述符及 RootServer 反射类名继续使用 `io.nekohasekai.sfa`。Provider authorities 使用 `${applicationId}`，服务控制和 USB/Taildrop 等广播使用 `BuildConfig.APPLICATION_ID` 或运行时包名。
- 可与原版 SFA 并行安装，私有配置和数据相互独立；原版数据需导出/导入。Flutter 迁移沿用 B-box 既有安装身份、数据库及配置，不以换 UI 为由清空数据。

## 界面替换与 Android 桥接

上游 Compose 页面、导航、编辑器、CameraX/MLKit 原生扫码及相关依赖和无引用资源已移除，所有页面由 Flutter 提供。`compose/` 只保留 [MainActivity.kt](app/src/main/java/io/nekohasekai/sfa/compose/MainActivity.kt) 和 [ShareActivity.kt](app/src/main/java/io/nekohasekai/sfa/compose/ShareActivity.kt) 两个稳定 Android 组件名，均继承 `BoxActivity`。

下表的原生路径以 `app/src/main/java/io/nekohasekai/sfa/` 为前缀。

| 区域 | 路径 | 当前职责 |
| --- | --- | --- |
| Flutter 宿主 | `flutter/BoxActivity.kt` | `:ui` 进程中的启动器/分享入口、系统文档/权限/安装交互与平台视图 |
| 原生宿主 | `flutter/BoxHost.kt`、`flutter/BoxBackend.kt` | 默认进程中的服务状态、配置应用/恢复、Intent 状态和原生生命周期 |
| 通道与命令 | `flutter/BoxBridge.kt`、`flutter/ipc/` | 保留 `io.ericlee.bfa/box` MethodChannel 与 `io.ericlee.bfa/events` EventChannel，通过内部 Binder 对接默认进程的配置、工具和设置 |
| 原生状态 | `backend/` | 仪表盘、分组、连接、日志、NetBird、Tailscale/Taildrop、诊断和认证状态模型 |
| 平台视图 | `flutter/BoxBrowserFactory.kt`、`flutter/BoxTerminalFactory.kt` | 统一 VPN 认证 WebView 与 Ghostty 终端嵌入 Flutter，不回到旧 Compose 对话框 |
| 服务与数据 | `bg/`、`database/`、`utils/` | 保留 sing-box 服务、Room、订阅更新及本地/远程命令目标 |
| 终端会话 | `terminal/` | 默认进程持有 Shell/SSH 连接和 Ghostty 状态；内部 Binder 与文件描述符向 UI 提供终端镜像 |
| 应用查询 | [vendor/](app/src/main/java/io/nekohasekai/sfa/vendor/) | 普通、Root/Shizuku 应用查询和托管列表扫描；API 24+ 实现及依赖由 `play` / `other` 共用 |

Android 和核心统一使用 sing-ffi：Kotlin 调用包级函数，状态/配置使用值类型与列表，引用对象按上游要求显式释放；Go 的业务 `Close()` 在引用对象上为 `goClose()`，不能用释放引用的 `close()` 代替任务取消。配置修订、原子保存、服务确认和失败恢复继续沿用 B-box 流程，旧 gomobile 类、StringBox、迭代器及兼容绑定不再保留。构建入口见 [核心说明](libbox.md#构建与工作流)。

统一 VPN 状态由 [VPNStatusViewModel.kt](app/src/main/java/io/nekohasekai/sfa/backend/tools/VPNStatusViewModel.kt) 提供，直接采用上游 `VPNEndpointStatus` / `VPNAuthChallenge`；[VPNWebViewBrowser.kt](app/src/main/java/io/nekohasekai/sfa/backend/tools/VPNWebViewBrowser.kt) 采用新版浏览器回调与 Cookie 流程（含 F5 SAML）。Flutter 使用 `tools.vpn.submit`、`tools.vpn.browser`、`tools.vpn.requestDeviceCode`，每次响应复核端点类型、标签和 challenge ID；退出页面只关闭本地界面。浏览器完成事件包含完整目标身份；请求响应头的认证使用外部登录及手工 Header/Cookie 响应，不伪称 WebView 可以读取响应头。页面字段与入口见 [界面说明](flclash.md#导航与交互约定)。

[NetBirdViewModel.kt](app/src/main/java/io/nekohasekai/sfa/backend/tools/NetBirdViewModel.kt) 只在前台且当前会话的端点详情可见时订阅该端点。打开详情绑定远端 ID、端点标签和页面实例，登录、退出、网络开关、出口选择及 Ping 还需匹配订阅代次。迟到的结果及旧页面的取消请求不能影响新订阅。网络开关等待内核回报，命令失败恢复原值。设备名由 [PlatformInterfaceWrapper.kt](app/src/main/java/io/nekohasekai/sfa/bg/PlatformInterfaceWrapper.kt) 的 `deviceHostname()` 提供。

Taildrop 直接采用上游拉取式 `SendTaildropFiles`，Android 打开用户选择的文件描述符后，由核心按需拉取指定大小的字节块，EOF 返回空块；会话完成、失败、取消及前台启动拒绝均清理全部文件，不再向旧发送流逐块推送。取消发生在 lazy worker 启动前时传播取消，不返回成功移交的 ID。文件分享、前台服务启动确认和失败恢复保留。静态 USB/IP 端点按上游只读状态隐藏共享操作，原生接口同样拒绝写操作。Ghostty 使用上游 `0.1.0-alpha03` 与共享配置解析器，删除 B-box 的重复解析器。 Tailscale 节点操作按当前目标和运行状态校验。停止或丢失端点时取消对应收件箱与 Ping，显式进入 Stopped 时关闭同一目标的 SSH 会话。

Shell 会话直接采用上游 `ShellSession.stderrFD()`。管道模式分开传递标准输出和标准错误，PTY 返回 `-1`。[IRootShellSession.aidl](app/src/main/aidl/io/nekohasekai/sfa/bg/IRootShellSession.aidl) 在原方法后追加可空的 `getStderrFD()`。Root 服务复制描述符，调用侧持有至会话关闭，接收失败时同时清理已取得的描述符和远端会话。

### UI 与后台进程

[AndroidManifest.xml](app/src/main/AndroidManifest.xml) 将两个稳定 Flutter Activity 放入 `${applicationId}:ui`。默认进程运行 Room、Settings、配置事务、libbox、VPN/代理服务、订阅更新、Taildrop/USBIP 和终端连接；UI 的 Application 安装独立 JVM 崩溃记录入口，初始化相机所需的 ML Kit 与 [UiProcessLifecycle.kt](app/src/main/java/io/nekohasekai/sfa/flutter/UiProcessLifecycle.kt)。

全部 UI Activity 不可见且没有配置重建或待处理外部交互时，[UiExitPolicy.kt](app/src/main/java/io/nekohasekai/sfa/flutter/UiExitPolicy.kt) 开始后台闲置计时。生产由 [UiIdleJobService.kt](app/src/main/java/io/nekohasekai/sfa/flutter/UiIdleJobService.kt) 向 Android JobScheduler 请求 5 分钟后的任务；该服务位于 `:ui`，只允许持有系统 `BIND_JOB_SERVICE` 权限的绑定。系统到期绑定会解冻 UI 及其绑定的原生宿主，再取消在途 UI 请求，等待配置的失败恢复、设置刷盘和 Intent 快照完成。5 分钟是最早退出时间，Doze、系统负载及任务配额可能推迟执行，任务截止时间不构成准时执行的保证，依据见 Android 官方 [JobInfo.Builder 源码](https://android.googlesource.com/platform/frameworks/base/+/refs/heads/main/apex/jobscheduler/framework/java/android/app/job/JobInfo.java)。

计时期间保留 UI 进程，返回前台会取消系统任务和退出；再次进入后台重新等待完整 5 分钟。配置重建以及等待文档选择、VPN/系统权限、USB/Shizuku 授权或安装器结果时取消计时，条件解除且仍在后台后重新计时。[UiIdleTrigger.kt](app/src/main/java/io/nekohasekai/sfa/flutter/UiIdleTrigger.kt) 使用每次计时独立的随机 token 与单调时钟截止时间，拒绝过早、重复或旧进程遗留的任务；系统因遗留任务冷启动 UI 进程时不打开 Activity 或创建 Flutter 页面。已开始的退出恢复在取消后仍等待原生屏障完成，新计时不会提前结束旧任务的系统绑定，等待恢复的时间计入新后台时段。完成任务通知经过普通主线程队列后，再核对前台状态、外部交互和进程名，仅结束当前 `:ui` PID。恢复或落盘失败、系统停止任务时保留 UI 进程，后续生命周期变化重新计时。

`BoxUiService` 与 `BoxTerminalService` 均为默认进程的非导出绑定服务，新增 AIDL 独立于既有服务与 Root Binder。应用通道沿用 Flutter 编码，跨 Binder 只传匿名文件描述符，配置正文、备份和日志大消息不会占用 Binder 的整块消息缓冲。UI 与原生连接断开后，在途请求失败；重连恢复 Activity 身份、前台状态与事件订阅，并重新取得当前后端快照。

[CrashReportManager.kt](app/src/main/java/io/nekohasekai/sfa/bg/CrashReportManager.kt) 将 UI 的 JVM 日志与应用/进程元数据写入独立私有暂存目录，记录时不调用 libbox。默认进程启动或刷新报告时将其归档到既有报告列表，保留归档失败的原件；UI 报告不消费主进程的待归档日志或 `configuration.json`。正常后台结束 UI 不产生 JVM 异常报告。

[BoxIntentState.kt](app/src/main/java/io/nekohasekai/sfa/flutter/BoxIntentState.kt) 按 Activity 的稳定 token 保存排队及未完成的导入/分享，每次输入都有独立 UUID。输入交付和退出快照以 AtomicFile JSON 写入私有 `noBackupFilesDir`，仅保存消费所需的身份、文本和 URI；新 UI 恢复未完成项，导入关闭或保存后按 ID 确认完成，真正结束 Activity 时清理该状态。前台恢复会重投未确认输入，Flutter 合并当前持有或已完成的相同 ID，保留用户再次打开同一 URI 的独立输入；表单结束但确认中断时仅重试确认。相同 token 的新宿主等待旧宿主完成恢复后再接管，旧格式快照在读取时迁移。

默认进程保留终端完整 VT/滚屏、SSH 与 Shell 传输。新 UI 通过 Ghostty 快照恢复显示，并经文件描述符传输输入与输出；UI 退出只分离镜像，已建立的终端会话继续运行。输出确认协调终端查询回复，避免主/UI 两个解析器重复响应。Flutter 返回时重新建立页面和表单，持久配置、设置、后台服务与已建立的终端会话由原生后端恢复。

`profiles.scan.image` 复用 Android 文档选择器，以 `image/*` 筛选图片。Android 在后台线程用与 `mobile_scanner` 相同的内置 ML Kit 模型读取所选 URI，只向 Flutter 返回识别出的二维码文本。取消选择返回空值，图片选择和解码可在相机权限被拒绝时使用。

`nodes.share` 按所选配置 ID、内容修订和节点名称读取本地配置。在配置互斥锁内生成分享内容，返回前复核本机会话。节点凭据只随该请求返回给分享页。用户点击系统分享时复用 `share.text` 的 Android 文本选择器。交互和可用格式见 [节点分享](flclash.md#节点分享)。

Flutter 配置是 sing-box JSON，分组、可选节点、延迟和模式由 libbox 提供；自动组不可手动选择。VPN 授权、前台服务、连接管理、日志、流量、本地/远程会话及路由保持原有能力边界。具体布局、语言、卡片与工具入口见 [flclash.md](flclash.md)。

NetBird、Tailscale 端点/节点/出口节点/Ping、Taildrop 收发与分享、SSH/Root/Shizuku 终端、Ghostty 设置和导入字体、统一 VPN 端点认证（含 OpenConnect、OpenVPN、IKEv2、SSTP）、USB/IP 和网络诊断通过 Flutter 页面使用现有后端。崩溃/OOM/电量报告的存储、读取和导出桥接仍保留，既有报告及设置数据不因界面入口调整而清理；当前入口范围见 [导航与交互约定](flclash.md#导航与交互约定)。

`ready` 保留 Settings/libbox 初始化、版本、仪表盘、配置、设置、界面偏好和待处理 Intent；配置、设置和偏好独立读取并发执行，不等待 LAN、工具与诊断快照。次要状态通过 EventChannel 同步，通道重连补发已有 LAN、工具、诊断、传输和终端状态；Flutter 不用迟到的启动快照覆盖已收到的新事件。

[BoxTools.kt](app/src/main/java/io/nekohasekai/sfa/flutter/BoxTools.kt) 按可见消费者订阅 USB/IP 状态和诊断出站列表。Tailscale 与统一 VPN 端点在前台且当前服务/远程会话可用时继续订阅，保留认证及来件状态；工具详情不可见时只编码 Tailscale 端点状态、认证链接和文件数量，进入详情后补发节点数据。工具事件去重，传输操作与终端生命周期沿用原后端；Flutter 通知范围见 [界面状态约定](flclash.md#导航与交互约定)。

Flutter 从 `ready` 和配置/设置变更事件取得配置列表与设置，工具快照由 EventChannel 同步。Ghostty 预览通过 [BoxTerminalFactory.kt](app/src/main/java/io/nekohasekai/sfa/flutter/BoxTerminalFactory.kt) 的原生视图使用当前终端配置；这些功能共用现有启动、事件和视图入口。

[PackageQueryManager.kt](app/src/main/java/io/nekohasekai/sfa/vendor/PackageQueryManager.kt) 在默认进程 `Application.onCreate` 初始化数据存储后注册 Root 与 Shizuku 监听（由应用进程生命周期托管），`AppChangeReceiver` 同时监听 `ACTION_PACKAGE_REMOVED`；`play` flavor 在 [app/src/play/AndroidManifest.xml](app/src/play/AndroidManifest.xml) 中显式声明 `moe.shizuku.privileged.api` `<queries>`。Root 可用性缓存继续供平台桥接使用；Shizuku 死亡监听继续重置实际服务连接，权限检查与申请由 [ShizukuAccess.kt](app/src/main/java/io/nekohasekai/sfa/vendor/ShizukuAccess.kt) 提供，应用图标读取优先使用 `PackageQueryManager.getApplicationInfo`。

[ShortcutActivity.kt](app/src/main/java/io/nekohasekai/sfa/ui/ShortcutActivity.kt) 与 [shortcuts.xml](app/src/main/res/xml/shortcuts.xml) 提供桌面快捷方式与启动器静态切换入口（`targetPackage` 指向 `io.ericlee.bfa`），运行在默认进程中，支持锁屏解锁后通过服务连接切换启停状态。Android 17（`CINNAMON_BUN`）的 `ACCESS_LOCAL_NETWORK` 权限在 [MainActivity](app/src/main/java/io/nekohasekai/sfa/compose/MainActivity.kt) 首次创建时由 [BoxActivity.kt](app/src/main/java/io/nekohasekai/sfa/flutter/BoxActivity.kt) 提前申请，不再推迟到服务启动阶段。Tailscale 端点在核心 `getAPIVersion() >= 5` 时通过 [BoxTools.kt](app/src/main/java/io/nekohasekai/sfa/flutter/BoxTools.kt) 提供重新认证能力。

## 配置、服务应用与备份

[BoxProfiles.kt](app/src/main/java/io/nekohasekai/sfa/flutter/BoxProfiles.kt) 负责导入、编辑、手动订阅更新、配置切换及局域网代理保存；[ProfileContent.kt](app/src/main/java/io/nekohasekai/sfa/database/ProfileContent.kt) 的互斥锁和内容替换流程由前台编辑和后台订阅更新共用。

[BoxRuleSets.kt](app/src/main/java/io/nekohasekai/sfa/flutter/BoxRuleSets.kt) 提供 `profiles.updateRuleSet(id, revision, tag)`，仅更新当前本地运行配置中已有的远程规则集。准入与完成时复核本机会话、所选及运行配置、保存内容修订和服务实例；下载在配置/桥接锁外执行，同一配置/tag 的在途请求拒绝重复。配置应用、停服、会话切换及宿主退出取消任务并等待 JNI worker 退出，关闭期间才附着的任务也会清理；不写 JSON、Room `lastUpdated`，不启动或重启服务。界面入口与操作状态见 [规则集编辑](flclash.md#配置页与内核差异)，下载、缓存和生效边界见 [核心说明](libbox.md#远程规则集手动更新)。

Cloudflare WARP 由 [BoxWarp.kt](app/src/main/java/io/nekohasekai/sfa/flutter/BoxWarp.kt) 接入工具页注册，协议可选 MASQUE 或 WireGuard。`warp.register` 的 `transport` 为 `http2`、`http3` 或 `wireguard`，固定所选配置 ID、内容修订和本机会话，注册期间不持有配置或桥接操作锁；完成后复核目标并调用既有 `addUIConfigNodes` 和 `ProfileContent.replaceLocked`。MASQUE 保存为当前配置 `endpoints` 中的上游原生 `masque-client` 端点；WireGuard 保存为同一配置 `endpoints` 中的 `wireguard` 端点，保存结果在 `endpoints` 中按凭据核对实际节点名称。完整 `checkConfig`、本地节点标记、原子写入、运行中服务确认及失败恢复沿用节点保存流程，保留 DNS、路由、入站、分组和订阅来源。远程会话及服务启停期间拒绝注册和写入；停服保存不自动启动 VPN。协议字段、注册绑定、网络路径与示例由 [核心文档](libbox.md#cloudflare-warp-masque) 维护。

注册成功但配置冲突或服务应用失败时，宿主仅在进程内存保留一个待保存节点；`warp.snapshot` 和失败结果只向 Flutter 返回目标、名称、传输和待保存 ID，不返回私钥或注册 token。`warp.retry` 使用新修订重试保存同一账号，保留其 MASQUE/WireGuard 协议，须先选择原目标配置；`warp.discard` 清除待保存项，`warp.cancel` 取消在途注册。进程退出后未保存账号不保留，已写入的节点随原配置导出、分享及备份保存。重复注册请求拒绝，不自动创建第二个设备账号。

XHTTP 与 VLESS Encryption 通过同一 JSON、节点导入和订阅更新入口使用。Android 继续调用既有 `checkConfig`、格式化及节点绑定，无新增 Binder 方法或数据库字段；协议字段、移植来源及构建要求见 [核心文档](libbox.md#xhttp-与-vless-encryption)。

- 保存前检查内容修订和完整 `checkConfig`，以原子写入替换内容。分项配置编辑原生 DNS、路由、规则集、入站、出站、端点和日志；原始 JSON 编辑保留配置元数据及订阅 URL。
- 网络分项通过 [BoxProfiles.kt](app/src/main/java/io/nekohasekai/sfa/flutter/BoxProfiles.kt) 的 `profiles.setNode` / `profiles.removeNode` 修改打开的配置，配置可以未被选中。两条接口在读取旧内容后复核修订，分别调用现有 libbox 节点编辑、删除绑定；引用维护及删除保护沿用 [核心节点规则](libbox.md#节点导入与配置合并)，改名在同一配置事务更新订阅来源归属。保存继续经过完整校验、原子提交、更新时间及服务确认/失败恢复，未选中配置的修改不应用到运行服务。分项编辑的条目分流及界面修订保护见 [Flutter 配置编辑](flclash.md#配置页与内核差异)。
- [BoxNodes.kt](app/src/main/java/io/nekohasekai/sfa/flutter/BoxNodes.kt) 将新建和导入节点直接追加到所选配置的 `outbounds` / `endpoints`，编辑及删除也只写该配置。节点操作固定配置 ID 和内容修订，在持久化前复核选择；停服可以保存，运行中沿用服务应用及失败恢复。没有共享节点库或运行时注入，不读取或迁移旧共享节点；订阅来源属于当前配置文件，随其备份保存。节点解析、分组成员和本地追加标记见 [核心说明](libbox.md#节点导入与配置合并)。
- 本机停服时，`BoxNodes.state()` 通过 libbox 返回当前配置的 selector/urltest 分组，随节点状态携带配置 ID 和内容修订；运行中及远程会话不读取本机分组缓存。`groups.select` 的停服路径在配置互斥锁及启动快照锁内复核本机会话、宿主/服务均已 Stopped、配置选择和修订，再写入当前配置对应的核心选择缓存；成功后发布节点/分组快照。该操作不改配置正文、Room 元数据或更新时间，不启动服务。缓存路径、命名空间及启动优先级见 [核心说明](libbox.md#配置分组与停服选择)；运行中仍使用当前会话的命令客户端。
- 默认配置是带 `TypedProfile.isDefault` 身份的实际本地配置；启动和读取配置列表时检查并在缺少时创建，即使已有配置也显示。系统名称为 `Profile file`，中文显示“配置文件”；旧系统名称 `Default profile` 更新为新名称，保留用户自定义名称及内容更新时间。默认配置可以改名和编辑内容，保持本地类型并禁止删除；创建时保留已有选择，未选择配置时自动选择默认配置。备份携带默认身份，兼容恢复匹配本机默认项，旧备份没有该身份时后续补建。
- [ProfileDefaultTemplate.kt](app/src/main/java/io/nekohasekai/sfa/database/ProfileDefaultTemplate.kt) 将模板判定与上述默认身份分开：系统默认配置直接启用内置 auto 兜底处理；普通本地文件通过当前 libbox 格式化后，与内置模板比较除 `outbounds` / `endpoints` 外的根字段，以及 auto/proxy 两组除成员和默认选择外的字段，并要求 proxy 仍包含 auto。因此已保存的普通本地模板文件，在节点添加、新节点保存、WARP、订阅导入/更新及节点删除时共用同一判定，不改不可删除的默认身份。原始 JSON、分项配置及提供完整内容的配置表单保存也清理 auto 中已有代理时的 direct；清理放在恢复本地节点注释之后，自动组无需清理时，归一化不额外改变内容或时间。分项编辑的原始出站仍需由配置显式加入分组。仅保存元数据、局域网代理开关、读取配置及启动服务不触发此清理。非模板本地文件及 Remote 文件保留自行声明的 direct 成员；修改模板根字段或分组设置后的普通文件不按模板识别。核心清理和空组兜底规则见 [核心节点说明](libbox.md#节点导入与配置合并)。
- 手动新建配置通过 `profiles.save` 显式提交空对象 `{}`，创建经 `checkConfig` 校验的本地 JSON 文件，沿用 Room、原子写入及失败恢复，并返回新文件 ID；界面流程见 [新建配置](flclash.md#配置页与内核差异)。
- 系统默认文件及原生新建请求未提供正文时仍使用 [libbox 默认模板](libbox.md#节点导入与配置合并) 的证书策略。模板更新不自动改写已有文件；旧默认和自定义配置继续使用其保存的证书设置。旧系统需要其他可信库或私有 CA 时，可通过配置 JSON 的原生 `certificate` 字段选择，保存仍经过完整校验、修订及服务应用流程。订阅节点和 WARP 追加不改变当前文件的证书策略。
- 普通应用设置、查询策略/托管扫描结果、终端设置、配置选择及服务模式通过 [RoomPreferenceDataStore.kt](app/src/main/java/io/nekohasekai/sfa/database/preference/RoomPreferenceDataStore.kt) 的确认事务保存；只有 Room 提交成功才发布缓存并向调用方返回成功。查询策略先用于扫描，成功后与其他设置一起提交。保留的同步属性写入在失败时恢复缓存，`flush()` 报告此前尚未报告的错误，较早写入的完成或失败不能覆盖后续排队的值；服务清理与广播结束不因刷盘失败中断。字符串集合按 UTF-8 字节长度编码，支持中文及 emoji。
- 本地配置创建时在 Room 记录时间，原始 JSON 编辑、分项配置编辑及局域网入站变更成功保存内容时更新 `lastUpdated`；无内容变化和仅编辑名称等元数据不刷新时间。保存或应用失败与内容一起恢复旧时间。远程配置的该字段仍表示订阅更新时间，手动 JSON 编辑不覆盖它；没有时间记录的旧配置保持未知。界面展示见 [flclash.md](flclash.md#配置页与内核差异)。
- 运行中修改选中配置需应用到服务：模式相同时重载，模式变化时停止并重新走权限/启动流程。需要重启时通过 [ServiceStartResult.kt](app/src/main/java/io/nekohasekai/sfa/flutter/ServiceStartResult.kt) 等待 Started 回调；失败或超时恢复旧文件/设置并尝试恢复原服务。停服时普通保存不会自动启动 VPN。
- [Settings.kt](app/src/main/java/io/nekohasekai/sfa/database/Settings.kt) 的 `detectServiceMode()` 在 `Dispatchers.IO` 内查询选中配置、读取文件并调用 libbox 判断 TUN 入站，避免主线程应用配置时阻塞界面。读取或解析失败沿用普通服务模式回退，协程取消继续向调用方传播。
- 内核设置“关闭弃用警告”在未保存该键时默认开启，保留用户明确保存的关闭值；备份恢复仍按所提供的设置键写入。
- [BoxService.kt](app/src/main/java/io/nekohasekai/sfa/bg/BoxService.kt) 的启动/重载错误和主动停止共用主线程上的停止入口，由唯一的清理任务等待启动结束、释放核心与命令服务器，再报告 Stopped。失败 RPC 返回后触发的恢复不能另起一条错误清理路径，避免迟到的清理注销恢复后实例的接收器、遗留核心及缓存文件锁。错误和运行配置发布检查启动代次，旧请求不能停止或覆盖新实例；已进入停止阶段的请求不能再启动核心。
- 原始 JSON 编辑、分项配置编辑、手动/自动订阅更新和配置切换共用 [ProfileChange.kt](app/src/main/java/io/nekohasekai/sfa/database/ProfileChange.kt) 的失败恢复流程。订阅保存或应用失败恢复旧内容和更新时间；切换失败恢复原选择及服务模式。恢复在不可取消的协程上下文完成，保留原错误及恢复错误；持久数据恢复失败时不启动未恢复的配置。
- 配置切换、选中配置的内容写入及备份恢复在持久化前检查宿主与本机服务状态，启动中或停止中拒绝修改。配置事务另用短期互斥区保护文件、选择及元数据写入，启动/重载读取同一快照；等待服务重启前释放该锁，避免启动读旧内容或与配置操作互相等待。保存预检后才发生的启停请求等待最终状态再决定是否应用。界面禁用行为见 [flclash.md](flclash.md#配置页与内核差异)。
- 运行中重载缺少 Wi-Fi 规则所需定位权限时，RPC 返回失败并回滚旧配置，确认原服务恢复后结束操作；不会发送可能在回滚后再次启动服务的定位授权回调。初次启动仍保留系统定位授权流程，停服保存后再启动也沿用该流程。运行配置快照在权限检查成功后发布。
- 删除配置在同一互斥区内检查最新选择，禁止删除当前选中的配置，停服时也需先切换到其他配置。拒绝操作不改文件、数据库、选择或服务；不再通过删除操作自动选择其他配置。
- URL 导入、手动及后台订阅更新共用 [HTTPClient.kt](app/src/main/java/io/nekohasekai/sfa/utils/HTTPClient.kt) 和可取消的核心下载接口，不设固定下载容量或总时限；协程取消在阻塞的 JNI 调用仍在运行时调用 `UIHTTPTask.goClose()`，等待网络退出；清理时先结束取消子任务，再释放 FFI 引用，接口语义见 [HTTP 与 WebDAV](libbox.md#http-与-webdav)。网络下载在配置及桥接操作锁外执行，下载失败不进入保存或服务应用。更新提交时通过 [ProfileSubscription.kt](app/src/main/java/io/nekohasekai/sfa/database/ProfileSubscription.kt) 复核配置存在、URL、类型、路径、修订、更新时间和自动更新计划；编辑、删除或另一轮更新后的旧结果不能覆盖当前数据。桥接提交另检查本地会话身份，切换会话后的迟到下载需要重试。
- [ProfileFormat.kt](app/src/main/java/io/nekohasekai/sfa/database/ProfileFormat.kt) 统一识别输入是否为完整 sing-box JSON 配置（剥离 UTF-8 BOM 并支持 JSONC 注释、导出本地节点标记、配置根字段或分组/内置出站），区分仅含节点的列表以及 Clash/SIP008/分享链接/Base64/WireGuard 等非 sing-box 格式；损坏或校验失败的完整 sing-box JSON 直接报错，不降级为节点提取。
- [BoxNodeSubscriptions.kt](app/src/main/java/io/nekohasekai/sfa/flutter/BoxNodeSubscriptions.kt) 处理 URL 导入：通用链接导入识别到完整 sing-box JSON 时，通过 `BoxProfiles.savePrepared` 创建新的 `TypedProfile.Type.Remote` 远程配置并保存完整正文、URL、自动更新及间隔；仅当显式从节点订阅页添加（`nodesOnly = true`）或内容为非完整 sing-box 格式时，才只解析代理节点并写入所选配置。节点来源导入固定配置 ID、路径、内容修订和来源快照，下载在桥接/文件操作锁外进行；提交再复核选择、文件、来源及会话身份。同一 URL 在该文件中重复导入更新原来源，不新增副本。每个文件可保留多个来源，分别保存稳定 ID、名称、URL、自动更新、间隔、更新时间和实际节点名称；明确不支持的节点保存跳过数量及按原因聚合的报告，原 URL 保留用于后续更新。旧来源和备份缺少报告字段时读取为零和空列表，元数据编辑保留上次报告。
- 来源更新通过 `ApplyUISubscriptionNodes` 只替换该来源拥有的代理节点，保留其他来源、本地节点及配置自己的 DNS、路由、入站、日志、分组和资源。节点改名同步来源归属，删除节点或保存配置时清理已消失名称；删除来源保留节点并转为本地归属。来源、跳过报告及内容由 `ProfileContent.replaceLocked` 在同一文件/Room 保存及失败恢复流程中提交，失败恢复原文件、时间、来源和报告。支持格式、端点分区、重名节点及失效引用规则由 [核心节点说明](libbox.md#节点导入与配置合并) 维护。
- [TypedProfile.kt](app/src/main/java/io/nekohasekai/sfa/database/TypedProfile.kt) 的 Parcel 版本 3 在既有字段后保存配置内的来源列表；旧版本读取为空列表，不改变 Room schema、默认文件的本地身份或原选择。Remote 单 URL 配置在手动更新和后台 [UpdateProfileWork.kt](app/src/main/java/io/nekohasekai/sfa/bg/UpdateProfileWork.kt) 中均通过 `ProfileSubscription.resolvedContentLocked` 解析远端内容：若远端返回完整 sing-box JSON，经 `checkConfig` 校验后原子替换整份配置并保留修订冲突检查与失败回滚；若远端返回非 sing-box 节点订阅，仍回退 `mergedContentLocked` 仅更新代理节点以兼容既有节点型 Remote 配置（该兼容路径含不支持节点时拒绝整次更新）。已有 `.bpf` 内容及元数据仍按完整 sing-box 配置导入。来源列表只随应用配置备份恢复，普通 JSON 导出及上游 `.bpf` 格式不额外携带多来源管理数据。
- [UpdateProfileWork.kt](app/src/main/java/io/nekohasekai/sfa/bg/UpdateProfileWork.kt) 同时调度本地/默认配置内的自动更新来源及既有 Remote 订阅，在同一互斥区内完成每个来源的保存、应用和恢复，失败请求重试。间隔计算使用 Long 秒数，避免合法长间隔溢出。[BackgroundProfileService.kt](app/src/main/java/io/nekohasekai/sfa/bg/BackgroundProfileService.kt) 通过本机服务连接确认状态，模式相同重载，模式变化及失败恢复时等待停止和 Started 回调；后台重启所需 VPN/通知权限未授予时更新失败并回滚。更新未选中配置或停服时不启动服务，远程会话不接收本机订阅的重载。
- 服务设置页的 VPN 绕过、自动重定向和动态通知开关保存后，运行中的本地服务自动停止并重新走权限/启动流程，确认 Started 后完成操作。[ServiceSettingsChange.kt](app/src/main/java/io/nekohasekai/sfa/flutter/ServiceSettingsChange.kt) 在保存或重启失败时恢复原设置，仅在设置恢复成功后尝试恢复原服务；恢复失败保留原错误与恢复错误，不启动未恢复的设置。停止状态只保存设置，远程会话不触发本机或远端重启。
- “忽略电池优化”的展示由 [UI 文档](flclash.md#导航与交互约定)维护。`battery.status` 查询本机 `PowerManager.isIgnoringBatteryOptimizations(packageName)`；`battery.open` 先复核授权并防止重复请求，再通过内部 `permission.battery` 等待系统 `ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` 页面结束，始终使用实际安装包名。现有 ActivityResult 及外部交互租约维持 UI 生命周期；结束后重新查询系统名单，仅返回实际 Boolean，取消仍为实际未授权状态。[Android 官方接口](https://android.googlesource.com/platform/frameworks/base/+/refs/heads/main/core/java/android/provider/Settings.java#1638)不提供授权输出，不能把启动成功或 `RESULT_OK` 当作已授权。Flutter 只更新 `batteryExempt` 展示字段，后端重连或较新设置事件使迟到读取失效；授权等待中若收到设置快照，或请求失败，结束等待后重新查询实际状态，避免早于授权的快照留下未授权显示。不保存此字段或重启服务；远程会话中仍是本机系统能力。
- 电池授权的原生适配使用 Android PowerManager 名单及标准请求页。相对独立保留的 FlClash 电池授权参考 [BatteryPlugin.kt](https://github.com/chen08209/FlClash/blob/86051228eff663700ad0bb88a5e30da493ab3e29/android/app/src/main/kotlin/com/follow/clash/plugins/BatteryPlugin.kt#L130)，小米 `MILLET_NO_RESTRICT_APP` 状态、PowerKeeper 专用入口、后备设置页及外部名单变化监听属于未移植的原生差异；Flutter 授权行的渲染及请求等待状态由 [UI 文档](flclash.md#导航与交互约定)维护。
- Root 自动重定向采用上游的流判断与 IPv6 DNS 数据包通道。Android 用 `ParcelFileDescriptor` 把核心 socket 交给 Root 服务。[IAutoRedirectHandler.aidl](app/src/main/aidl/io/nekohasekai/sfa/bg/IAutoRedirectHandler.aidl) 保留日志、重定向监听器、路由地址集、流判断事务 1–4，追加 `getRedirectPacket` 事务 5。旧逐流事务 0 保持退役。启动错误传递、Root 服务死亡停服及会话清理流程不变。系统 BPF map 支持范围见 [libbox.md](libbox.md#android-自动重定向兼容)。
- 局域网代理使用 libbox 原生入站变换，不引入全局 Clash 端口设置。运行时端点来自已成功启动的配置快照，避免将保存失败或未应用的配置显示为正在监听。
- [DashboardConfigCache.kt](app/src/main/java/io/nekohasekai/sfa/flutter/DashboardConfigCache.kt) 仅缓存选中配置和已启动配置的内容、修订及最近一组接口地址的 LAN 解析结果，相同内容共用缓存。刷新时以配置 ID、路径、文件时间/大小及写入代次检查保存配置；未变化时不重读内容、计算哈希或调用 LAN 解析。地址变化复用内容和修订，重新调用 LAN 解析；运行配置按成功启动快照更新。普通写入及备份恢复/回滚共用 `ProfileContent.write` 推进代次，避免同大小、同时间戳的修改漏刷。解析错误也缓存，配置/地址变化或手动刷新时重试，取消不缓存。
- 二进制 `.bpf` 导入保留订阅 URL、更新间隔、自动更新及时间戳。动态 QRS 通过 [BoxQrScanner.kt](app/src/main/java/io/nekohasekai/sfa/flutter/BoxQrScanner.kt) 按相机会话收集有界帧、校验 CRC，并支持原压缩文件封装。

[BoxBackups.kt](app/src/main/java/io/nekohasekai/sfa/flutter/BoxBackups.kt) 提供 `bbox-1` 格式，包含稳定配置身份、界面/应用设置、终端设置与导入字体，以及可选 WebDAV 设置。仅恢复配置时不改其他设置。恢复先暂存文件，再使用 Room 事务；应用失败回滚文件、数据库和设置。任一步回滚失败仍继续其他回滚，但不再请求启动服务，保留暂存原件以及原始错误和回滚错误。兼容策略保留其他配置，覆盖策略在用户确认后删除备份中不存在的配置。

界面偏好的读取、保存及备份恢复共用 [BoxPreferences.kt](app/src/main/java/io/nekohasekai/sfa/flutter/BoxPreferences.kt) 校验，卡片布局接受 `System HTTP proxy` 键。旧设置及备份中的 `locale`、`fontFamily`、`fontScale`、`customFontScale` 被忽略，下次保存界面偏好时清理这些键，保留其余偏好；终端设置使用独立数据，不受此清理影响。外观及首页卡片交互见 [flclash.md](flclash.md#导航与交互约定)。

配置、备份、终端配置文本及导入字体不设固定容量配额；保留 JSON/字体有效性、文件路径、修订和原子提交校验。文档选择器读取完整内容，WebDAV 使用 [BoxWebDAV.kt](app/src/main/java/io/nekohasekai/sfa/flutter/BoxWebDAV.kt) 与可取消核心任务；订阅/WebDAV 取消会结束原生请求并按协程取消传播，正常网络错误继续报告。取消文件选择、传输失败和未确认上传不能报告成功。HTTP 行为见 [libbox.md](libbox.md#http-与-webdav)。报告文本读取同样不额外设置固定字节上限，二进制配置继续使用下载入口。

原生日志保留所有收到的等级供 Flutter 过滤，`CommandClient` 将当前会话内核的 `setDefaultLogLevel` 回调与日志记录一起传给界面。默认值来自内核实际使用的配置，不自行解析本地文件来推断远端状态；本地配置成功重载后，通过已启动配置快照的变化重新订阅日志，更新默认级别。界面筛选规则见 [flclash.md](flclash.md#导航与交互约定)。

日志原生缓冲保留最近 3000 条记录；[LogStream.kt](app/src/main/java/io/nekohasekai/sfa/flutter/LogStream.kt) 仅在前台日志页请求数据时生成桥接消息，首次订阅及恢复可见时发送快照，随后发送新增记录、最早保留 ID 和默认等级。清空或缓冲身份重置发送替换消息，单纯等级变化不重新编码记录。隐藏日志页不影响原生缓冲和当前会话的等级同步。

[ConnectionsViewModel.kt](app/src/main/java/io/nekohasekai/sfa/backend/connections/ConnectionsViewModel.kt) 直接使用上游核心的 [`Connections.applyEvents` / `query`](https://github.com/SagerNet/sing-box/blob/6ce13cc0689d78a035b90d350103a7a5ac3f592c/experimental/libbox/command_connections.go)，删除 Kotlin `ConnectionStore`。新增、增量计数、最终关闭、五分钟历史淘汰、DNS 过滤和筛选均由核心处理，Android 只投影为现有连接消息。[ConnectionStream.kt](app/src/main/java/io/nekohasekai/sfa/flutter/ConnectionStream.kt) 在前台连接页/详情请求数据时与上次实际发送的快照比较，发送变更记录和删除 ID；首次及恢复可见时完整同步，StateFlow 合并中间状态不会漏掉变更。

界面网络信息通过 [BoxDashboard.kt](app/src/main/java/io/nekohasekai/sfa/flutter/BoxDashboard.kt) 的 `ConnectivityManager.registerNetworkCallback` 被动监听网络、能力和地址变化，配置、服务、运行快照及远程会话变化也触发刷新。[NetworkRefresh.kt](app/src/main/java/io/nekohasekai/sfa/flutter/NetworkRefresh.kt) 合并突发通知并串行刷新；前台且亮屏时，内网 IP 卡片/详情可见每十秒、隐藏每六十秒补查接口，覆盖缺少回调的热点变化，后台或熄屏停止监听与补查。手动刷新立即检查并允许缓存错误重试。此监听只读取界面数据，不调用网络请求、VPN 重建或服务重连；服务侧监听见 [开机恢复与默认网络](#开机恢复与默认网络)。

监听请求在 API 30+ 使用公开的 [clearCapabilities()](https://developer.android.com/reference/android/net/NetworkRequest.Builder#clearCapabilities())；API 24–29 通过 `removeCapability()` 移除 `NOT_RESTRICTED`、`TRUSTED` 和 `NOT_VPN` 三项默认能力，继续覆盖 VPN 和无互联网能力的网络变化。旧版本默认值依据 [Android 10 NetworkCapabilities 源码](https://android.googlesource.com/platform/frameworks/base/+/refs/tags/android-10.0.0_r1/core/java/android/net/NetworkCapabilities.java)，不调用旧系统的隐藏接口。

[BoxDashboard.kt](app/src/main/java/io/nekohasekai/sfa/flutter/BoxDashboard.kt) 的详细内存采样独立于网络/热点轮询，由 Flutter 内存卡片和详情页共享订阅。[VisiblePolling.kt](app/src/main/java/io/nekohasekai/sfa/flutter/VisiblePolling.kt) 仅在订阅可见、应用前台且屏幕亮起时每两秒采样；重新满足条件立即采样，隐藏或断开 EventChannel 时停止。手动释放仍单次执行 libbox 回收并更新统计，不增加自动强制 GC。

应用列表通过 [AppListCache.kt](app/src/main/java/io/nekohasekai/sfa/flutter/AppListCache.kt) 复用一份包查询快照，参考上游基线的 `PackageCache`，先按系统应用/联网权限过滤，再按需读取并缓存应用名称。进入页面和手动刷新重新查询，切换显示范围复用快照；查询策略或语言改变后的查询不复用旧快照，查询失败/取消允许重试。排除应用自身及无 `ApplicationInfo` 的条目。Flutter 的排序和图标使用方式见 [flclash.md](flclash.md#导航与交互约定)。

托管应用模式仍在激活前完成扫描，安装/卸载广播沿用自动更新；列表查询完成后同步最新的已保存设置，包含后台更新的托管结果，打开页面不触发 APK/DEX 扫描。手动重新扫描通过既有桥接更新设置。查询策略继续持久化；Android 12 精确定位同时申请 fine/coarse 权限；远程配置卡不使用本地配置名。

### 开机恢复与默认网络

[BootReceiver.kt](app/src/main/java/io/nekohasekai/sfa/bg/BootReceiver.kt) 在开机及应用替换广播后串行读取已保存的启动状态，跳过已在启停或未选配置的重复触发，通过可传播异常的 `BoxService.startNow(fromBoot = true)` 沿用配置模式探测、VPN 授权和前台服务启动流程；鉴于界面已移除崩溃报告入口且服务为 `START_NOT_STICKY`，开机恢复不再因历史未读崩溃报告中止或清空 `startedByUser`。开机自启阶段的瞬态启动失败以及 Root 自动重定向服务死亡停服均保留 `startedByUser`，避免关机竞态或单次 `QUICKBOOT_POWERON` 受限导致后续 `BOOT_COMPLETED` 放弃恢复；[Application.kt](app/src/main/java/io/nekohasekai/sfa/Application.kt) 在 `setupLibbox()` 中有界等待外部工作目录挂载，报告管理器在目录未就绪时跳过刷新。开机调度与存储等待的 7 项 [JVM 回归](app/src/test/java/io/nekohasekai/sfa/bg/BootStartHandlerTest.kt) 覆盖广播筛选、重复触发跳过、快速启动受限回退、并发串行化、取消传播与外部存储等待。[DefaultNetworkListener.kt](app/src/main/java/io/nekohasekai/sfa/bg/DefaultNetworkListener.kt) 缓存非 VPN 默认网络及回调提供的 `LinkProperties`、`NetworkCapabilities`；[DefaultNetworkMonitor.kt](app/src/main/java/io/nekohasekai/sfa/bg/DefaultNetworkMonitor.kt) 以该快照驱动内核默认接口，不再用应用的 `activeNetwork` 覆盖它。默认接口与本地 DNS 均排除能力未知、带 `TRANSPORT_VPN` 或缺少 `NET_CAPABILITY_NOT_VPN` 的网络。注册代次隔离注销后迟到的网络回调，启动与停止串行处理，停服清空快照。

[BoxService.kt](app/src/main/java/io/nekohasekai/sfa/bg/BoxService.kt) 显示启动通知时若遇到系统 `SecurityException`，沿用本次启动代次的 `StartService` 报错及停服流程，跳过接收器注册和核心启动，开机恢复保留启动意图。

[DefaultInterfaceMonitor.kt](app/src/main/java/io/nekohasekai/sfa/bg/DefaultInterfaceMonitor.kt) 在独立 IO 协程串行解析接口并通知 libbox，网络或核心监听器变化取消旧结果。API 26+ 等待完整回调参数；已有接口名但系统接口编号尚未出现时，每 100 毫秒可取消地重试，直到就绪或网络、监听器、服务变化。没有网络或尚缺回调参数时发布空接口并等待事件。API 24–25 首次可只收到 `onAvailable`，因此在 worker 补查属性与能力，再发布完整快照。[PlatformInterfaceWrapper.kt](app/src/main/java/io/nekohasekai/sfa/bg/PlatformInterfaceWrapper.kt) 枚举默认网络时使用同一快照，确保内核能找到通知中的接口。

核心安装监听器时，使用上游 `CloseableLease` 明确持有回调引用；桥接在状态锁外等待首次通知完成，包括空接口通知，随后才继续核心启动和规则集下载；顺序依据当前 libbox 的 [默认接口监控实现](https://github.com/SagerNet/sing-box/blob/6ce13cc0689d78a035b90d350103a7a5ac3f592c/experimental/libbox/monitor.go)。后续网络变化仍异步更新，切网沿用尚未完成的首次确认；更换、移除监听器或停止 worker 取消等待，首次通知异常反馈启动调用者。默认接口调度的 16 项 [JVM 回归](app/src/test/java/io/nekohasekai/sfa/bg/DefaultInterfaceMonitorTest.kt) 覆盖首次通知返回顺序、晚到网络、切网、监听器替换、停止及异常/取消恢复。

回调时序与参数使用依据 [Android 15 ConnectivityManager 源码](https://android.googlesource.com/platform/packages/modules/Connectivity/+/refs/tags/android-15.0.0_r1/framework/src/android/net/ConnectivityManager.java)；旧系统的首次通知依据 [Android 7 ConnectivityService 源码](https://android.googlesource.com/platform/frameworks/base/+/refs/tags/android-7.0.0_r1/services/core/java/com/android/server/ConnectivityService.java)。`Started` 表示核心生命周期启动成功；当前核心在默认接口缺失时 [暂停网络](https://github.com/SagerNet/sing-box/blob/6ce13cc0689d78a035b90d350103a7a5ac3f592c/route/network.go)，有效接口更新后唤醒。因此开机网络晚到须由默认接口通知恢复，服务状态本身不证明代理连通。

## 请求抓取与 MITM

MITM 配置、证书设置及脚本的入口见 [配置编辑](flclash.md#配置页与内核差异)。先准备并安装 CA，再在选中配置的 MITM 中开启 HTTPS，按顺序填写域名及排除项，并按需开启 TCP 解密或 HTTP/3。空域名列表不解密。配置随本地服务生效；“工具 → 连接与请求”只控制记录，从新请求/消息边界开始，未被接管的旧连接需要目标应用重新建立。HTTP 明文及所选范围的普通 raw TCP 记录不需要 CA，协议选项、默认值及匹配规则见 [libbox.md](libbox.md#独立-mitm-配置)。

[BoxCapture.kt](app/src/main/java/io/nekohasekai/sfa/flutter/BoxCapture.kt) 提供本地请求启停、筛选、列表/详情、域名、HAR/cURL 导出以及 CA 管理。开始抓包需本地服务已 Started；记录设置准备完成后，在配置互斥区复核服务实例、运行配置和当前选择，再调用该服务的抓包绑定；解密设置与证书来自已启动配置。启动失败、返回期间取消或状态确认失败会回收本次已启动会话。切换远程会话停止本地抓包，远程会话拒绝读取或操作本机记录与证书。核心协议、路由、限额和停止行为见 [libbox.md](libbox.md#httphttps-请求调试)。

[CaptureInjectTasks.kt](app/src/main/java/io/nekohasekai/sfa/flutter/CaptureInjectTasks.kt) 通过 `capture.inject` 创建 `NewUICaptureInjectTask`，核对本机会话并向当前 `streamId` 发送指定来源方向的文本或二进制。任务的阻塞 IO 在独立协程运行，不占抓包设置、配置应用或服务生命周期互斥锁；Go 任务固定原处理引擎，流过期及重载后拒绝。`capture.inject.cancel` 按唯一 `requestId` 取消当前任务，不能取消新页面的其他任务；页面提供定向取消，跨会话及退出也回收任务；清空记录仅清理历史和正文读取器，保留活跃流及在途注入。成功仅在实际写入完成后返回；取消、短写或失败保留错误，不能显示已发送。协议正文、方向和注入限制由 [核心实现](libbox.md#tcpwebsocket-消息脚本与注入) 维护。

同一文件的 `CaptureReplayTasks` 与注入共用 `CaptureCallTasks` 的登记、定向取消和会话复核。`capture.replay` 接受记录 `id`、可选 `options` 及 `requestId`，`capture.compose` 接受自定义请求 `options` 及 `requestId`，均要求本地服务已 Started，创建 `NewUICaptureReplayTask` 并返回新记录的 `id`、`status` 或 `error`；`capture.replay.cancel` 与 `capture.compose.cancel` 按 `requestId` 关闭在途发送。会话在发送期间变化时不向新会话报告结果；清空记录不取消在途重放或构造请求，切换会话和宿主退出回收全部任务。`CaptureBreakpointBridge` 承接 `capture.breakpoints`、`capture.breakpoints.set`、`capture.breakpoints.release`、`capture.breakpoint.detail` 和 `capture.breakpoint.resolve`，在 IO 调度器上调用对应的 libbox 绑定，调用前后各核对一次本机会话并拒绝空白 ID；远程会话不能读取或决定本机暂停的消息。断点规则由 [CaptureSettings.kt](app/src/main/java/io/nekohasekai/sfa/flutter/CaptureSettings.kt) 的 `CaptureBreakpointStore` 经 `ValidateUICaptureBreakpoints` 校验后原子保存至私有 `noBackupFilesDir/http-debug/breakpoints.json`，读写均强制 `enabled: false`；应用重启后首次读取且原生规则为空时恢复已保存规则并保持暂停关闭，暂停中的消息仅留内存、不跨进程恢复。同文件的 `CaptureThrottleStore` 与 [CaptureInjectTasks.kt](app/src/main/java/io/nekohasekai/sfa/flutter/CaptureInjectTasks.kt) 的 `CaptureThrottleBridge` 承接 `capture.throttle` 和 `capture.throttle.set`，经 `ValidateUICaptureThrottle` 校验后以 `enabled: false` 原子保存至 `noBackupFilesDir/http-debug/throttle.json`，重启后首次读取且原生配置为默认空值时恢复限速与主机范围参数并保持关闭。字段、限额和放行规则见 [核心实现](libbox.md#请求重放与-http-断点)。

统一请求查看器和关联请求通过 `capture.query` 调用 `QueryUICapture`，将搜索、活动状态、排序、连接 ID、窗口及已知摘要版本交给核心；只在 Flutter 与当前连接订阅合并查询窗口，UI 行为见 [flclash.md](flclash.md#导航与交互约定)。查询附带当前连接的 ID 和搜索元数据，核心返回全部匹配请求所代表的当前连接 ID，避免分页后重复展示父连接。旧 `capture.snapshot` / `ListUICapture` 绑定继续保留兼容。

`capture.export` 的 HAR 操作接受 `selection` 查询条件，打开 Android 文件选择器前通过 `SelectUICaptureHAR` 固定所有匹配 HTTP ID，再用 `ExportUICaptureHARSelection` 流式导出；完整 ID 列表仅在原生层持有，未加载记录仍可导出，选择后清空的记录不以新记录替换。原有显式 `ids` 和 `query` 形式继续支持，不另设选择条数上限；正文、文件选择取消和导出失败语义保持不变。`capture.import.har` 通过 SAF 文件选择器（`*/*`）读取外部 HAR 1.2 文件，在流式复制临时文件阶段强制 64 MiB 上限后交由 `CaptureHarImportBridge` 调用 `openUICapture` 与 `importUICaptureHAR` 导入并在 `finally` 中清理临时文件，取消选择返回 `null`。[BoxWire.kt](app/src/main/java/io/nekohasekai/sfa/flutter/BoxWire.kt) 在仪表盘消息中提供远程服务器 ID，Flutter 按目标变化清空连接视图并递增会话代次，隔离迟到抓取结果和旧详情操作，同名远程服务器也分别处理。远程页面只订阅远端连接，不能查看或操作本机抓取历史。

[CaptureSettings.kt](app/src/main/java/io/nekohasekai/sfa/flutter/CaptureSettings.kt) 将 version 3 的应用/端口、域名提取和正文限额保存到私有 `noBackupFilesDir/http-debug/settings.json`，正文可保存完整内容或使用用户填写的字节限制。多个 Activity 共用互斥锁，保存检查修订并使用 AtomicFile，读取先恢复中断写入，不另设设置或迁移文件容量配额。抓包期间不能改记录设置。version 0～2 原子迁移保留记录筛选，删除旧 HTTPS、解密包含/排除、QUIC、库路径、函数偏移及本机改写/脚本字段，新保存拒绝这些字段；不会将旧本机解密策略提升为配置。配置和备份不携带抓包设置、记录或 CA。其他旧扩展清理见 [核心兼容说明](libbox.md#旧抓包配置清理)。

[MitmCertificate.kt](app/src/main/java/io/nekohasekai/sfa/flutter/MitmCertificate.kt) 只在用户点击生成时创建 CA。P-256 根私钥使用随机独立 alias 保存到 Android Keystore，不可导出；Go 传入 SHA-256 摘要，由 `NONEwithECDSA` 签名，再由 Go 验证。API 24 起所需操作依据 [AOSP Android 7 Keystore 实现](https://android.googlesource.com/platform/frameworks/base/+/refs/tags/android-7.0.0_r1/keystore/java/android/security/keystore/AndroidKeyStoreECDSASignatureSpi.java)。公钥证书和 alias 保存于不参与备份的 `http-debug/mitm-authority.json`，AtomicFile 记录最多 32 KiB。重新生成检查修订、先创建新密钥并签发，原子写入成功后才删除旧 alias；失败保留旧记录，清理本次新密钥。手动抓包或配置 MITM 正在运行时不能重新生成；单独运行改写或脚本不占用 CA。生成本身不安装证书或启用解密。

证书快照分别报告有效期、私钥可用性、SHA-256、公钥身份及 AndroidCAStore 中按完整 DER 匹配的用户/系统信任。匹配遍历所有 alias，兼容 subject-hash 冲突；进程内信任库存在该证书不代表任意目标应用会信任。Android 7 起很多应用默认不信任用户 CA，pinning、自有证书库、工作资料和独立 namespace 也会限制抓取。界面安装/刷新流程见 [flclash.md](flclash.md#导航与交互约定)。

CA 导出仅包含公钥 CRT。Android 7–10 使用 KeyChain 安装入口，Android 11 及以后打开安全设置，由用户先导出、再在设置中选择 CA 文件；返回值仅表示设置已打开，不能作为安装成功证明。[MitmCertificateModule.kt](app/src/main/java/io/nekohasekai/sfa/flutter/MitmCertificateModule.kt) 可导出 `bbox_mitm_ca` ZIP。模块显示名为 `B-box Root CA`，作者为 `Eric Lee`，描述仅为 `Reboot after installing, updating or removing`。ZIP 交给 Magisk、KernelSU 或 APatch 管理器安装并重启，应用不执行自动 Root 注入。

[模块脚本](app/src/main/assets/mitm-ca/inject.sh) 参考当前 FlClash 的 system/Conscrypt APEX namespace 处理，导出模块版本为 3。在各实际 namespace 内复制其原有证书集合到独立 tmpfs，补入公钥 CA、处理 hash.N 冲突并设权限/SELinux 标签，准备成功后才 bind 到目标；不先清空证书目录或写系统分区。进入 namespace 前打开并固定 namespace、进程根目录、解释器、脚本及公钥证书的描述符，在目标 `/dev` 临时暂存，避免目标视图隐藏模块路径后无法读取注入器和证书；切换后沿用目标进程的根目录。挂载后核对证书，准备失败保留原库。

post-fs-data 只做不等待的早期注入；[service.sh](app/src/main/assets/mitm-ca/service.sh) 以文件锁保证单实例，启动阶段每两秒重试，最多 60 轮快速检查，就绪后转为每 30 秒补查。每轮先注入已出现的主 Zygote，再枚举所有可访问的 `/proc/*/ns/mnt` 并按 namespace 标识去重，覆盖现有 app/WebView Zygote 后代及非直属进程。每轮重新核对进程实际视图中的证书，不跨轮仅凭 namespace inode 缓存成功，因此晚出现的 namespace、Zygote 重启及同一 namespace 内替换的 APEX 挂载会继续修复。禁用或移除标记出现后停止补查，已有挂载仍需重启移除。启动阶段语义依据 [Magisk](https://topjohnwu.github.io/Magisk/guides.html#boot-scripts) 和 [KernelSU](https://kernelsu.org/guide/module.html#boot-scripts) 文档，不能在阻塞的 post-fs-data 等待 Android 开机完成。

[Android 14 的 TrustedCertificateStore](https://android.googlesource.com/platform/external/conscrypt/+/refs/tags/android-14.0.0_r1/platform/src/main/java/org/conscrypt/TrustedCertificateStore.java) 默认优先读取非空的 `/apex/com.android.conscrypt/cacerts`；API 34+ 的预期证书目录缺失或为空返回 pending，旧系统没有 APEX CA 目录时允许只处理 system。单轮退出码 0 表示已检查的预期库就绪，1 表示失败，2 表示等待就绪/重试；没有 Android 证书路径的其他视图单独计为 skipped。`mount.status` 原子保存最近一轮的启动属性、退出码及统计，`mount.log` 保留最多 64 KiB 的变化记录，不能将进程退出或 nsenter 失败算作注入成功。

模块 ZIP 包含来源说明和 GPL-3.0 许可；逐文件参考见 [来源清单](flutter/flclash-manifest.json)。更新/删除模块后需重启，旧版或手工安装的其他模块由用户在原管理器中移除。轮询窗口内的首次请求仍可能早于补查，已缓存信任的应用可能需重启；Root 管理器隔离策略、不可访问的 namespace、自有证书库及 pinning 仍受各自限制。[Linux 挂载回归](tools/test_mitm_ca.py) 使用真实隔离 namespace 和临时系统目录；Android 仪器测试验证公钥、Keystore 及模块打包。两者均不代替实际 Magisk/KernelSU/APatch 安装、重启和第三方应用信任验收。

Root/eBPF 采集器、目标 TLS 库发现、FD 会话和手动函数偏移已移除。[IRootService](app/src/main/aidl/io/nekohasekai/sfa/bg/IRootService.aidl) 的事务 10 退役，不复用；原 2/3 空缺保持，普通 Root/Shizuku、VPN 授权、自动重定向和 Shell 能力保留。

正文详情只跨桥接传首个页，`capture.body` 按需读取指定方向、偏移和表示的后续页；详情内每个可见正文组件按方向持有自己的 `readerId`。[CaptureBodyReaders.kt](app/src/main/java/io/nekohasekai/sfa/flutter/CaptureBodyReaders.kt) 将读取器绑定到本机会话代次、请求 ID 和方向，同一个读取器串行复用解码缓存，不同读取器可并行。正文读取及列表/详情查询在抓包变更互斥锁外执行，慢解压不占用启停、清空和设置操作的锁。详情正文区域保留该方向健康 HTTP 解码首页的自动格式线索，完整保存、非空且未截断时调用 `capture.body.view`，通过 [UICaptureBodyTask](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_capture_body.go) 从正文开头验证完整 HTTP 解码及 JSON/Protobuf/gRPC 格式，将完整解码图片或 JSON/Protobuf/gRPC 派生文本流式写到私有 `cacheDir/capture-body-views`；该路径独立于原字节页的来源和偏移，完整解码或解析失败仍保留原页并提供重试。图片只传文件路径，文本由 `capture.body.view.page` 按派生 UTF-8 字节偏移分页，不经 JNI、JSONObject 或 Flutter 传递完整正文字符串。原正文页及导出字节保留，格式和完整性要求见 [核心正文读取](libbox.md#httphttps-请求调试)，自动识别、原位显示及操作见 [正文查看交互](flclash.md#导航与交互约定)。

`capture.body.close` 在正文隐藏、切换请求/响应方向、离开详情或切换会话后仍可清理原读取器。清空、远程连接/断开、UI 退出及桥接关闭取消在途读取，先取消所属协程，再向 JNI 任务发送非阻塞取消信号；最后一个调用退出后释放解码器和文件。新进程首次使用缓存目录仅清理本功能命名的遗留视图文件，不删除其他缓存。页面可见性与最后一页刷新见 [正文查看交互](flclash.md#导航与交互约定)。

HAR/cURL、域名、CRT 和模块导出使用 Android 文档选择器，取消返回 false，写入失败不报告成功；证书在选择文件后再次检查修订。HAR 与 cURL 由原生绑定流式写入私有临时文件，再复制到用户选择的文档，用后删除临时文件，不经 JNI、JSONObject 或 Flutter 传递完整正文字符串。抓包日志页面、缓冲和 `capture.logs` / `capture.logs.clear` 平台方法已移除；运行错误及脚本 console 输出使用现有服务日志，Android 证书清理/抓包准备异常使用普通 Android 日志。

### 配置处理生命周期

`experimental.mitm`、`experimental.scripts` 和 `experimental.http_rewrite` 相互独立；字段、迁移及执行范围由 [libbox.md](libbox.md#独立-mitm-配置) 维护。规则与资源随原始 JSON 编辑、分项配置编辑、分享及配置备份保存，[复合匹配条件](libbox.md#json-配置中的-http-改写) 经既有完整 JSON 桥接和核心校验保留；订阅更新只替换代理节点，保留配置原有处理设置。本机记录设置、CA 与记录继续留在设备私有目录。

[BoxService.kt](app/src/main/java/io/nekohasekai/sfa/bg/BoxService.kt) 启动/重载时调用 `NeedsUIMITMCA`，只有启用且非空的 MITM 域名配置要求 CA。值类型 OverrideOptions 的 ProcessingDirectory/MitmCertificate 传入私有路径和公钥证书，Keystore 回调通过 `CommandServer.setUIMITMSigner` 注册，无 MITM 配置时用 `clearUIMITMSigner` 清除；CommandServer 关闭也清除注册；不再把接口回调塞入值类型配置。ScriptTimezone 传入设备时区，ProcessingProfileDirectory 传入当前实际配置文件的父目录，供相对文件资源解析。缺少所需 CA 时明确失败，不自动生成或安装。

脚本及 HTTP 改写的资源页通过 `profiles.importResource` 打开现有 Android 文档选择器，使用 ContentResolver 流式复制用户选择的文件。根据 [Android 应用专属存储](https://developer.android.com/training/data-storage/app-specific) 的访问边界，导入文件写入当前配置实际父目录，生成独立文件名并保留有效后缀，再向对应 `resources` 字典写入 `data_type: file` 和相对路径；重名资源加名称后缀，保留原条目。它不依赖 WorkingDirectoryProvider 暴露的外部文件目录，也不把 `content://` 当作 Go 文件路径。

复制在配置和桥接操作锁外完成，先写同目录暂存文件并同步；取消关闭正在读取的文档流并清理暂存。提交时重新核对本地会话、配置身份和内容修订，完整校验 JSON 后重命名文件，再沿用 ProfileContent 的原子保存、服务确认及失败恢复。恢复后确认资源未被配置引用才删除新文件；无法确认恢复状态时保留文件，避免再次破坏配置。导入只登记资源，规则通过资源名称引用；分享、配置导出及 B-box 应用内备份只保存引用，不打包本地资源文件，界面明确说明这一点。Android 系统云备份与设备迁移沿用 [backup_rules.xml](app/src/main/res/xml/backup_rules.xml) 和 [data_extraction_rules.xml](app/src/main/res/xml/data_extraction_rules.xml)，配置为包含整个 `configs` 目录（含导入资源），实际执行由系统决定。

libbox 先规范化旧配置、校验并准备三种扩展，再关闭旧处理、启动核心，成功后才激活 MITM/改写/脚本、Cron 和外部资源刷新，并通知启动或重载事件。事件表示核心已实际激活；Android 随后的 Wi-Fi 规则权限复核若失败，仍沿用停服和恢复流程，不把该次应用报告为成功。脚本及资源下载使用已启动实例的路由和证书库，`policy` 查找该实例的真实出站，网关模板读取该实例默认接口的网关；配置校验和预览不读取外部源码、不联网或执行脚本。重载/停止先关闭共享路由准入及注销网络事件监听，再取消在途网络及定时器，等待全部自动/手动任务、调度/刷新、异步路由和显式出站拨号退出后才关闭核心；手动抓包启停不会重建调度。默认联网、可选限制及失败语义见 [脚本 HTTP 客户端](libbox.md#脚本-http-客户端)。

网络事件接入当前实例的 `Network().InterfaceMonitor()`，在真实默认接口/DNS 更新后通知该配置的处理实例；不从 Flutter 网络状态推断，不把初始化或旧代回调发送给新配置。接口和启动顺序的官方源码依据见 [默认网络](#开机恢复与默认网络)，三个事件及脚本上下文由 [核心文档](libbox.md#事件与手动调试) 维护。

[BoxScripts.kt](app/src/main/java/io/nekohasekai/sfa/flutter/BoxScripts.kt) 提供 `scripts.run` 和按 `requestId` 取消的 `scripts.cancel`，沿用默认进程的现有 MethodChannel/Binder 消息通路，不新增或重排 AIDL 方法。运行请求携带配置 ID、内容修订、任务类别及原数组下标；原生在本机会话、配置和服务快照边界内核对当前选中及实际运行配置，仅登记任务后释放锁，在 IO 协程等待输出。停服、正在应用配置、修订或目标变化、远程会话及重复运行均拒绝；任务依赖配置自身脚本启用状态，不要求 MITM 或 CA。

每次成功应用配置推进 `dashboard.processingGeneration`，相同 JSON 重载也使用新代次；`processingApplying` 表示原生正在读取、应用或确认重载配置，初次启动仍以 Starting 状态阻止调试。桥接在配置应用、服务/会话变化、UI 退出及请求取消时结束相关手动任务，并等待 JNI 调用退出；不同任务可独立执行，取消只按本次请求身份操作。取消先标记运行协程，再关闭原生任务，宿主关闭期间才附着的任务同样使用该顺序，避免关闭唤醒结果等待者后被误报为正常完成；请求登记保留至原生任务实际退出。运行结果包含本次 `$done` 的 JSON、错误和 console 输出；实际脚本数据和输出不写入配置、备份或独立调试历史。界面的迟到结果隔离与展示见 [脚本配置](flclash.md#配置页与内核差异)。

一元 gRPC 脚本的 `grpc_mode` 与空响应快捷动作使用同一 JSON 校验、格式化和保存通路，不新增平台绑定。HTTP/2、消息与 trailers 处理及脚本宿主行为见 [一元 gRPC 正文脚本](libbox.md#一元-grpc-正文脚本)；脚本主动 abort 关闭当前 HTTP/1 连接或 HTTP/2 流，请求页仍保留实际错误记录。

### 模块导入与面板

[模块页](flclash.md#b-box-模块)经 [BoxBridge.kt](app/src/main/java/io/nekohasekai/sfa/flutter/BoxBridge.kt) 和 [BoxProfiles.kt](app/src/main/java/io/nekohasekai/sfa/flutter/BoxProfiles.kt) 读写本地配置。各模块调用开始时取得本地会话，返回结果前复核会话。

- `profiles.moduleFile` 通过 Android 文档选择器读取 Surge 文本或二进制附件，单个文件上限 4 MiB。模块正文须为不含 NUL 的 UTF-8 文本，附件去掉目录名后以 Base64 传递。
- `profiles.moduleFetch` 接收 Flutter 解出并校验过的 HTTP(S) 地址。Android 复核协议、主机、端口并拒绝内嵌凭据，再通过可取消的 libbox `moduleGet` 下载模块。请求限时 1 分钟，响应上限 4 MiB。
- `profiles.moduleDescribe` 调用 `describeModule` 预览候选内容，返回参数默认值、实际值、解析条目和错误。`profiles.moduleDetails` 核对磁盘修订后调用 `describeProfileModule`，返回该模块在完整配置中的任务下标。
- `profiles.moduleCheck` 核对修订及模块 ID，在临时完整配置中同时启用本次待校验模块，调用 `checkConfig` 检查参数展开后的规则、出站引用和标签冲突。预检不写文件、不启动服务。最终保存时可以保持模块关闭。

安装、开关、排序、更新和移除均通过 `profiles.write` 复核修订、原子写入并处理运行服务应用失败后的恢复。配置的 `experimental.modules` 保留 Surge 原文、参数覆盖项、附件和来源等字段，随配置导出和备份。启动及重载使用已保存的正文，不重新下载模块源文件。引用的远程资源和规则集按各自的更新机制处理。旧 `.bbmd` 内容不自动转换，仍启用时会导致完整配置校验失败。支持的分节、合并顺序及限制见[核心模块说明](libbox.md#b-box-模块)。

`profiles.modulePanels` 调用 `describeProfileModulePanels` 返回指定修订中已启用模块的面板。刷新时核对本地运行服务、配置修订、模块 ID、面板名和 generic 下标。自动刷新还要求面板具有正数 `update-interval`。脚本出错或未返回非空标题时保留上次成功结果。[面板缓存](app/src/main/java/io/nekohasekai/sfa/flutter/BoxPanelCache.kt)按配置、修订、模块和面板名隔离，只写显示字段和时间戳。每份配置最多使用 1 MiB 私有缓存，同目录原子替换。系统清除缓存后回退到模块静态内容。

脚本持久数据保存在私有 `noBackupFilesDir/http-debug/captures/script-storage/`。独立脚本使用默认共享或显式命名空间，模块脚本使用由模块 ID 派生的命名空间。URL 资源缓存位于同级 `resource-cache/`。二者不设固定容量配额；清空记录、启停录制不删除它们，处理配置激活时只回收已无引用的资源缓存及未提交临时文件。脚本持久数据不会因移除规则或重载自动删除。配置/备份携带资源引用、命名空间和联网限制，订阅不会导入或覆盖这些设置。实际存储值和下载缓存留在本机，不加入配置导出、应用备份或系统自动备份；应用内备份也不额外打包引用的本地文件。原子提交及失败保留旧缓存分别见 [存储](libbox.md#脚本持久存储)和[资源加载](libbox.md#文件和-url-资源加载)。


所有保存继续经过 ProfileContent 修订检查、完整 checkConfig、原子写入及失败恢复。配置应用、恢复和后台启动使用同一入口；失败不能留下部分生效的处理或被报告为启动成功。旧嵌套配置的保守迁移见 [核心说明](libbox.md#旧抓包配置清理)。

`ReadUICaptureStatus` 的 active 仅表示手动记录，mitmActive/scriptsActive/rewriteActive 分别报告配置状态，scriptRules/cronJobs/eventJobs/genericJobs/rewriteRules 报告规则数量。录制策略在现有引擎中切换，启停不关闭已有连接；停止时封存记录，处理与转发继续，边界和资源状态字段见 [核心说明](libbox.md#httphttps-请求调试)。服务关闭结束全部处理；切换远程会话停止本地记录并禁止本机记录/证书/手动脚本操作，本地配置的自动任务继续随本地服务运行，不作为远端状态展示。

CA 管理与服务启动共用 MitmCertificate.accessLock，加载签名器期间不能轮换密钥；活跃 MITM 或手动抓包拒绝重新生成。界面入口及状态展示见 [flclash.md](flclash.md#配置页与内核差异)。

这些流程的 Android 仪器测试范围见 [验证与历史记录](#android-仪器测试)，核心回归文件见 [libbox.md](libbox.md#回归文件覆盖)。

## MCP 服务器

工具页新增本机 MCP（Model Context Protocol）服务器入口，供 AI Agent 参与本机应用状态查看、网络调试分析、抓包查看与 sing-box 配置文件修改；仅在本机会话下可用，远程控制会话拒绝全部 MCP 操作。

- 传输与网络边界：[McpHttpServer.kt](app/src/main/java/io/nekohasekai/sfa/mcp/McpHttpServer.kt) 实现标准 MCP Streamable HTTP（JSON-RPC 2.0 over `POST /mcp`、`DELETE /mcp`），严格仅监听 `127.0.0.1` 回环地址（默认端口 `19080`，可配 `1024–65535`）；强制校验 `Host` 仅允许回环地址（防 DNS Rebinding）、拒绝浏览器跨站 `Origin`、拒绝查询参数传参、强制常量时间校验 256 位随机 `Authorization: Bearer` 令牌，并对认证失败执行窗口限流（`429`）与请求头/正文/并发/超时上限限制。
- 生命周期与透明性：[McpServerManager.kt](app/src/main/java/io/nekohasekai/sfa/mcp/McpServerManager.kt) 与 [McpService.kt](app/src/main/java/io/nekohasekai/sfa/bg/McpService.kt) 运行在默认进程，默认关闭且绝不在重启或开机后自动启动；运行期间通过前台通知持续展示监听地址与一键停止按钮。配置与令牌通过 `AtomicFile` 以 `0600` 权限保存在 `noBackupFilesDir/mcp/config.json`，不进入 `bbox-1` 备份，界面快照仅返回脱敏令牌，明文令牌与客户端配置仅在用户显式复制时按需读取，支持随时轮换令牌并即时失效全部现有会话。
- 分级权限与操作边界：[McpProtocol.kt](app/src/main/java/io/nekohasekai/sfa/mcp/McpProtocol.kt) 按权限域动态过滤 `tools/list` 并在 `tools/call` 二次强制校验。只读状态与网络诊断（应用状态、配置列表、代理组、连接、日志、路由匹配、DNS 查询、端点探测）随服务开启；抓包分析与配置读取默认开启；应用/服务控制（启停重载、切节点、测速、切模式、关连接、启停抓包、清 DNS 缓存）与配置文件修改默认关闭，需用户显式授权。端点探测禁止探测回环地址；配置写入禁止修改 `experimental.scripts` / `experimental.modules` 与路径穿越或应用私有敏感路径，全部写入经过 `expectedRevision` 冲突检查、`checkConfig` 校验、原子提交及运行服务重载/回滚，并记录有界审计日志（[McpAuditLog.kt](app/src/main/java/io/nekohasekai/sfa/mcp/McpAuditLog.kt)）。
- 敏感数据脱敏：[McpRedactor.kt](app/src/main/java/io/nekohasekai/sfa/mcp/McpRedactor.kt) 默认开启，对 sing-box 配置凭据/私钥/UUID/密码/PSK/密钥、订阅 URL、HTTP 敏感请求/响应头（如 `Authorization`、`Cookie`、`Set-Cookie`、`X-API-Key`）、URL userinfo 与敏感查询参数、JSON/表单/二进制正文及日志中的 JWT/Bearer/PEM/API Key 实施脱敏。配置读取使用随机、路径绑定的不可逆占位符 `<<REDACTED:...>>`，支持 AI Agent 在不接触真实凭据的前提下安全修改路由、DNS、MITM 域名等非敏感配置；写回时仅在原路径原字段按原值还原，拒绝将占位符搬移至非敏感字段的窃密行为。

## 应用版本与应用内更新

应用从 `v1.0.1` 开始独立编号。[version.properties](version.properties) 的 `VERSION_NAME` / `VERSION_CODE` 用于 Android 应用、APK 名称和发布元数据，`CORE_VERSION_NAME` / `GO_VERSION` 用于核心准备。应用升级依据递增的 versionCode。`v1.0.1` 至 `v1.0.5` 依次使用 `749` 至 `753`。当前 `v1.0.6` 使用 `754`，可覆盖相同签名的旧版 B-box 安装。Flutter 模块版本与应用一致，关于页单独显示核心的实际 `version()`。

[BoxUpdates.kt](app/src/main/java/io/nekohasekai/sfa/flutter/BoxUpdates.kt) 读取 B-box 最近 20 条 Releases（含预发布），以 `B-box-version-metadata.json` 的 `application_id`、`version_code`、`version_name` 核对安装身份和版本。新的发布 tag 为 `v<应用版本>`，APK 为 `B-box-<应用版本>-<ABI>.apk`。元数据的 `artifacts` 数组为每个 APK 提供 `name`、`size` 和 `sha256`；只有设备 ABI 对应的唯一 APK、资产列表大小和完整性元数据一致时才启用应用内下载。旧元数据仍可用于版本展示，未提供完整性信息或匹配 APK 时进入发布页面。

[ReleaseChecker.kt](app/src/main/java/io/nekohasekai/sfa/flutter/ReleaseChecker.kt) 限制最多 3 个并发元数据请求、每次最多 8 秒、整轮最多 20 秒，并将剩余时限和取消传入核心 HTTP 请求。完整结果缓存 1 分钟；成功元数据按资产 URL、ID、更新时间和大小缓存 15 分钟，资产变化后重新读取。单项或列表失败保留已确认的最高版本候选并明确标记检查未完成；缺少可核对的元数据也不显示“已是最新版本”。

[UpdateDownloadSession.kt](app/src/main/java/io/nekohasekai/sfa/flutter/UpdateDownloadSession.kt) 在进程内维护下载状态，APK 流式写入私有缓存 `app-updates`；界面只传确认过的 versionCode，不传下载 URL 或文件路径。取消关闭正在执行的核心 HTTP 请求并删除暂存文件；下载失败可重试，离开页面不取消下载，同一进程内重新进入或重建 Flutter 宿主可以恢复进度。进程退出后不自动恢复下载或安装，下一次下载清理遗留缓存。

[UpdateApkVerifier.kt](app/src/main/java/io/nekohasekai/sfa/flutter/UpdateApkVerifier.kt) 在下载完成和安装前分别检查实际文件大小、SHA-256、APK 包名/版本及与本机安装相同的当前签名证书集合。API 36+ 同时通过官方 [PackageManager.getVerifiedSigningInfo](https://developer.android.com/reference/android/content/pm/PackageManager#getVerifiedSigningInfo(java.lang.String,int)) 验证 APK v2 签名；API 24–35 读取 archive 的签名身份，最终 APK 签名验证继续由系统安装器执行。

随后由 [BoxActivity.kt](app/src/main/java/io/nekohasekai/sfa/flutter/BoxActivity.kt) 通过现有 FileProvider 的只读 URI 交给 Android 安装器，系统验证并要求用户确认。API 26+ 缺少“安装未知应用”授权时打开本应用的系统授权页面；返回后须再次点击安装。依据 Android 的 [ACTION_INSTALL_PACKAGE](https://developer.android.com/reference/android/content/Intent#ACTION_INSTALL_PACKAGE) 与 [ACTION_MANAGE_UNKNOWN_APP_SOURCES](https://developer.android.com/reference/android/provider/Settings#ACTION_MANAGE_UNKNOWN_APP_SOURCES)，Manifest 保留 `REQUEST_INSTALL_PACKAGES`。启动安装 Intent 不表示安装完成；取消安装或启动失败可继续使用已验证 APK 重试。

此流程使用独立 `updates.*` 桥接及 `updates` 状态事件，不新增后台更新任务、Root/Shizuku 安装方法或静默安装。界面入口、进度和错误交互见 [关于页更新](flclash.md#导航与交互约定)。

## 已移除能力与兼容入口

- **Xposed/LSPosed 特权增强：** 删除系统模块、VPN/HTTP 代理信息与 VPN 应用列表隐藏、接口重命名、Flutter 设置及自检/Hook 日志、Root 诊断导出，以及对应模块注册、Provider、API 依赖、许可资源和专用测试。应用查询恢复各 flavor 的普通路径：`other` 使用 PackageManager，`play` 使用保存的 Root/Shizuku 选择。普通 VPN、Root/Shizuku 查询、终端和 MITM CA 模块继续保留。从含模块的版本升级时，已注入系统进程的旧 Hook 需要在 LSPosed 中禁用 B-box 并重启 Android 后退出。
- **Android 5/6：** 删除 `otherLegacy`、`src/minApi21`、`src/otherLegacy`、legacy 核心依赖及 API 21 专用依赖版本。`play` 和 `other` 均使用 API 24+ 实现；网络监听、通知、WebView、托管扫描和 Termux 环境也已清理低于 API 24 的分支。Android 7/8 的网络回调选择及现有 Go 栈兼容处理继续保留。Gradle 的 `useLegacyPackaging` 是原生库压缩方式，不代表仍支持旧 Android 分支。
- **旧更新下载/静默安装：** 删除 GitHub/F-Droid/Play 旧更新器、其 APK 下载和安装工具、对应 Root/Shizuku Binder 方法及专用权限、设置和资源。设置/启动器不再显示旧自动更新询问、弹窗和徽标；当前更新由 [独立应用内更新流程](#应用版本与应用内更新) 提供。
- **旧任务兼容：** 启动取消 WorkManager 的 `AutoUpdate`；[UpdateWorker.kt](app/src/main/java/io/nekohasekai/sfa/vendor/UpdateWorker.kt) 保留类名并直接成功返回，不下载或安装。配置订阅的 `UpdateProfileWork` 仍正常工作。
- **Binder/设置兼容：** Root/Shizuku 已退役的安装事务编号 2 不复用；Root 的模块专用编号 3、采集器编号 10 与模块诊断导出编号 11 也保持空缺，其余编号不重排。删除功能的历史设置（包括 `hide_settings_*`）不再读取，不清空无关设置和数据库。

## 构建与发布

[app/build.gradle.kts](app/build.gradle.kts) 从本地 `app/libs/libbox.aar` 和 Flutter 生成的 Maven 仓库消费依赖。核心必须包含 [libbox.md](libbox.md) 的当前扩展。[setup-flutter](.github/actions/setup-flutter/action.yml) 统一固定 Flutter 3.47.6，并以 `--enforce-lockfile` 读取已提交的依赖锁文件；当前组件的 SDK 要求、界面来源和本地依赖见 [flclash.md](flclash.md#参考版本与来源清单)。Flutter 验证在 Gradle 启动前显式安装该 SDK 使用的 NDK 28.2.13676358，避免 AAR 配置阶段触发隐式安装；它与 libbox 使用的 NDK 独立。CI 先构建 AAR 到 `flutter/build/host/outputs/repo`，再构建 Android；应用使用 AAR 时不需要再安装 Flutter SDK。

默认 ABI 为 ARMv7、ARM64、x86_64 并生成 universal；Flutter 不提供 x86 AOT，因此没有 x86。`-Parm64Only=true` 只生成 ARM64，`-PemulatorOnly=true` 只生成 x86_64，二者都关闭 universal；核心及 Flutter AAR 必须包含目标 ABI。

[build-release.yml](.github/workflows/build-release.yml) 仅手动触发，发布 Android 7.0+ 的 ARM64 `otherRelease`。Release 与模拟器构建共用 [build-libbox](.github/actions/build-libbox/action.yml)，核心使用 JDK 17，应用使用 JDK 21；具体 SDK/Build Tools/NDK 版本以共享 Action 和 Gradle 为准。本机未经明确要求不构建，见 [AGENTS.md](AGENTS.md)。

发布签名使用以下仓库 Actions Secrets：

| Secret | 用途 |
| --- | --- |
| `KEYSTORE_BASE64` | 发布密钥文件的 Base64 内容 |
| `KEYSTORE_PASS` | 密钥文件密码 |
| `ALIAS_NAME` | 发布密钥 alias |
| `ALIAS_PASS` | 对应密钥密码 |

工作流将已有密钥解码至 `app/release.keystore`，结束时清理，不上传密钥。Gradle 属性优先读取直接环境变量，再回退 `LOCAL_PROPERTIES` 和 `local.properties`。本地签名文件不入库，不重新生成发布密钥。

Release 独立并行构建 ARM64 libbox 和 Flutter Release AAR；Flutter 使用 `--no-debug --no-profile`，只生成打包所需的 Release 库。应用构建从**同一次运行**下载两个 AAR 产物，再准备既有签名密钥并执行保留 R8 的 `assembleOtherRelease`。它不调用或等待测试工作流，也不执行 Go、Flutter 或 JVM 测试；验证统一由 [newui.yml](.github/workflows/newui.yml) 在代码推送时运行。中间 AAR Artifact 保留一天。[verify_release.py](tools/verify_release.py) 在 APK 上传前校验唯一 APK、最低 API 24、ARM64、应用包名/版本/标签、启动 Activity、MITM 模块 assets、退役采集器及 Xposed 模块元数据未打包、签名，再从已验证 APK 生成带文件大小和 SHA-256 的更新元数据。APK 和元数据共同上传至 `B-box-<应用版本>-arm64-v8a-release` Artifact，保留 30 天。

`publish_release` 默认开启；设为 `false` 时仍构建、校验并上传包含更新元数据的 Actions Artifact，仅跳过发布。[publish_release.py](tools/publish_release.py) 在任何远端写入前复核元数据身份及 APK 大小/SHA-256，要求 Release tag 严格等于 `v${VERSION_NAME}` 且指向本次源码 SHA；已有 tag 指向其他提交时失败，不移动版本标签。同一提交重跑可重传 APK 和 `B-box-version-metadata.json`。带预发布后缀的应用版本标为预发布；Release 不使用核心版本命名。

### Actions 运行记录清理

[cleanup-actions.yml](.github/workflows/cleanup-actions.yml) 仅通过 `workflow_dispatch` 手动触发。进入仓库 **Actions → Cleanup Actions runs (keep 24 hours) → Run workflow** 执行；工作流文件需进入默认分支后才会显示手动入口。使用仓库自带 `GITHUB_TOKEN` 的 `actions: write` 权限，无需新增 Secret。

清理按 `created_at` 判断，删除创建时间早于本次清理开始前 24 小时的所有已结束运行，覆盖全部分支、工作流及成功/失败/取消等结果；保留最近 24 小时、尚未结束及本次清理运行。先分页收集全部待删记录，再逐条删除，摘要记录截止时间、删除数量和跳过的未结束数量。删除运行会一并删除其日志和 Actions Artifacts，因此清理后超过期限的历史 Actions 链接可能失效，Artifact 的保留天数也受本次清理限制。

## 验证与历史记录

本节依次维护验证入口、已配置的检查、当前源码的实际结果和历史运行索引。已配置的检查不是通过声明；记录实际结果时附源码 SHA、Actions 链接和未验证范围，不能沿用旧裁剪 APK、旧 Compose 或其他提交的验证记录。核心回归文件的覆盖范围见 [libbox.md](libbox.md#回归文件覆盖)，Flutter 测试与视觉验证见 [flclash.md](flclash.md#验证与升级参考版本)。

### 验证入口

| 入口 | 配置的验证范围 |
| --- | --- |
| [verify_newui.py](tools/verify_newui.py) | Flutter 字形/导入/导出、Android 入口与进程边界、旧 UI/更新依赖、退役抓包/特权增强实现残留及 Root 事务编号的静态检查 |
| [newui.yml](.github/workflows/newui.yml) | 各分支代码 push 自动触发，也支持目标为 `dev` / `newui` 的 PR 及手动触发；仅 Markdown 的 push/PR 跳过。统一运行 Root CA 挂载/补查、Go 扩展/XHTTP/VLESS Encryption/HTTP/MITM/重定向布局、Flutter 分析/交互/布局、JVM、`play` 编译及 API 24/31/36 smoke，API 36 另运行 `google_apis_ps16k`；同时构建验证所需的 AAR 和 x86_64 模拟器 APK |
| [build-release.yml](.github/workflows/build-release.yml) | 仅手动触发；独立并行准备核心/Flutter Release 库，构建签名 ARM64 APK、校验安装身份/产物及可选发布，不运行测试 |

Surge 模块回归覆盖核心 `TestUISurgeModule*`、远程规则集 `TestBboxRuleSetSurgeRefresh`、[Flutter 模块交互](flclash.md#测试文件覆盖)、JVM 文件与 URL 校验及 Android 实际绑定。

### JVM 回归

以下用例由统一工作流 Android job 的 `:app:testOtherDebugUnitTest` 运行。调用计数和虚拟时间断言不代表设备上的实测耗时、内存或帧率，也不代替真实 Wi-Fi/蜂窝切换、热点及性能验收。

- **规则集手动更新：** [BoxRuleSetsTest.kt](app/src/test/java/io/nekohasekai/sfa/flutter/BoxRuleSetsTest.kt) 覆盖重复请求拒绝、阻塞 JNI 取消与退出等待、宿主关闭期间才附着的任务清理，以及迟到结果拒绝后重试。

- **服务与配置应用：** [ServiceStartResultTest.kt](app/src/test/java/io/nekohasekai/sfa/flutter/ServiceStartResultTest.kt)、[BoxSettingsTest.kt](app/src/test/java/io/nekohasekai/sfa/flutter/BoxSettingsTest.kt)、[LogBufferTest.kt](app/src/test/java/io/nekohasekai/sfa/backend/log/LogBufferTest.kt) 和 [BoxQrScannerTest.kt](app/src/test/java/io/nekohasekai/sfa/flutter/BoxQrScannerTest.kt) 覆盖服务启动确认/失败/超时、设置、日志等级/边界和 QRS；[ServiceSettingsChangeTest.kt](app/src/test/java/io/nekohasekai/sfa/flutter/ServiceSettingsChangeTest.kt) 覆盖服务开关保存后的启动确认、失败/超时/取消恢复及恢复错误保留；[ProfileChangeTest.kt](app/src/test/java/io/nekohasekai/sfa/database/ProfileChangeTest.kt) 覆盖配置持久化失败、应用超时/取消、恢复确认及恢复错误保留。
- **版本与应用内更新：** [ReleaseCheckerTest.kt](app/src/test/java/io/nekohasekai/sfa/flutter/ReleaseCheckerTest.kt) 用虚拟时间检查总时限、并发上限、失败候选保留、缓存失效、缺少元数据、ABI/完整性匹配及取消后重试；[UpdateSnapshotTest.kt](app/src/test/java/io/nekohasekai/sfa/flutter/UpdateSnapshotTest.kt) 检查旧下载状态与新检测结果的合并。[UpdateDownloadSessionTest.kt](app/src/test/java/io/nekohasekai/sfa/flutter/UpdateDownloadSessionTest.kt) 和 [UpdateArtifactVerifierTest.kt](app/src/test/java/io/nekohasekai/sfa/flutter/UpdateArtifactVerifierTest.kt) 覆盖进度、取消/清理、重复请求、重新校验及安装失败后的重试。发布工具回归 [test_release.py](tools/test_release.py) 在统一工作流检查应用/核心版本独立、v 标签、产物身份及发布前大小/SHA-256 核对。
- **仪表盘与应用列表缓存：** [DashboardConfigCacheTest.kt](app/src/test/java/io/nekohasekai/sfa/flutter/DashboardConfigCacheTest.kt) 通过调用计数覆盖重复刷新不再读取/哈希/解析、地址变化、配置切换、写入/回滚、运行快照更新及错误/取消重试；[AppListCacheTest.kt](app/src/test/java/io/nekohasekai/sfa/flutter/AppListCacheTest.kt) 通过查询/名称读取计数覆盖隐藏应用不读取名称、筛选切换复用、刷新及查询策略/语言失效、失败/取消重试和并发查询合并。
- **日志与可见性轮询：** [LogStreamTest.kt](app/src/test/java/io/nekohasekai/sfa/flutter/LogStreamTest.kt) 覆盖日志快照、增量、淘汰边界、等级更新、清空、重新订阅和缓冲重置，并检查 3000 条缓冲新增一条时只编码一条；[VisiblePollingTest.kt](app/src/test/java/io/nekohasekai/sfa/flutter/VisiblePollingTest.kt) 用虚拟时间检查不可见/后台/熄屏时零采样、恢复立即采样及取消在途任务。
- **连接与网络刷新：** [ConnectionStreamTest.kt](app/src/test/java/io/nekohasekai/sfa/flutter/ConnectionStreamTest.kt) 检查快照消息、ID 增量、删除、状态合并和恢复订阅；核心新增 `TestUIConnections` 直接覆盖上游 Connections 的增量累计、最终关闭、历史淘汰、DNS 过滤、筛选及快照隔离；[NetworkRefreshTest.kt](app/src/test/java/io/nekohasekai/sfa/flutter/NetworkRefreshTest.kt) 用虚拟时间覆盖网络通知、十秒/六十秒补查、前后台/熄屏取消和突发通知合并。
- **默认接口与开机恢复：** [DefaultInterfaceMonitorTest.kt](app/src/test/java/io/nekohasekai/sfa/bg/DefaultInterfaceMonitorTest.kt) 覆盖网络先于核心监听器到达、开机无网及接口编号超过一秒才就绪、同网络刷新、断网恢复、切网或监听器替换后的迟到结果、异常重试及停止/取消期间的等待与结果丢弃。纯 Kotlin 调度回归不代替 Android 网络回调、系统重启或实际代理连通验收。
- **WARP 注册：** [BoxWarpTest.kt](app/src/test/java/io/nekohasekai/sfa/flutter/BoxWarpTest.kt) 检查注册等待时配置/会话冲突、重复提交、取消及时关闭 JNI 请求、已返回凭据在取消后留待保存、失败重试复用账号及错误消敏；WireGuard 另核对所选目标、协议传递和失败重试的协议保留，并检查非法协议在准备配置及注册之前拒绝。
- [BoxProfilesValidationTest.kt](app/src/test/java/io/nekohasekai/sfa/flutter/BoxProfilesValidationTest.kt) 检查模块正文中 BOM、中文和 CRLF 的保留，非法 UTF-8、NUL、超限文件与附件、无效或带凭据的 URL 拒绝，以及面板样式规范化。
- **脚本调试：** [BoxScriptsTest.kt](app/src/test/java/io/nekohasekai/sfa/flutter/BoxScriptsTest.kt) 覆盖等待配置锁时取消、不同请求并行、重复 ID 拒绝、阻塞 JNI 及准入后尚未等待时的取消/退出等待、配置代次变化拒绝迟到结果、宿主关闭与原下标参数校验；双任务 gate 另核对已附着及关闭期间才附着的任务均在释放结果前取消协程、关闭后拒绝新准入及请求登记保留至原生任务退出。
- **正文读取生命周期：** [CaptureBodyReadersTest.kt](app/src/test/java/io/nekohasekai/sfa/flutter/CaptureBodyReadersTest.kt) 使用阻塞原生替身检查协程取消及时传入 JNI、正常连续读取复用、同体排队与独立正文并发、取消时先结束协程再返回原生错误、在途关闭不阻塞、会话失效及缓存文件清理、宿主关闭后拒绝新读取；真实 Go 绑定及完整正文的回归见 [核心测试](libbox.md#回归文件覆盖)。替身调度断言不代替 Android 实机性能验收。
- **数据流注入与断点桥接：** [CaptureInjectTasksTest.kt](app/src/test/java/io/nekohasekai/sfa/flutter/CaptureInjectTasksTest.kt) 使用阻塞原生替身检查方向/opcode/原字节传递、父调用及定向取消、重复请求拒绝、会话变化拒绝迟到成功、退出清理与关闭后拒绝准入，以及清空历史只取消正文读取而保留在途注入；重放另检查原生结果返回及任务只关闭一次、取消关闭阻塞中的原生发送并报告取消、会话变化后完成的重放不报告给新会话。[CaptureBreakpointsTest.kt](app/src/test/java/io/nekohasekai/sfa/flutter/CaptureBreakpointsTest.kt) 覆盖断点读取、更新、全部放行、单条详情及决策桥接分发、空白 ID 拒绝、调用期间本机会话变化拒绝，以及断点规则以禁用态持久化、重启后单次恢复、清空覆盖和原生已有规则/损坏文件跳过恢复。协议实际传输由 [核心回归](libbox.md#回归文件覆盖) 验证。
- **UI 退出与终端回复：** [UiExitPolicyTest.kt](app/src/test/java/io/nekohasekai/sfa/flutter/UiExitPolicyTest.kt) 用虚拟时间检查连续后台闲置 5 分钟的边界、超时前不执行退出准备、多 Activity、反复前后台切换不累计时间、配置重建、外部交互打断后重新计时及恢复失败；[UiIdleTriggerTest.kt](app/src/test/java/io/nekohasekai/sfa/flutter/UiIdleTriggerTest.kt) 检查冻结期间等待系统触发、旧任务与截止时间校验、调度取消/失败、重复完成、恢复期间任务替换和系统停止，以及完成通知排队期间返回前台的退出取消。[TerminalReplyLedgerTest.kt](app/src/test/java/io/nekohasekai/sfa/terminal/TerminalReplyLedgerTest.kt) 检查输出确认、UI 断开后的回复恢复及有序等待。
- **UI JVM 报告：** [UiJvmCrashReportsTest.kt](app/src/test/java/io/nekohasekai/sfa/bg/UiJvmCrashReportsTest.kt) 使用真实临时文件检查 UI 报告的独立发布、主进程日志/配置保留、多个报告及失败后重试；测试不加载 Android、libbox 或 Flutter 引擎。

### Android 仪器测试

以下用例使用实际 libbox AAR，由 smoke 矩阵的原生组在每个环境运行。模拟器中的自有客户端和本地测试服务器不代表第三方目标应用信任、真实网络或 Root 模块已经实机通过。

- **规则集更新绑定：** [ProfileRecoveryTest.kt](app/src/androidTest/java/io/nekohasekai/sfa/flutter/ProfileRecoveryTest.kt) 的 `remoteRuleSetUpdatesUseTheRunningAndroidCoreWithoutWritingTheProfile` 使用实际 AAR 和本地 HTTP 规则集，检查运行实例内更新、非法内容失败与重试、保存内容及 Room 时间不变，以及错误修订、非当前配置和远程会话拒绝。运行规则匹配及 ETag 的断言由 [核心回归](libbox.md#回归文件覆盖) 维护。

- **跨进程状态：** [UiProcessIpcTest.kt](app/src/androidTest/java/io/nekohasekai/sfa/flutter/ipc/UiProcessIpcTest.kt) 通过本地 Binder 和真实匿名文件描述符检查大消息、双向请求、断开与恢复，以及快速返回前台后的迟到退出请求；[BoxIntentStateTest.kt](app/src/androidTest/java/io/nekohasekai/sfa/flutter/BoxIntentStateTest.kt) 检查未完成 Intent 恢复、完成确认、文本/多 URI 分享与 AtomicFile 冷恢复；[TerminalProcessIpcTest.kt](app/src/androidTest/java/io/nekohasekai/sfa/terminal/TerminalProcessIpcTest.kt) 用仅 Debug 的两个服务实际跨默认/`:ui` 进程验证终端快照、ANSI/UTF-8、大文件描述符消息、UI 死亡、输出背压、查询回复超时及初次连接中断恢复；API 24 检查 `onServiceDisconnected`，API 26+ 另覆盖 `onBindingDied`。配置恢复测试通过默认进程的真实 `BoxHost` 操作服务，另启动生产 `:ui` Activity 保持前台身份。
- **宿主退出与权限：** [BoxHostExitTest.kt](app/src/androidTest/java/io/nekohasekai/sfa/flutter/BoxHostExitTest.kt) 用退出屏障验证关闭或后台准备期间不再请求定位授权，启动失败仍报告，快速返回前台后恢复授权，且旧退出任务完成不会再次阻止前台交互。
- **Taildrop 文件交接：** [TaildropSendManagerTest.kt](app/src/androidTest/java/io/nekohasekai/sfa/backend/tools/TaildropSendManagerTest.kt) 用真实 Android 文件描述符检查前台服务启动被拒绝和 LAZY 任务开始前取消，要求清理会话与全部文件句柄；成功交接后的发送由默认进程独立管理。
- **Root 自动重定向桥接：** [AutoRedirectHandlerIpcTest.kt](app/src/androidTest/java/io/nekohasekai/sfa/bg/AutoRedirectHandlerIpcTest.kt) 绑定仅 Debug 的非导出 `:ui` 测试服务，实际跨进程发送生产 `IAutoRedirectHandler` 的 Binder Parcel，检查旧事务 0 拒绝、日志/监听器/地址集事务 1/2/3 保留，以及流判断事务 4 和重定向数据包事务 5 的 socket 描述符交接、双向数据、发送端 FD 释放和接收端关闭后的远端 EOF。用例由标准 smoke 的全部仪器测试入口执行，不要求 Root；它不启动真实自动重定向或修改系统网络规则。
- [ShellSessionTest.kt](app/src/androidTest/java/io/nekohasekai/sfa/bg/ShellSessionTest.kt) 校验本地和 Root 适配器的双管道输出、PTY 哨兵值及描述符移交失败后的清理。Root 适配器在应用进程内测试，未申请 Root 权限。

- **应用更新绑定与 APK 身份：** [UpdateHTTPBindingTest.kt](app/src/androidTest/java/io/nekohasekai/sfa/flutter/UpdateHTTPBindingTest.kt) 检查下载绑定拒绝明文地址和非法大小且不留缓存，并验证实际 JNI 元数据读取的协程取消及后续重试。[UpdateApkVerifierTest.kt](app/src/androidTest/java/io/nekohasekai/sfa/flutter/UpdateApkVerifierTest.kt) 读取实际已安装 APK 与测试 APK 的身份/签名，覆盖相同或错误包名拒绝、摘要匹配但非 APK 的内容拒绝、非法元数据和非本仓库下载地址拒绝；API 36+ 同时经过系统签名验证接口。真实 GitHub 网络与跨版本覆盖安装的实际验收范围见 [当前验证记录](#当前验证记录)。
- **配置应用与恢复：** [ProfileRecoveryTest.kt](app/src/androidTest/java/io/nekohasekai/sfa/flutter/ProfileRecoveryTest.kt) 覆盖实际 libbox 二进制导入、查询策略持久化、端口占用导致的 JSON 编辑/配置切换/完整备份恢复失败、注入的订阅应用失败恢复，以及停服和未选中配置更新的服务状态；停服 selector 回归核对已保存选择在启动时生效、运行选择在停服后保留、不改配置正文/更新时间或启动服务，并拒绝自动组、失效成员、配置选择/修订及会话冲突；另覆盖启停期间拒绝内容/备份修改、缺定位权限的重载回滚、配置表单内容与元数据共同恢复、下载等待时编辑/关闭自动更新，以及 URL/删除/会话冲突。`failedSelectionRestoresThePreviousSelectionAndService` 连续五轮核对选配置失败恢复、停止释放核心及重新启动，防止服务清理竞态污染后续用例。
- **默认文件与新建模板：** `defaultProfileStaysAvailableAlongsideExistingProfiles` 检查默认文件与其他配置一同显示、持久身份、实际模板的可信库及删除限制；旧系统名称更新保持内容和更新时间，自定义名称及当前选择保留。普通模板回归通过无 `content` 参数的真实新建入口创建本地文件，保持 `isDefault=false`，分别先添加节点或先导入订阅，再执行另一种操作、刷新来源及删除最后代理，核对 auto 不混入 direct、无节点时恢复兜底、根配置和来源归属保留且停服不启动服务。负向回归将完整模板保存为 Remote，或仅修改 `log.level` 后保存为 Local，验证添加节点保留显式 direct。原始 JSON 保存回归核对混合 auto 成员的清理、本地归属注释恢复、其他分组及根配置保留，以及重复保存不刷新时间或写入代次。
- **配置内订阅来源：** 覆盖 URL 导入保持所选默认文件的本地身份且不创建文件、来源的证书字段不覆盖本机信任策略、Clash/Base64/WireGuard 端点、空或混合非法来源拒绝、混合 KCP 的跳过报告及更新后报告清除、XHTTP/VLESS Encryption 分享链接导入及更新、多来源及本地节点隔离、改名/删除后的归属、下载期间选择和内容冲突、来源编辑后旧下载拒绝、移除来源保留本地节点、Parcel/备份回读，以及来源和内容的应用失败恢复。本地/默认文件的自动更新成功及失败重试也使用实际绑定验证。直接更新用例调用生产 `UpdateProfileWork.updateProfiles`，以受控 WorkManager 暂停周期执行，避免重复下载干扰请求计数；测试结束取消并等待任务、恢复原调度实例。这些用例验证更新逻辑及真实绑定，不验证系统后台调度的实际时序；运行结果见下文记录。
- **配置时间与日志级别：** `localProfileTimesFollowSuccessfulContentChanges` 覆盖本地创建/内容编辑的时间记录、无变化保存和重命名不刷新时间、应用失败恢复原内容与时间；二进制订阅测试另检查手动 JSON 编辑保留导入的订阅时间。`logLevelFollowsSuccessfulConfigurationReloads` 覆盖真实内核日志订阅的默认级别、运行中修改 `log.level` 后刷新，以及移除该字段后恢复当前核心的默认值。
- **订阅下载、备份回滚与删除：** 覆盖超过旧 16 MiB 阈值的订阅完成 URL 导入、手动及自动更新并保留服务状态，以及协程取消阻塞中的原生下载。取消用例分别从 IO/Default 调度器发起，共连续执行 20 次，再验证后续请求仍能成功；取消必须结束 JNI 调用且不能作为普通网络失败取消父任务。其他用例覆盖备份文件或设置回滚失败后保留暂存原件、继续其他回滚且不启动服务；运行/停止时拒绝删除选中配置、正常删除未选中配置，以及删除等待互斥锁期间选择变化的复核。下载的分块、gzip、大正文、取消和重定向循环由 [核心订阅测试](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_profile_test.go) 覆盖。
- **设置持久化：** [PreferencePersistenceTest.kt](app/src/androidTest/java/io/nekohasekai/sfa/database/preference/PreferencePersistenceTest.kt) 使用实际 Room 检查普通设置重新读取、提交失败后的缓存恢复、后续排队值保留、取消与回滚顺序，以及 UTF-8 字符串集合；“关闭弃用警告”显式关闭后重新读取及失败恢复仍为关闭。查询策略回归在每次切换 Root/Shizuku 并刷盘后重新打开 Room 数据库读取持久值，同时核对状态流，不以读取同一内存缓存代替持久化验证。
- **LAN 缓存：** `lanCacheTracksEqualSizeWritesSuccessfulReloadsAndRecovery` 使用实际文件和 libbox，覆盖同大小同时间戳写入、保存与运行配置分离、成功重载、失败恢复和停服后的 LAN 状态。
- [ModuleConfigBindingTest.kt](app/src/androidTest/java/io/nekohasekai/sfa/flutter/ModuleConfigBindingTest.kt) 使用实际 AAR 核对 Surge 原文与参数格式化回读、任务下标、二进制附件、静态和动态面板、MITM 证书需求、关闭的候选模块预检、批量安装时的跨模块规则集引用、策略引用与冲突，并检查旧 JSON、非字符串参数及无效分节行被拒绝。`ProfileRecoveryTest` 的 `profileHTTPRewritingUsesKeystoreRoutingAndReloadRecovery` 从本地服务器下载模块，关闭来源后核对带参数的 Map Local 优先于基础规则、重载失败恢复后仍生效、禁用后恢复基础响应。
- **记录设置与 MITM CA：** `captureSettingsAreLocalAndCheckRevisions` 使用实际 libbox 和 AtomicFile，覆盖 version 3 设置迁移/保存/重新打开、raw TCP 开关、修订冲突、本机 HTTPS 字段移除和退役选项拒绝。[MitmCertificateTest.kt](app/src/androidTest/java/io/nekohasekai/sfa/flutter/MitmCertificateTest.kt) 使用实际 Android Keystore 与 sing-ffi，验证 CA 自签名、预哈希签名、私钥不可导出、无自动生成、修订冲突/轮换、AtomicFile 恢复、密钥缺失、大小限制，以及 CRT/模块仅含公钥和完整脚本；不安装设备证书或 Root 模块。
- **路由 MITM：** `routedMITMUsesKeystoreAndTheOriginalOutbound` 将实际 Android TLS 客户端经 mixed CONNECT 入口送入本地服务，使用 Keystore CA 解密、原 selector/direct 出站与独立证书库验证测试服务器。覆盖普通 HTTPS、开启 TCP 解密但无 ALPN 的 HTTP/1.1，以及服务器先发数据的二进制 TLS/TCP；核对 URL、原路由及 TLS 元数据，HTTP 检查重复 Cookie/cURL，TCP 检查双向字节、完整性与 cURL 拒绝，并验证重载停抓。同一用例在服务运行时调用生成的 `UICaptureInjectTask` JNI，检查不存在的合法流 ID、单次使用、非法 Base64 及 `close()` 后注入的取消错误；这些检查不使用 JVM 替身，也不增加独立仪器测试条数。测试服务器证书由 smoke 脚本提供，见 [模拟器 smoke 矩阵](#模拟器-smoke-矩阵)；自有 CA 客户端测试不等于第三方信任库、CT/ECH 或 Root 模块的兼容性验收。
- **HTTP 改写、资源导入与 Cron：** `profileHTTPRewritingUsesKeystoreRoutingAndReloadRecovery` 使用实际 sing-ffi、Keystore、mixed CONNECT 和 HTTP 服务器，覆盖平级 MITM/脚本与改写、HTTPS 离线 Mock、跨域映射重新匹配路由、响应改写、停记录后继续处理及应用失败恢复；复合条件检查嵌套 all/any、方法/头部及状态匹配、各阶段不匹配，以及改写方法、Host 和头部后仍使用原请求/响应快照。资源用例先通过实际 `content://` 文档流完成本地文件和脚本导入，再检查 999 状态、MIME、后查找/内部反向引用 → jq → 脚本的顺序及本地文件更新。[HTTPCompoundMatchConfigTest.kt](app/src/androidTest/java/io/nekohasekai/sfa/flutter/HTTPCompoundMatchConfigTest.kt) 检查实际 libbox AAR 对各类条件的完整校验及格式化、非法对象和禁用请求规则中的响应条件拒绝。`localResourceImportsKeepRevisionsRecoverFailuresAndCleanCancelledCopies` 覆盖重名资源、修订冲突、应用失败恢复、文档读取失败和阻塞读取期间取消后的清理。`independentCronUsesRoutingAndStopsWithTheService` 覆盖定时路由请求、抓包启停、非法 Cron 保存拒绝及移除配置后不再请求。本地订阅/定时请求服务器按连接处理对端断开，允许服务重载或停止时取消在途 Cron 请求后继续接受新请求；监听失败及其他异常仍使测试失败，响应内容、请求次数、配置恢复和停止后的不再调度继续由原有断言检查。
- **脚本：** `httpScriptsUseRoutedClientTimersAndPersistentNamespaces` 使用仅当前路由可解析、也匹配脚本范围的 HTTP 目标，检查异步回调及防递归、定时器、磁盘快照、规则改名/重载/清空记录后保留值、命名空间隔离、默认联网及显式空允许列表禁止联网。
- **事件与手动脚本：** [ScriptConfigBindingTest.kt](app/src/androidTest/java/io/nekohasekai/sfa/flutter/ScriptConfigBindingTest.kt) 检查实际 AAR 的事件/Generic/Stream 与 HTTP/3 格式化及 schema、raw TCP 设置、禁用任务校验、非法事件/源码/路径和字段组合拒绝。`scriptLifecycleEventsAndManualDebugUseTheCurrentAndroidCore` 使用真实本地服务，核对启动与相同 JSON 重载事件、处理代次及应用中拒绝准入，手动 Cron/event/generic 的上下文、原下标、结果/日志、配置修订和本地/远程会话冲突，以及无限运行 VM 的取消；真实 Wi-Fi/蜂窝切换仍需设备验收。
- **WARP MASQUE / WireGuard：** [WarpMasqueConfigTest.kt](app/src/androidTest/java/io/nekohasekai/sfa/flutter/WarpMasqueConfigTest.kt) 使用临时 ECDSA 密钥，检查实际 libbox AAR 的 HTTP/2、HTTP/3、新旧字段兼容、凭据/地址格式化及非法账号拒绝。[WarpWireGuardConfigTest.kt](app/src/androidTest/java/io/nekohasekai/sfa/flutter/WarpWireGuardConfigTest.kt) 检查原生 WireGuard 端点、原始密钥、地址和 reserved 字节的格式化，以及非法字段和旧出站结构拒绝。[WarpRegistrationTest.kt](app/src/androidTest/java/io/nekohasekai/sfa/flutter/WarpRegistrationTest.kt) 以注册替身及实际 Room/libbox 验证两个协议的所选配置持久化、跨出站/端点重名、分组成员、本地标记、订阅保留、本机会话/配置修订/选择/过渡状态冲突及同账号重试；`ProfileRecoveryTest.registeredWarpAccountsSurviveFailedApplicationsAndRetryWithoutRegisteringAgain` 验证运行中 MASQUE 保存失败后恢复文件、时间与服务，以及同账号重试。上述用例不调用 Cloudflare API，核心注册和传输回归见 [libbox.md](libbox.md#cloudflare-warp-masque)。
- **XHTTP 与 VLESS Encryption：** [XHttpVlessConfigTest.kt](app/src/androidTest/java/io/nekohasekai/sfa/flutter/XHttpVlessConfigTest.kt) 使用临时参数检查实际 libbox AAR 的 XHTTP 模式、HTTP 版本及上下行分离配置、VLESS 加密/解密与 Vision 字段格式化、非法配置拒绝；来源测试另验证加密分享链接导入、更新及失败后内容/归属保留。模拟器配置检查不连接外部协议服务器，核心真实传输回归见 [libbox.md](libbox.md#xhttp-与-vless-encryption)。

### 模拟器 smoke 矩阵

模拟器镜像名称依据 [Google SDK 系统镜像清单](https://dl.google.com/android/repository/sys-img/google_apis/sys-img2-1.xml)；16 KiB 测试方式见 [Android 官方文档](https://developer.android.com/guide/practices/page-sizes)。smoke 读取设备实际页大小，普通镜像要求 4096、`ps16k` 要求 16384，不能仅凭镜像名称记录通过。页大小优先使用 `getconf PAGE_SIZE`；旧系统缺少该命令时从 `/proc/self/smaps` 的 `KernelPageSize` 读取，并在结果中记录采集来源，不按 Android 版本猜测。所有矩阵均为临时 x86_64 模拟器，不代表 ARM64 实机或系统 CA 模块安装已验收。

统一入口为 [android_smoke.py](tools/android_smoke.py)：安装应用和仪器测试 APK，分别重置应用数据后运行 UI smoke 与原生回归，前一组失败不跳过后一组。UI 覆盖首次启动、Base64 混合 URL 订阅导入所选默认文件、未完成导入的短后台往返、跳过报告、VPN 授权、启停、配置文件与实际内核分组同页、底栏设置入口及进程重启后配置保留；在未完成导入、运行和停服三种状态分别按 Home 等待 2 秒，核对后台及返回时沿用原 UI PID、导入表单或配置状态保留，以及运行时 VPN 主进程 PID 与前台服务持续存在，保存分阶段进程时间线。日常 smoke 不再等待自然 5 分钟回收及 JobScheduler 调度，作业时限为 25 分钟；退出策略的时间边界继续由上述 JVM 虚拟时间回归检查。原生组运行全部仪器测试并拒绝零测试结果。脚本仅用于 CI 模拟器，不能对保有用户数据的设备执行。

- **结果与日志：** `build/android-smoke/` 保存截图、logcat、失败堆栈、仪器测试输出及带源码 SHA、实际 SDK/版本/构建指纹/页大小的 `results.json`，超时也保留日志。每组测试在应用启动前持续采集 main/system/crash/events 日志，结束后保存 Activity、服务、JobScheduler、进程冻结和内存状态，API 30+ 另保存该应用的系统退出记录；`am start -W` 的输出单独保存，避免启动过程被末尾日志截断。当前代次的服务启动/重载失败由 `BoxService` 记录原始异常及堆栈，smoke 另提取为各组的 `service-errors.txt`，用于定位来不及在界面观察的错误；服务状态确认及失败恢复流程不变。
- **启动与导入：** 首次仪表盘等待允许截图后分别关闭一次 Google APIs 模拟器的 Pixel Launcher ANR 或预装 Messenger 崩溃弹窗，再重新打开 B-box。Messenger 专例须匹配系统包 `android`、标题 `Messenger has stopped` 和 `android:id/aerr_close`，另保存弹窗窗口 XML；重复或其他弹窗、B-box 自身错误仍使测试失败。导入 smoke 等待弹层保存按钮在连续两次窗口观察中位置稳定后点击，记录实际点击边界；保存后须返回保持原配置名称的仪表盘，在来源页确认一个受支持节点及一个不支持的 KCP 节点的跳过原因已持久化，并检查实际核心节点及原分组。CI 通过 loopback SOCKS5 和 ADB reverse 提供可用节点，保存 `subscription-proxy.json` 连接诊断；默认规则集及探测目标仍需 runner 能联网访问。
- **菜单长按：** Android 7 的 shell `input swipe` 使用未知工具类型，固定 Flutter 将其映射为 unknown，触摸菜单因此不响应。测试 APK 的 [SmokeGestureInstrumentation.java](app/src/androidTest/java/io/nekohasekai/sfa/flutter/SmokeGestureInstrumentation.java) 使用 `UiAutomation` 注入明确的手指事件；[测试清单](app/src/androidTest/AndroidManifest.xml) 的普通 runner 仍指向 B-box，手势助手只指向测试包。脚本安装后及调用前核对实际目标，记录坐标、时长、输入结果，并确认 B-box UI 进程 PID 保持一致。助手只用于 CI，不加入原生 JUnit 用例计数，生产界面继续使用原有手势组件。
- **MITM 测试服务器：** 脚本在 CI 临时目录生成独立测试服务器证书，经 ADB reverse 提供 HTTP 和原始流两个 TLS 端点，只把公钥 CA 传给仪器测试；私钥不写入仓库、设备或上传产物，套件结束删除。单独运行路由 MITM 用例需要脚本提供的 `mitmOriginPort` / `mitmTCPOriginPort` / `mitmOriginCA` 参数。
- **存储与内存：** 模拟器数据分区统一设为 4 GiB，以容纳完整核心的测试 APK 及安装数据。API 36 / 16 KiB 另显式分配 6 GiB RAM：默认镜像曾在冷启动期间杀掉前台 B-box，4 GiB 配置也曾在后台约 60 秒杀掉 UI 和默认进程，系统退出记录均为 `LOW_MEMORY`；该矩阵用于页大小兼容验证，不是低内存压力测试。公开仓库使用的 `ubuntu-24.04` runner 内存规格为 [16 GB](https://docs.github.com/en/actions/reference/runners/github-hosted-runners)，准备步骤另记录实际主机内存。smoke job 不编译原生库，下载镜像前移除该临时 runner 上不使用的预装 NDK，为系统镜像和数据分区留空间；构建 job 的 NDK 不受影响。

### Root CA 回归

统一工作流的 `root-ca` job 在独立 Linux PID/mount namespace 中运行 [test_mitm_ca.py](tools/test_mitm_ca.py)，使用 BusyBox 和导出的原始脚本，覆盖 APEX 延迟就绪、旧系统缺少 APEX、hash 冲突和原证书保留、已有二级后代/隐藏模块路径、同一 namespace 的重新挂载、准备失败、service 重试和禁用退出。该测试只在 Actions 运行，不对本机 Android 做 Root 挂载，也不代表真实 Magisk/KernelSU/APatch 安装与重启已验收。

### 当前验证记录

2027-01-02 Surge 模块验证使用应用源码 `aad6c0bada89181545882bb346a2341a0aa45fee` 和 sing-box 核心 `14c84650b12a4bf8cc82c2fb852b06d8b9db373e`。[核心作业](https://github.com/giturass/B-box/actions/runs/53280366455/job/165001451858)和 [Android 作业](https://github.com/giturass/B-box/actions/runs/53280366455/job/165001452028)均检出该核心。核心的 Surge 模块回归覆盖同名规则集合并、加密 DNS 服务器的域名解析、脚本及面板，远程规则集刷新通过竞态检查。[Root CA 作业](https://github.com/giturass/B-box/actions/runs/53280366455/job/165001452145)通过。界面测试与截图见 [Flutter 验证记录](flclash.md#当前验证记录)。

Android 完成 x86_64 libbox、Flutter Debug AAR、other 和 play 的 Kotlin 编译及模拟器应用与测试 APK 构建。[JVM 报告](https://github.com/giturass/B-box/actions/runs/53280366455/artifacts/18458452600)共 35 个套件、220 项测试，全部通过。

[统一验证](https://github.com/giturass/B-box/actions/runs/53280366455)最终 8 个作业全部通过。API 24 [首次运行](https://github.com/giturass/B-box/actions/runs/53280366455/job/165004021848)时，系统进程 `com.android.documentsui` 崩溃，弹窗遮挡仪表盘，UI 检查超时，原生测试通过。使用同一份[模拟器 APK](https://github.com/giturass/B-box/actions/runs/53280366455/artifacts/18458861591)单独[重跑 API 24](https://github.com/giturass/B-box/actions/runs/53280366455/job/165007213413)后，两组检查均通过。

四份通过报告的源码 SHA、系统镜像及实际页大小已核对。API 24、31 和 36 为 4 KiB，另有 API 36 为 16 KiB。每台模拟器均通过 UI 检查和 134 项原生测试，含 7 项模块绑定测试及带参数的 Map Local 重载恢复测试。本机仅作静态检查和报告核对。本轮未构建签名 APK，未验收 ARM64 实机及第三方线上模块。后续提交仅更新验证记录。

2026-12-24 发布 [B-box 1.0.6](https://github.com/giturass/B-box/releases/tag/v1.0.6)（versionCode `754`）。发布源码为 [`744cdf2e332eb7a7357ad9edba3a94ada073cf24`](https://github.com/giturass/B-box/commit/744cdf2e332eb7a7357ad9edba3a94ada073cf24)，Android 基线为 `7be91afe`，核心为基于 `v1.15.0-beta.5` 的 [`9b56bd7255a9cbe73d57ad05713a34239edcd89e`](https://github.com/giturass/sing-box/commit/9b56bd7255a9cbe73d57ad05713a34239edcd89e)。

同一提交的[统一测试](https://github.com/giturass/B-box/actions/runs/51553286379)全部 8 个作业通过，覆盖核心、Root CA、[Flutter](flclash.md#当前验证记录)、Android/JVM 和四组模拟器 smoke（API 24、31、36 / 4 KiB、36 / 16 KiB）。JVM 报告共 35 个套件、219 项测试，全部通过。

[ARM64 Release 工作流](https://github.com/giturass/B-box/actions/runs/51553292628)全部 3 个作业通过，`publish_release=true`。从发布页下载的 [APK](https://github.com/giturass/B-box/releases/download/v1.0.6/B-box-1.0.6-arm64-v8a.apk) 为 47,828,126 字节，SHA-256 为 `aa4f8fa5f1800674690024c2216e013fb21350f3996bdb65f63d08b188144121`，与[更新元数据](https://github.com/giturass/B-box/releases/download/v1.0.6/B-box-version-metadata.json)及 GitHub 产物摘要一致。APK v2 签名有效，签名证书与 1.0.5 一致。

本机仅静态核对源码约束、依赖副本、差异、文档链接、AAR 绑定及发布产物。未覆盖 ARM64 实机、真实 Root 自动重定向、外网 WARP/Tailscale 连接及人工视觉验收。

2026-12-21 上游同步与核心更新的功能/测试源码 [`17bcc6527fb05409536c28b2bbe58b13df3439b5`](https://github.com/giturass/B-box/commit/17bcc6527fb05409536c28b2bbe58b13df3439b5)，Android 基线为 `75fba13e`，核心为 [`9978f826e2dfcc739e4109bbd936e1e0f2ee23ba`](https://github.com/giturass/sing-box/commit/9978f826e2dfcc739e4109bbd936e1e0f2ee23ba)，以 `v1.15.0-beta.4` 为发行基线并同步官方 `testing b3997a0d`。直接采用 sing-ffi、统一 VPN/F5 认证、拉取式 Taildrop、核心 Connections 和 Ghostty 共享解析器，移除旧绑定、推流接口及已被官方 Vision 覆盖的 sing-vmess 副本。取消发生在 Taildrop worker 启动前时拒绝成功移交；路由回归使用官方 TLS 分片模式类型。

该源码已通过[统一测试工作流](https://github.com/giturass/B-box/actions/runs/50788098846)全部 8 个作业：[核心](https://github.com/giturass/B-box/actions/runs/50788098846/job/156731161139)、[Flutter](https://github.com/giturass/B-box/actions/runs/50788098846/job/156731161512)、[Android/JVM](https://github.com/giturass/B-box/actions/runs/50788098846/job/156731161596)、[Root CA](https://github.com/giturass/B-box/actions/runs/50788098846/job/156731161896) 及四组模拟器（[API 24](https://github.com/giturass/B-box/actions/runs/50788098846/job/156736525464)、[API 31](https://github.com/giturass/B-box/actions/runs/50788098846/job/156736525388)、[API 36 / 4 KiB](https://github.com/giturass/B-box/actions/runs/50788098846/job/156736525566)、[API 36 / 16 KiB](https://github.com/giturass/B-box/actions/runs/50788098846/job/156736525525)）。核心扩展及协议、HTTP 调试和路由 race 回归、Flutter 分析/测试/AAR、JVM、原生仪器测试及 UI smoke 均成功。同源码亦通过[独立 ARM64 Release 工作流](https://github.com/giturass/B-box/actions/runs/50789243059)全部 3 个作业，完成 sing-ffi/Flutter Release AAR、签名 APK、身份/架构/签名校验及[产物上传](https://github.com/giturass/B-box/actions/runs/50789243059/artifacts/17432824563)；`publish_release=false`，未发布 Release。

本机仅执行源码约束、三个依赖副本哈希、差异、YAML/脚本语法和文档链接静态检查，未本机编译。未覆盖 ARM64 实机、真实 Root 自动重定向、真实网络下 WARP/XHTTP/MITM 与人工视觉验收。随后文档提交只记录以上源码的结果，不将此前失败工作流或历史构建作为本次验收。

2026-12-12 上游同步核对补齐工作树基于 `f032f93e46b9fef524b61e9cf826fcc0e9af54b7`，补齐 SFA 上游 `36e2b21b`（`Application.onCreate` 注册 `PackageQueryManager` 监听、`ACTION_PACKAGE_REMOVED`、`play` flavor Shizuku `<queries>`、`appIcon` 走 `PackageQueryManager`）、`009bc524`（`ACCESS_LOCAL_NETWORK` 移至 `MainActivity` 首次创建）、`a96263b7`（`ShortcutActivity` 与 `shortcuts.xml` 切换快捷方式，包名适配为 `io.ericlee.bfa`），清理重复 `UpdateProfileWork.reconfigureUpdater()` 与未调用的 `TailscaleStatusViewModel.reauthenticate`，同步 `about.dart`、`flclash-manifest.json` 及文档。本机仅运行 `git diff --check`、`python3 tools/verify_newui.py`、`python3 core/.b-box/verify.py`、清单哈希和文档链接静态核对；该未提交工作树尚未运行 Actions、编译构建、JVM/模拟器测试或实机验收，下方已提交源码的通过记录不代表本次工作树已通过。

2026-12-12 同步 `sing-box v1.15.0-alpha.18`（核心子模块 [`32cf6107`](https://github.com/giturass/sing-box/commit/32cf610715cdc5cdbe5d72d1ffde9ab7622fefb5)）、`sing-box-for-android faf6a7f5`、`FlClash v0.9.6-pre.3+1` / `prism_ui 95ad1f1b` 及 Tailscale 重新认证后的已提交源码 `f032f93e46b9fef524b61e9cf826fcc0e9af54b7`，已通过[统一测试工作流](https://github.com/giturass/B-box/actions/runs/48921585371)全部 8 个作业：[core](https://github.com/giturass/B-box/actions/runs/48921585371/job/150469748676)、[flutter](https://github.com/giturass/B-box/actions/runs/48921585371/job/150469746297)、[root-ca](https://github.com/giturass/B-box/actions/runs/48921585371/job/150469747555)、[android](https://github.com/giturass/B-box/actions/runs/48921585371/job/150469777602) 及四组模拟器 smoke（[API 24](https://github.com/giturass/B-box/actions/runs/48921585371/job/150469746659)、[API 31](https://github.com/giturass/B-box/actions/runs/48921585371/job/150469748280)、[API 36 / 4 KiB](https://github.com/giturass/B-box/actions/runs/48921585371/job/150469748924)、[API 36 / 16 KiB](https://github.com/giturass/B-box/actions/runs/48921585371/job/150469802492)）。同源码亦通过[独立 ARM64 Release 工作流](https://github.com/giturass/B-box/actions/runs/48924850208)全部 3 个作业（[core](https://github.com/giturass/B-box/actions/runs/48924850208/job/150472721953)、[flutter](https://github.com/giturass/B-box/actions/runs/48924850208/job/150472721725)、[build](https://github.com/giturass/B-box/actions/runs/48924850208/job/150473789535)），完成签名 APK 构建、身份/架构/签名校验及[产物上传](https://github.com/giturass/B-box/actions/runs/48924850208/artifacts/16595771328)，`publish_release=false` 发布步骤跳过。未覆盖：ARM64 实机、真实 Root 自动重定向、真实网络下的 WARP/XHTTP/MITM 与人工视觉验收。下列既有记录只适用于各自列出的此前源码 SHA。

2026-12-02 新建空白配置并直接打开原始 JSON 编辑器的功能及测试源码 `7b4c79461dd0d0b14db4467158317ea186d648d6`，已通过[统一测试工作流](https://github.com/giturass/B-box/actions/runs/46798650651)的全部 8 个作业。[核心](https://github.com/giturass/B-box/actions/runs/46798650651/job/143179066866)的 Go 扩展及协议、配置、抓取和路由 race 步骤与 [Root CA](https://github.com/giturass/B-box/actions/runs/46798650651/job/143179066919) 回归全部成功；Flutter 分析、新增 5 项创建流程回归、整套交互/布局及 ARM64 Debug/Release AAR 结果见[界面验证记录](flclash.md#当前验证记录)。

[Android 作业](https://github.com/giturass/B-box/actions/runs/46798650651/job/143179066293)重新生成匹配的 x86_64 libbox 与 Flutter Debug AAR，other/play Kotlin 编译及 Debug 应用、仪器测试 APK 构建成功；[JVM 报告](https://github.com/giturass/B-box/actions/runs/46798650651/artifacts/15566082234)为 otherDebug 的 26 个套件、166 项全部通过，无失败、错误或跳过，未运行 Play JVM 测试。四组 smoke 覆盖 API 24、31、36 的 4 KiB 页及 API 36 的 16 KiB 页，每组 UI/native 均通过，130 项原生用例成功，合计 520 次执行；四份 `results.json` 的源码 SHA、SDK、系统镜像及实际页大小均已核对，[16 KiB 产物](https://github.com/giturass/B-box/actions/runs/46798650651/artifacts/15566725380)确认实际页大小 16384。

本机仅执行 `git diff --check`、`python3 tools/verify_newui.py`、文档链接和产物报告静态核对，没有编译或运行动态测试。本次未触发签名 Release；新增创建流程的 Flutter 回归使用桥接替身，尚未完成该流程的桌面导航、Android 专项实机和人工视觉验收。后续验证记录提交仅更新文档；下列既有记录只适用于各自列出的此前源码 SHA。

2026-12-02 [核心同步](libbox.md#基线与集成方式)的最终功能及测试源码 `441fa949fec687c758066c7fa56fa67e0a697602`，核心固定为 [`648ce0109c9ba3dd813506e3fdfb415f78512591`](https://github.com/giturass/sing-box/commit/648ce0109c9ba3dd813506e3fdfb415f78512591)，基于官方 `v1.15.0-alpha.16` / `21ce047e1941eddc15f3bb99e77f99f3163a1f05`。旧核心 `a5648629042cba118dfecbc3abadf7ffffc84558` 已保存在 fork 的 `b-box-1.15.0-alpha.15` 分支；37 个既有提交在变基后的净差异一致，62 个 UI 扩展文件全部保留，再同步 sing-tun/sing-vmess 副本、XHTTP QUIC 接口和显式绑定接口的脚本事件。Android 对接新流判断 socket，保留已退役 Binder 编号及现有 Root 生命周期。

最终源码的[统一工作流](https://github.com/giturass/B-box/actions/runs/46791140750)已通过全部 8 个作业，包括核心、Flutter、Android、Root CA 和四组模拟器检查。核心实际执行 17 次 Go 测试，其中 13 次启用 race，20 次包运行均成功；新增上游 DNS/config 回归及绑定接口事件在普通/race 检查中执行，HTTP 调试/路由的 JSON 日志记录 497 个顶层用例与 1130 个子用例通过，无跳过、失败或竞态诊断。Flutter 分析为 173 项 info、0 warning/error，交互/布局 1059 项通过、1 项跳过，ARM64 Debug/Release Flutter AAR 均构建成功。Android 重新生成 x86_64 libbox 与 Flutter Debug AAR，other/play Kotlin 编译、Debug 应用和仪器测试 APK 构建成功；[JVM 报告](https://github.com/giturass/B-box/actions/runs/46791140750/artifacts/15562740526)为 otherDebug 的 26 套件、166 项唯一用例全部通过，无失败、错误或跳过，未运行 Play JVM 测试。

四组 smoke 覆盖 API 24、31、36 的 4 KiB 页及 API 36 的 16 KiB 页，每组 UI/native 均通过，实际执行 130 个原生用例，0 失败、跳过、重复执行或重试，合计 520 次成功执行。四份 `results.json` 的源码 SHA、镜像及实际页大小均已核对；[16 KiB 报告](https://github.com/giturass/B-box/actions/runs/46791140750/artifacts/15562417579)确认 `google_apis_ps16k/x86_64` 和实际页大小 16384。新增 `AutoRedirectHandlerIpcTest` 在四组中均实际执行并通过，验证旧事务号退役、新 socket 方法、跨进程双向数据及描述符交接/关闭；该 fixture 不启动真实 Root 重定向。

同一最终源码的[ARM64 Release](https://github.com/giturass/B-box/actions/runs/46791281399)独立完成核心、Flutter 与签名 APK 构建及身份、API 24、架构、签名和更新元数据校验；`publish_release=false`，发布步骤跳过，[APK 与元数据 Artifact](https://github.com/giturass/B-box/actions/runs/46791281399/artifacts/15562401250)已上传。实际 APK 为 49,909,727 字节，SHA-256 与元数据一致。[本轮 AAR](https://github.com/giturass/B-box/actions/runs/46791281399/artifacts/15562077110)经 `javap` 核对，29 份非测试 UI 源码的 15 类型、53 函数、36 方法与 19 字段访问器均匹配；平台、命令、Tailscale/Taildrop/Shell 的导出签名保留。实际 APK 的 DEX 中 121 个 libbox 目标类、657 个唯一方法签名及 875 个调用位置全部与该 AAR 匹配。

[首轮统一工作流](https://github.com/giturass/B-box/actions/runs/46789643337)的源码 `d610d02ca183eb92557317d4de607417d28f5192` 核心检查通过，但 Debug fixture 的 AIDL getter 遮蔽外部字段导致 Kotlin 编译失败，Flutter AAR 同时遇到 Kotlin 依赖下载缺项。随后显式限定 fixture 字段作用域，最终源码重新运行上述检查与 Release 构建；Flutter 下载问题未复现。两轮结果分别记录，不将首轮或此前 alpha.15 的通过结果当作最终源码验收。

本机只执行差异、源码约束、依赖模块哈希、Go 格式/语法、文档链接及 AAR/DEX 静态核对，没有编译或运行动态测试。未覆盖 ARM64 实机、真实 Root 自动重定向及 BPF map 启停恢复、Cloudflare WARP/XHTTP 网络互通、真实流量的抓取/脚本行为与人工视觉验收。

2026-12-01 原生 `.bbmd` 模块的功能及测试源码 `4d3a0e3e5bab48f6088fa5f07a38758c56696054`、核心 `7aba09fdf515f5e2141c5e6cf9bf3f89cd68ef4c` 已通过[统一工作流](https://github.com/giturass/B-box/actions/runs/46637694651)的全部 8 个作业。核心实际检出上述指针，原生模块 `^TestUI` 回归及 HTTP/MITM、路由、脚本和规则集 race 检查通过；Flutter 分析、交互/布局和 ARM64 Flutter AAR 的结果见[界面记录](flclash.md#当前验证记录)。Android 重新构建匹配的 x86_64 libbox 与 Flutter Debug AAR，完成 other/play Kotlin 编译及模拟器应用/测试 APK 构建；[JVM 报告](https://github.com/giturass/B-box/actions/runs/46637694651/artifacts/15484870119)的 26 个套件、166 个唯一用例全部通过，无失败、错误或跳过。

四组 smoke 覆盖 API 24、31、36 的 4 KiB 页及 API 36 的 16 KiB 页，UI/native 均通过。每组 129 个原生用例实际执行一次并成功，其中六项 `ModuleConfigBindingTest` 验证原生贡献、配置回读、附件、完整配置预检、禁用任务和数组下标、旧 Surge 内容及无效字段拒绝；`DescribeModule` 与 `DescribeProfileModule` 的 Cron/event/generic 首项明确检查 `index` 字段存在且为 `0`。报告的源码 SHA、系统镜像和实际页大小均已核对。本机仅执行差异、源码约束、Go 格式、原生 JSON 示例及文档链接静态检查，未在本机编译或运行动态测试；本轮未触发签名 Release，ARM64 实机与第三方流量处理未验收。后续验证记录提交仅更新文档。

2026-11-30 远程规则集手动更新的主仓源码 `df129d3ddf5bd32e5115af6982cd964dc680d38c`、核心 `89f07f1cba0a0fb9fb745a0633e309af24e2c1bc` 已通过[统一工作流](https://github.com/giturass/B-box/actions/runs/46333815062)的全部 8 个作业。核心扩展及规则集串行/缓存失败 race 回归通过；Flutter 分析成功（171 项 info、0 warning/error），交互/布局测试 1055 项通过、1 项跳过，ARM64 Flutter AAR 构建成功。Android 重新生成包含 `UIRuleSetUpdateTask` 的 x86_64 libbox，完成 other/play Kotlin 编译和 Debug 应用/测试 APK 构建；JVM 26 个套件、166 项全部通过，其中 `BoxRuleSetsTest` 的 3 项均通过。API 24、31、36 的 4 KiB 页及 API 36 的 16 KiB 页四组原生测试各 `OK (123 tests)`，均包含实际规则集更新绑定用例，UI smoke 最终均通过。

[首轮 Actions](https://github.com/giturass/B-box/actions/runs/46333427573) 的主仓 `c9764bff5e02e7dbe086a2bb774440d3586aacdb` / 核心 `638ca5fbfbe7baa31835d3d2221b6b7d98c8830e` 因新增测试使用空 inline 规则集而失败，随后修正夹具。上述最终源码的 API 36 / 4 KiB 组首次在设置页返回首页时连续报告 UI idle 不可用，等待“Stop”超时；该次原生 123 项已通过，只重跑该作业后 UI/native 均通过，未改源码。Termux 完成主仓/核心差异、Go 格式、文档本地链接及 `python3 tools/verify_newui.py` 静态检查，未在本机编译或运行动态测试。本轮未触发 ARM64 Release，规则集页仍无专门的视觉或实机验收；下述核心同步记录属于此前源码。

2026-11-30 [核心同步](libbox.md#基线与集成方式)的源码 `6b17046b2db2f1ecbf8701724633f9e1f24611d2` 已通过[统一工作流](https://github.com/giturass/B-box/actions/runs/46307127613)的全部 8 个作业。核心固定为 `f6a5e89ee39f5f3279a7a2dfdc5b38c922cc9fa7`，从指定应用基准的干净核心重新变基到官方 `v1.15.0-alpha.15`；全部 27 项 B-box 改动和 61 个 `experimental/libbox/ui_*.go` 文件保留。本轮重新运行上游标签祖先与四份依赖模块哈希核验、`git diff --check` 和 `python3 tools/verify_newui.py`，没有复用既有验收结果。

[核心作业](https://github.com/giturass/B-box/actions/runs/46307127613/job/141484929146)实际执行 15 条 Go 测试命令，其中 11 条启用 race，全部使用 `-count=1`，没有失败或数据竞争报告。Flutter 分析成功（161 项 info，0 warning/error），交互/布局测试 1024 项通过、1 项跳过，ARM64 Flutter AAR 构建成功。Android 重新生成 x86_64 libbox 与 Flutter Debug AAR，完成 other/play Kotlin 编译、Debug 应用/测试 APK 构建；JVM 报告为 25 个套件、163 项测试，失败、错误和跳过均为 0。API 24、31、36 的 4 KiB 页及 API 36 的 16 KiB 页四组 smoke 各完成 `OK (119 tests)`，UI/native 均通过；16 KiB 组产物的 `results.json` 确认实际 SDK 36、`google_apis_ps16k/x86_64` 镜像及 `getconf` 页大小 16384；四组合计 476 次原生测试执行成功。

同一源码的 [ARM64 Release](https://github.com/giturass/B-box/actions/runs/46307161157)独立完成核心、Flutter 与签名 APK 构建、安装身份/最低 API 24/ARM64/签名及更新元数据校验；`publish_release=false`，发布步骤跳过，[APK 与元数据 Artifact](https://github.com/giturass/B-box/actions/runs/46307161157/artifacts/15328387538)已上传。[本轮 libbox AAR](https://github.com/giturass/B-box/actions/runs/46307161157/artifacts/15328288199)经 `javap` 静态核对：29 个非测试 UI 源文件的 14 个导出类型、83 个函数/方法及 19 个公开字段的访问器与当前 Go 声明匹配，应用使用的 91 个 libbox 类和 81 个静态方法均存在；PlatformInterface、CommandServer、Tailscale/Taildrop 与 Shell 绑定保留。

未覆盖：ARM64 实机功能与真实 Cloudflare WARP/XHTTP 网络互通、真实流量下的抓取/脚本行为，以及人工视觉验收。本机只执行源码、依赖哈希、文档链接和字节码静态检查，没有编译或运行动态测试。

2026-11-27 [核心同步](libbox.md#基线与集成方式)：应用工作树基于 `e6ddfd9e3ad1cafa201009817c35ae7083bcad4a`，固定 fork [`29655c46dcda9c7f769f3bc8d46807e85319e8a9`](https://github.com/giturass/sing-box/commit/29655c46dcda9c7f769f3bc8d46807e85319e8a9)。上游标签祖先、四份依赖的模块哈希、61 个 `experimental/libbox/ui_*.go` 文件与旧 fork 一致性、Linux/amd64 下带 QUIC/XHTTP 的 `go list -mod=readonly -deps -test` 依赖解析、`git diff --check` 和 `python3 tools/verify_newui.py` 均为静态检查。此工作树未运行 Actions，尚未生成或编译 Android 绑定、运行 Go/Flutter/JVM 与模拟器测试，也未构建或发布签名 Release。

2026-11-25 请求重放、HTTP 断点及正文查看器拆分的功能/测试源码 `1aa3875b462b1c8e2e381647a71704cc486ef100` 已通过 [统一工作流](https://github.com/giturass/B-box/actions/runs/45621358974) 的全部 8 个作业，核心子模块固定为 `94b69093d2867435035188df8e439f6f0d033a0a`。[核心作业](https://github.com/giturass/B-box/actions/runs/45621358974/job/139230069229) 中 `experimental/httpdebug` 在无 QUIC 与 `with_quic` 两次 race 运行里，`TestReplay*` 2 项和 `TestBreakpoint*` 6 项均通过；`TestUICaptureReplay*` 由 libbox 的 `^TestUI` 步骤及 race 步骤的筛选覆盖，这两步未输出逐用例结果，仅确认包测试成功且没有数据竞争报告。[Android 作业](https://github.com/giturass/B-box/actions/runs/45621358974/job/139230068867) 的 `testOtherDebugUnitTest`（含 [CaptureInjectTasksTest.kt](app/src/test/java/io/nekohasekai/sfa/flutter/CaptureInjectTasksTest.kt) 的重放用例）与 Debug APK 构建成功；API 24/31/36 及 36 的 16 KB 页 smoke 作业全部成功，但仪器测试没有重放或断点用例。Flutter 结果见 [界面验证记录](flclash.md#当前验证记录)。

未覆盖：真实 Android 流量下的重放与断点、断点桥接方法的 JVM 用例、ARM64 实机及签名 Release 的功能验收。本机仅执行 `git diff --check`、`python3 tools/verify_newui.py` 并读取 Actions 元数据与日志，未编译或运行动态测试。下列既有记录只适用于各自列出的此前 SHA。

2026-11-25 核心与 Prism UI 的 fork 子模块迁移、依赖副本核验及浅克隆维护竞态修正的功能/测试源码 `50d9af3c06188caf421ca80720c7630ee64c2db9` 已通过 [统一工作流](https://github.com/giturass/B-box/actions/runs/45519227015) 的全部 8 个作业。核心子模块固定为 `205d9dcbd760d9926a4a2fcd56ab9f8c938fd2a5`，Prism UI 固定为 `4fb95855bd916497a41e5c79ff1c6b156bcbe9a3`；三个上游比较基线保持各自独立，集成方式分别见 [核心说明](libbox.md#基线与集成方式) 和 [界面来源](flclash.md#参考版本与来源清单)。

[核心作业](https://github.com/giturass/B-box/actions/runs/45519227015/job/138886536556) 实际检出上述 fork 提交，通过 `v1.15.0-alpha.13` 的祖先检查和四份依赖副本哈希核验，使用 Go 1.26.10 执行 15 条测试命令，其中 11 条启用 race、全部使用 `-count=1`；17 次包测试执行全部成功。四组抓取与路由 JSON 结果的顶层用例数如下，失败、跳过及数据竞争报告均为 0。

| 核心测试组 | 顶层用例通过 |
| --- | --- |
| httpdebug，无 QUIC | 220 |
| route，无 QUIC | 6 |
| httpdebug，`with_quic` | 227 |
| route，`with_quic` | 6 |

[Root CA 作业](https://github.com/giturass/B-box/actions/runs/45519227015/job/138886536586) 的 15 项发布工具、6 项 mount/boot 测试及 ShellCheck 通过。Flutter 分析、交互/布局、ARM64 Debug/Release Flutter AAR 及截图审查结果由 [界面验证记录](flclash.md#当前验证记录) 维护。[Android 作业](https://github.com/giturass/B-box/actions/runs/45519227015/job/138886536392) 完成 x86_64 libbox、Flutter Debug AAR、other/play Kotlin、AIDL 及 [模拟器应用/测试 APK](https://github.com/giturass/B-box/actions/runs/45519227015/artifacts/14979985633) 构建；[JVM 报告](https://github.com/giturass/B-box/actions/runs/45519227015/artifacts/14979881241) 的实际 XML 为 25 个套件、160 个唯一用例，失败、错误和跳过均为 0。

四份 smoke 的实际 SDK、镜像、页大小及采集来源、UI/native 状态已核对。每份原生日志均有 117 个唯一用例严格完成一次 `1→0`，`current` 完整覆盖 1–117，结束为 `OK (117 tests)`，合计 468 次原生测试执行成功。每组 11 次服务创建失败均对应已通过的端口占用或 Wi-Fi 缺权限恢复负例，没有测试外的同类错误；四份界面服务错误日志均为空。

| 环境 | 实际页大小（字节） | 原生 / UI | 报告 |
| --- | --- | --- | --- |
| [API 24](https://github.com/giturass/B-box/actions/runs/45519227015/job/138889037235) | 4096（`/proc/self/smaps`） | 117 项通过 / 通过 | [14979578346](https://github.com/giturass/B-box/actions/runs/45519227015/artifacts/14979578346) |
| [API 31](https://github.com/giturass/B-box/actions/runs/45519227015/job/138889037341) | 4096（`getconf`） | 117 项通过 / 通过 | [14980515612](https://github.com/giturass/B-box/actions/runs/45519227015/artifacts/14980515612) |
| [API 36 / 4 KiB](https://github.com/giturass/B-box/actions/runs/45519227015/job/138889037386) | 4096（`getconf`） | 117 项通过 / 通过 | [14980880613](https://github.com/giturass/B-box/actions/runs/45519227015/artifacts/14980880613) |
| [API 36 / 16 KiB](https://github.com/giturass/B-box/actions/runs/45519227015/job/138889037286) | 16384（`getconf`） | 117 项通过 / 通过 | [14980585811](https://github.com/giturass/B-box/actions/runs/45519227015/artifacts/14980585811) |

同一源码的 [ARM64 签名 Release 运行](https://github.com/giturass/B-box/actions/runs/45531839417) 使用 `publish_release=false`，核心、Flutter 和应用三个作业全部通过；两份 AAR 均来自本次运行，实际检出的子模块 SHA 与上述指针一致。[应用作业](https://github.com/giturass/B-box/actions/runs/45531839417/job/138930217559) 使用既有签名密钥、保留 R8 构建，并通过最低 API 24、ARM64、安装身份/版本、启动入口、MITM assets 和 APK v2 签名校验，生成更新元数据；发布步骤跳过，签名密钥清理成功。该工作流不运行测试，测试结论来自上面的统一工作流。

已下载并静态核对 [APK 与更新元数据产物](https://github.com/giturass/B-box/actions/runs/45531839417/artifacts/14984189485)：ZIP SHA-256 与 GitHub artifact digest 一致，APK 只包含 `arm64-v8a` 原生库；元数据的安装身份 `io.ericlee.bfa`、应用版本 `1.0.1` / `749`、文件名 `B-box-1.0.1-arm64-v8a.apk` 均符合版本文件。APK 实际大小为 49,579,027 字节，SHA-256 为 `9cdde41a0fb381fb79717a18468eb356ae1de8499b97b46559db73195be64b51`，与元数据一致。三个 Release 产物的 `workflow_run.head_sha` 均为 `50d9af3`。

统一测试的八份产物的 `workflow_run.head_sha` 和四份 `results.json.sha` 均与上述源码一致。统一测试覆盖 Linux 回归和 x86_64 Android 模拟器，不代表 ARM64 实机、真实网络切换、Root CA 模块安装/重启、第三方应用 MITM 或性能容量已验收。本机只执行源码约束、来源哈希、差异、文档链接及产物静态检查；后续验证记录提交仅更新文档，功能及测试源码保持与 `50d9af3` 一致，下列记录仅适用于各自列出的此前源码 SHA。

2026-11-25 HTTP/3、raw TCP 和 WebSocket 的功能/测试源码 `91817739955a803e8bd1b1fcd319c51a143bc4a5` 已通过 [统一工作流](https://github.com/giturass/B-box/actions/runs/45485042264) 的全部 8 个作业：核心 Go、Root CA、Flutter、Android 及四组模拟器 smoke。[核心作业](https://github.com/giturass/B-box/actions/runs/45485042264/job/138768120786) 使用固定核心 `824dbcfb4dd0a95921840b1737b950cde590241e` 和 Go 1.26.10，实际执行 15 条 Go 测试命令，其中 11 条启用 race，全部使用 `-count=1`；17 次包测试执行全部通过，没有失败、跳过或数据竞争报告。四组抓取与路由结果按顶层用例统计如下，子测试不重复计入顶层数量。

| 核心测试组 | 顶层用例通过 | 实际覆盖 |
| --- | --- | --- |
| httpdebug，无 QUIC | 220 | HTTP/TCP/WebSocket、消息脚本、压缩、注入、存储及生命周期 race |
| route，无 QUIC | 6 | 选定路由、预读回放、缓存所有权与关闭、流量计数及 TCP 半关闭 |
| httpdebug，`with_quic` | 227 | 上述抓取回归及真实 HTTP/3 QUIC v1/v2、TLS/SNI/ALPN、改写/脚本/HAR、多流、取消与离线 Mock |
| route，`with_quic` | 6 | 上述 TCP 回归及真实 HTTP/3 原 UDP 路由、连接关联、停服排空、SSE 源站取消与阻塞写入回收 |

两个 route 构建均实际通过预读未完成时停服的 16 次循环、capture/bypass 的预读计数与半关闭，以及客户端 EOF 后仍收到服务器最终响应的子测试。QUIC 构建还实际通过等待物理 UDP 写入结束后取消原路由、写入 deadline 被拒绝时的关闭看门狗和待拨号迟到 socket 回收；协议及脚本合同由 [核心说明](libbox.md#httphttps-请求调试) 维护。[Root CA 作业](https://github.com/giturass/B-box/actions/runs/45485042264/job/138768120590) 的 15 项发布工具、6 项 mount/boot 测试及 ShellCheck 通过。Flutter 分析、交互/布局、ARM64 Debug/Release Flutter AAR 和十九张截图的结果由 [界面验证记录](flclash.md#当前验证记录) 维护。

[Android 作业](https://github.com/giturass/B-box/actions/runs/45485042264/job/138768120744) 完成 x86_64 libbox、Flutter Debug AAR、other/play Kotlin、AIDL 及 [模拟器应用/测试 APK](https://github.com/giturass/B-box/actions/runs/45485042264/artifacts/14964422766) 构建。[JVM 报告](https://github.com/giturass/B-box/actions/runs/45485042264/artifacts/14964338012) 的实际 XML 为 25 个套件、160 个唯一用例，失败、错误和跳过均为 0；`CaptureInjectTasksTest` 的七项任务/定向取消回归全部执行，它们使用原生任务替身。

四份 smoke 的实际 SDK、镜像、页大小及采集来源、UI/native 状态已逐项核对。各原生日志均有 117 个唯一用例严格完成一次 `1→0`，`current` 完整覆盖 1–117，结束为 `OK (117 tests)`；失败、错误及跳过均为 0，合计 468 次原生测试执行成功。新增 `streamScriptsHttp3AndRawTcpRoundTripThroughTheActualAndroidBindings` 验证真实 Android 绑定的配置/schema/记录设置回读；既有 `routedMITMUsesKeystoreAndTheOriginalOutbound` 内的新注入任务 factory 检查覆盖不存在的合法流 ID、重复使用、非法 Base64 和关闭后取消。

| 环境 | 实际页大小（字节） | 原生 / UI | 报告 |
| --- | --- | --- | --- |
| [API 24](https://github.com/giturass/B-box/actions/runs/45485042264/job/138773896461) | 4096（`/proc/self/smaps`） | 117 项通过 / 通过 | [14965270632](https://github.com/giturass/B-box/actions/runs/45485042264/artifacts/14965270632) |
| [API 31](https://github.com/giturass/B-box/actions/runs/45485042264/job/138773896325) | 4096（`getconf`） | 117 项通过 / 通过 | [14965620587](https://github.com/giturass/B-box/actions/runs/45485042264/artifacts/14965620587) |
| [API 36 / 4 KiB](https://github.com/giturass/B-box/actions/runs/45485042264/job/138773896285) | 4096（`getconf`） | 117 项通过 / 通过 | [14965825968](https://github.com/giturass/B-box/actions/runs/45485042264/artifacts/14965825968) |
| [API 36 / 16 KiB](https://github.com/giturass/B-box/actions/runs/45485042264/job/138773896265) | 16384（`getconf`） | 117 项通过 / 通过 | [14963704308](https://github.com/giturass/B-box/actions/runs/45485042264/artifacts/14963704308) |

本轮八份 APK、AAR、JVM、截图及 smoke 产物的 `workflow_run.head_sha`、四份 `results.json.sha` 均与上述功能/测试提交一致。设备均为临时 x86_64 模拟器，16 KiB 组的实际镜像为 `system-images;android-36;google_apis_ps16k;x86_64`。新 Android smoke 验证配置和 JNI 任务绑定，未执行真实 Android HTTP/3/WebSocket 网络抓包或消息注入；协议处理由核心真实客户端/服务器及路由 race 回归覆盖，界面交互使用桥接替身。ARM64 实机、第三方应用 CA 信任及证书固定校验的行为仍未验收。

本机仅执行差异、Go 格式、源码/来源约束和文档链接/标题静态检查，并读取本轮 Actions 日志、元数据、报告及截图；未在本机编译或运行动态测试，也未触发签名 Release 或发布。后续验证记录提交仅更新文档，功能及测试源码保持与本轮 `9181773` 一致；下列记录只适用于各自列出的此前源码 SHA。

2026-11-23 请求/响应详情原位正文及自动格式识别的功能/测试源码 `267d692eae2c4f81755146fcf227ba91ed6a15b9` 已通过 [统一工作流](https://github.com/giturass/B-box/actions/runs/45174354097) 的全部 8 个作业：核心 Go、Root CA、Flutter、Android 及四组模拟器 smoke。[核心作业](https://github.com/giturass/B-box/actions/runs/45174354097/job/137691694719) 实际执行 13 条 Go 测试命令，其中 8 条启用 race，全部使用 `-count=1`；15 条包测试结果均为 `ok`，没有零测试或 race 错误，包含正文真实绑定及生命周期、全量 httpdebug race 和后续路由回归。[Root CA 作业](https://github.com/giturass/B-box/actions/runs/45174354097/job/137691694816) 的 15 项发布工具、6 项 mount/boot 测试及 ShellCheck 通过。Flutter 分析、交互/布局、ARM64 AAR 和原位正文截图的结果由 [界面验证记录](flclash.md#当前验证记录) 维护。

[Android 作业](https://github.com/giturass/B-box/actions/runs/45174354097/job/137691694097) 完成本轮 x86_64 libbox、Flutter Debug AAR、other/play Kotlin、AIDL 及 [模拟器应用/测试 APK](https://github.com/giturass/B-box/actions/runs/45174354097/artifacts/14819915212)。实际 Gradle 日志确认 JVM 测试、`play` 编译及应用/测试 APK 构建成功。[JVM 报告](https://github.com/giturass/B-box/actions/runs/45174354097/artifacts/14819745333) 为 24 个套件、153 项测试，失败、错误及跳过均为 0；`CaptureBodyReadersTest` 为 8/8。

四份 smoke 结果的源码 SHA、实际 SDK、镜像、页大小及采集来源、UI/native 状态已逐项核对。各原生日志均有 116 个用例开始并成功完成，每项仅一次 `1→0`，`current` 完整覆盖 1–116，结束为 `OK (116 tests)`，失败、错误及跳过均为 0；合计 464 次原生测试执行全部通过。本轮 APK、JVM 及四组 smoke 产物的 `workflow_run.head_sha`、四份 `results.json.sha` 均与上述功能/测试提交一致。

| 环境 | 实际页大小（字节） | 原生 / UI | 报告 |
| --- | --- | --- | --- |
| [API 24](https://github.com/giturass/B-box/actions/runs/45174354097/job/137696161608) | 4096（`/proc/self/smaps`） | 116 项通过 / 通过 | [14820401253](https://github.com/giturass/B-box/actions/runs/45174354097/artifacts/14820401253) |
| [API 31](https://github.com/giturass/B-box/actions/runs/45174354097/job/137696161681) | 4096（`getconf`） | 116 项通过 / 通过 | [14819577901](https://github.com/giturass/B-box/actions/runs/45174354097/artifacts/14819577901) |
| [API 36 / 4 KiB](https://github.com/giturass/B-box/actions/runs/45174354097/job/137696161771) | 4096（`getconf`） | 116 项通过 / 通过 | [14819657274](https://github.com/giturass/B-box/actions/runs/45174354097/artifacts/14819657274) |
| [API 36 / 16 KiB](https://github.com/giturass/B-box/actions/runs/45174354097/job/137696161678) | 16384（`getconf`） | 116 项通过 / 通过 | [14819288161](https://github.com/giturass/B-box/actions/runs/45174354097/artifacts/14819288161) |

本轮均为临时 x86_64 模拟器，16 KiB 组的实际镜像为 `system-images;android-36;google_apis_ps16k;x86_64`。既有 smoke 没有直接调用 `capture.body.view` / `capture.body.view.page` 完整正文接口；完整正文和分页仍由 Go 真实 HTTP/绑定回归及 Flutter 桥接替身测试覆盖，Android 构建及常规 smoke 不代表 ARM64 实机完整正文或视觉已验收。本机仅执行差异、源码/来源约束和文档静态检查，并读取本轮 Actions 日志及报告；未执行本机动态测试、签名 Release 或发布。后续验证记录提交仅补充文档，功能及测试源码保持与本轮 Actions 一致；下列记录只适用于各自列出的此前源码 SHA。

2026-11-23 大正文完整解读、图片文件读取、字符集分页、活动尾页刷新、本地错误响应录制及脚本拨号退出等待的功能/测试源码 `60c56dc182e1a655928aec6c7d3934a1eff34462` 已通过 [统一工作流](https://github.com/giturass/B-box/actions/runs/45141151663) 的全部 8 个作业：核心 Go、Root CA、Flutter、Android 及四组模拟器 smoke。[核心作业](https://github.com/giturass/B-box/actions/runs/45141151663/job/137579236546) 实际执行 13 条 Go 命令，其中 8 条启用 race，全部使用 `-count=1` 并成功；包含正文真实绑定及生命周期、全量 httpdebug race、脚本取消后路由与迟到连接清理等待，以及后续 `TestBboxHTTPDebug` 路由命令。[Root CA 作业](https://github.com/giturass/B-box/actions/runs/45141151663/job/137579236429) 的 15 项发布元数据、6 项 mount/boot 测试及 ShellCheck 通过。Flutter 分析、880 项交互/布局测试、ARM64 AAR 和九张正文截图的审阅由 [界面验证记录](flclash.md#当前验证记录) 维护。

[Android 作业](https://github.com/giturass/B-box/actions/runs/45141151663/job/137579236609) 完成本轮 x86_64 libbox、Flutter Debug AAR、Other/Play Kotlin、AIDL 及 [模拟器应用/测试 APK](https://github.com/giturass/B-box/actions/runs/45141151663/artifacts/14802537019)。[JVM 报告](https://github.com/giturass/B-box/actions/runs/45141151663/artifacts/14802511858) 实际为 24 个套件、153 项测试，失败、错误及跳过均为 0；`CaptureBodyReadersTest` 为 8/8，覆盖取消排序、排队/并发、读取器复用、关闭和文件清理。

四份 smoke 结果的源码 SHA、实际 SDK、页大小、镜像及 UI/native 状态已逐项核对。各原生日志均有 116 个用例开始并成功完成，`current` 完整覆盖 1–116，结束为 `OK (116 tests)`，失败、错误及跳过均为 0；合计 464 次原生测试执行全部通过。API 36 / 16 KiB 使用实际 `android-36;google_apis_ps16k;x86_64` 镜像。本轮 APK、JVM 及四组 smoke 产物的 `workflow_run.head_sha`、四份 `results.json.sha` 均与上述功能/测试提交一致。

| 环境 | 实际页大小（字节） | 原生 / UI | 报告 |
| --- | --- | --- | --- |
| [API 24](https://github.com/giturass/B-box/actions/runs/45141151663/job/137582483102) | 4096（`/proc/self/smaps`） | 116 项通过 / 通过 | [14802866942](https://github.com/giturass/B-box/actions/runs/45141151663/artifacts/14802866942) |
| [API 31](https://github.com/giturass/B-box/actions/runs/45141151663/job/137582482923) | 4096（`getconf`） | 116 项通过 / 通过 | [14802199553](https://github.com/giturass/B-box/actions/runs/45141151663/artifacts/14802199553) |
| [API 36 / 4 KiB](https://github.com/giturass/B-box/actions/runs/45141151663/job/137582482752) | 4096（`getconf`） | 116 项通过 / 通过 | [14803560873](https://github.com/giturass/B-box/actions/runs/45141151663/artifacts/14803560873) |
| [API 36 / 16 KiB](https://github.com/giturass/B-box/actions/runs/45141151663/job/137582482771) | 16384（`getconf`） | 116 项通过 / 通过 | [14802619113](https://github.com/giturass/B-box/actions/runs/45141151663/artifacts/14802619113) |

本轮模拟器均为 x86_64；既有 smoke 没有直接调用新增 `capture.body.view` / `capture.body.view.page` 完整正文接口。完整正文、字符集、派生分页和图片由 Go 真实 HTTP/绑定回归及 Flutter 桥接替身测试验证，Android 已核对生成绑定及实际 Kotlin 编译，不能据此声明 ARM64 实机完整正文或视觉已验收。本机仅执行差异、源码/来源约束、Go 格式和文档本地链接检查，并读取本轮 Actions 日志及产物；未执行本机动态测试、签名 Release 或发布。后续验证记录提交只修改文档，功能及测试源码与本轮 Actions 一致；以下既有记录只适用于各自列出的此前源码 SHA。

2026-11-23 正文查看增强及脚本关闭取消修正的功能/测试源码 `14639a98899f14e4e4613311558e0c66ff004efa` 已通过 [统一工作流](https://github.com/giturass/B-box/actions/runs/45059030530) 的全部 8 个作业：核心 Go、Root CA、Flutter、Android 及四组模拟器 smoke。[核心作业](https://github.com/giturass/B-box/actions/runs/45059030530/job/137320599630) 实际执行 13 条 Go 测试命令，其中 8 条启用 race，全部使用 `-count=1` 并成功；[Root CA 作业](https://github.com/giturass/B-box/actions/runs/45059030530/job/137320599588) 的 15 项发布元数据、6 项 mount/boot 测试及 shellcheck 通过。Flutter 分析、交互/布局、ARM64 AAR 和本次正文截图审阅由 [界面验证记录](flclash.md#当前验证记录) 维护。

[Android 作业](https://github.com/giturass/B-box/actions/runs/45059030530/job/137320599291) 完成本次 x86_64 libbox、Flutter Debug AAR、other/play Kotlin、AIDL 及 [模拟器应用/测试 APK](https://github.com/giturass/B-box/actions/runs/45059030530/artifacts/14768578962)。[JVM 报告](https://github.com/giturass/B-box/actions/runs/45059030530/artifacts/14769026874) 实际为 23 个套件、145 项测试，失败、错误及跳过均为 0；`BoxScriptsTest` 为 10/10，包含两个取消 gate 回归，分别核对已附着及宿主关闭期间才附着的任务先取消协程再关闭原生任务，防止释放结果抢先成为成功。

逐份核对四组 smoke 的源码 SHA、实际 SDK、页大小、镜像及 UI/native 成功状态；原生日志各有 116 个不同用例开始并成功完成，结束为 `OK (116 tests)`，失败或跳过均为 0。API 36 / 16 KiB 实际使用 `android-36;google_apis_ps16k;x86_64` 镜像。

| 环境 | 实际页大小（字节） | 原生 / UI | 报告 |
| --- | --- | --- | --- |
| [API 24](https://github.com/giturass/B-box/actions/runs/45059030530/job/137322878080) | 4096（`/proc/self/smaps`） | 116 项通过 / 通过 | [14768948111](https://github.com/giturass/B-box/actions/runs/45059030530/artifacts/14768948111) |
| [API 31](https://github.com/giturass/B-box/actions/runs/45059030530/job/137322878104) | 4096（`getconf`） | 116 项通过 / 通过 | [14768429011](https://github.com/giturass/B-box/actions/runs/45059030530/artifacts/14768429011) |
| [API 36 / 4 KiB](https://github.com/giturass/B-box/actions/runs/45059030530/job/137322878109) | 4096（`getconf`） | 116 项通过 / 通过 | [14769048872](https://github.com/giturass/B-box/actions/runs/45059030530/artifacts/14769048872) |
| [API 36 / 16 KiB](https://github.com/giturass/B-box/actions/runs/45059030530/job/137322878088) | 16384（`getconf`） | 116 项通过 / 通过 | [14769615964](https://github.com/giturass/B-box/actions/runs/45059030530/artifacts/14769615964) |

本次 APK、AAR、JVM、截图及四组 smoke 产物的 `workflow_run.head_sha`、四份设备结果的源码 SHA 均与上述提交一致。全部设备为 x86_64 模拟器；正文界面的截图范围与未覆盖内容见 [界面验证记录](flclash.md#当前验证记录)，ARM64 实机行为及视觉未验收。本机仅执行差异空白、源码与来源约束、文档链接/标题检查，并读取本次 Actions 日志和产物；未触发签名 Release 或发布。后续验证记录提交仅补充文档，功能及测试源码保持与本次 Actions 一致；下列记录只适用于各自列出的此前源码 SHA。

2026-11-22 “忽略电池优化”授权行的功能及测试源码 `fa694fb01444a3f6309c353fadef054b4402306a` 已通过 [统一工作流](https://github.com/giturass/B-box/actions/runs/45013769449) 的全部 8 个作业：核心 Go、Root CA、Flutter、Android 及四组模拟器 smoke。[核心作业](https://github.com/giturass/B-box/actions/runs/45013769449/job/137181589383) 的既定协议、扩展和 race 回归全部成功；[Root CA 作业](https://github.com/giturass/B-box/actions/runs/45013769449/job/137181589448) 的 15 项发布元数据、6 项实际 mount/boot 测试及 shellcheck 通过。Flutter 分析、交互/布局、ARM64 AAR 与授权行的零差异像素比较由 [界面验证记录](flclash.md#当前验证记录)维护。

[Android 作业](https://github.com/giturass/B-box/actions/runs/45013769449/job/137181589439) 完成本次 x86_64 libbox、Flutter Debug AAR、other/play Kotlin、AIDL 及 [模拟器应用/测试 APK](https://github.com/giturass/B-box/actions/runs/45013769449/artifacts/14750614648)。[JVM 报告](https://github.com/giturass/B-box/actions/runs/45013769449/artifacts/14751322286) 实际为 23 个套件、143 项测试，失败、错误及跳过均为 0。逐份核对四组 `results.json` 的源码 SHA、设备实际页大小和 UI/native 成功状态；原生日志各为 `OK (116 tests)`，116 项均成功且无失败或跳过。

| 环境 | 实际页大小（字节） | 原生 / UI | 报告 |
| --- | --- | --- | --- |
| [API 24](https://github.com/giturass/B-box/actions/runs/45013769449/job/137183603434) | 4096（`smaps`） | 116 项通过 / 通过 | [14751520202](https://github.com/giturass/B-box/actions/runs/45013769449/artifacts/14751520202) |
| [API 31](https://github.com/giturass/B-box/actions/runs/45013769449/job/137183603439) | 4096（`getconf`） | 116 项通过 / 通过 | [14751214356](https://github.com/giturass/B-box/actions/runs/45013769449/artifacts/14751214356) |
| [API 36 / 4 KiB](https://github.com/giturass/B-box/actions/runs/45013769449/job/137183603467) | 4096（`getconf`） | 116 项通过 / 通过 | [14751398032](https://github.com/giturass/B-box/actions/runs/45013769449/artifacts/14751398032) |
| [API 36 / 16 KiB](https://github.com/giturass/B-box/actions/runs/45013769449/job/137183603386) | 16384（`getconf`） | 116 项通过 / 通过 | [14751298992](https://github.com/giturass/B-box/actions/runs/45013769449/artifacts/14751298992) |

本次 APK、AAR、JVM、截图及四组 smoke 产物的 `workflow_run.head_sha`、四份设备结果的源码 SHA 均与上述提交一致。本轮未独立验收实际系统电池授权页面、MIUI/HyperOS 或 ARM64 实机行为；界面交互与视觉的未覆盖范围见 [界面验证记录](flclash.md#当前验证记录)。原生适配边界见 [配置服务应用与备份](#配置服务应用与备份)。本机仅执行差异空白、源码与来源约束、文档链接/标题检查，并读取本次 Actions 日志和产物；未触发签名 Release 或发布。后续验证记录提交仅补充文档，下列记录只适用于各自列出的此前源码 SHA。

2026-11-22 事件与手动调试的功能源码 `390abf9eadcf795af84d2a6f5203cc3708fb0671` 已通过 [统一工作流](https://github.com/giturass/B-box/actions/runs/44999778401) 的全部 8 个作业：核心 Go、Root CA、Flutter、Android 及四组模拟器 smoke。[核心作业](https://github.com/giturass/B-box/actions/runs/44999778401/job/137138547300) 实际执行 13 条 Go 测试命令，其中 8 条启用 race，全部使用 `-count=1`；包含真实服务下探测/记录/脚本并行准入、重载/停服写锁拒绝及旧处理下标隔离。Flutter 分析、交互/布局、ARM64 AAR 和本次六张中文截图由 [界面验证记录](flclash.md#当前验证记录) 维护。

[Android 作业](https://github.com/giturass/B-box/actions/runs/44999778401/job/137138547285) 完成本次 x86_64 libbox、Flutter Debug AAR、other/play Kotlin、AIDL 及 [模拟器应用/测试 APK](https://github.com/giturass/B-box/actions/runs/44999778401/artifacts/14745383142)。[JVM 报告](https://github.com/giturass/B-box/actions/runs/44999778401/artifacts/14745637159) 实际为 23 个套件、143 项测试，失败、错误和跳过均为 0；新增 `BoxScriptsTest` 为 8/8。

逐份核对四组 `results.json` 的源码 SHA、设备实际页大小及 UI/native 成功状态；原生日志各有 116 个不同用例开始并成功完成，仅状态 `1→0`，末尾为 `OK (116 tests)`，无失败或跳过。新增两项 `ScriptConfigBindingTest` 及 `scriptLifecycleEventsAndManualDebugUseTheCurrentAndroidCore` 均逐项执行成功，覆盖真实校验/格式化绑定、核心启动和同 JSON 重载事件、手动 Cron/event/generic、取消等待，以及修订/会话/处理代次复核。

| 环境 | 实际页大小（字节） | 原生 / UI | 报告 |
| --- | --- | --- | --- |
| [API 24](https://github.com/giturass/B-box/actions/runs/44999778401/job/137140443069) | 4096（`smaps`） | 116 项通过 / 通过 | [14745423660](https://github.com/giturass/B-box/actions/runs/44999778401/artifacts/14745423660) |
| [API 31](https://github.com/giturass/B-box/actions/runs/44999778401/job/137140442924) | 4096（`getconf`） | 116 项通过 / 通过 | [14746170748](https://github.com/giturass/B-box/actions/runs/44999778401/artifacts/14746170748) |
| [API 36 / 4 KiB](https://github.com/giturass/B-box/actions/runs/44999778401/job/137140442892) | 4096（`getconf`） | 116 项通过 / 通过 | [14746240668](https://github.com/giturass/B-box/actions/runs/44999778401/artifacts/14746240668) |
| [API 36 / 16 KiB](https://github.com/giturass/B-box/actions/runs/44999778401/job/137140442951) | 16384（`getconf`） | 116 项通过 / 通过 | [14745733001](https://github.com/giturass/B-box/actions/runs/44999778401/artifacts/14745733001) |

本次 APK、AAR、JVM、截图及四组 smoke 产物的 `workflow_run.head_sha` 均与上述源码一致。网络事件发布时序及旧回调隔离由核心 Go/race 回归检查，模拟器未主动切换物理网络；真实 Wi-Fi/蜂窝切换和 ARM64 实机行为/视觉未验收。本机仅执行差异空白、源码约束、Go 格式、JSON 和文档链接/标题检查，并读取 Actions 日志、报告与截图；未触发签名 Release 或发布。后续验证记录提交仅补充文档，下列记录只适用于其中明确列出的此前源码 SHA。

2026-11-22 声明式复合匹配及 smoke 长等待移除后的源码 `baa5acd1bebe58b71f0f651dc4ceeb5ab0a662ac` 已通过 [统一工作流](https://github.com/giturass/B-box/actions/runs/44987095303) 的全部 8 个作业：[核心 Go](https://github.com/giturass/B-box/actions/runs/44987095303/job/137099941545)、Root CA、Flutter、Android 和四组模拟器 smoke。核心的配置/格式化/schema 与 HTTP 改写 race 回归成功；Flutter 分析、交互/布局及 ARM64 AAR 结果由 [界面验证记录](flclash.md#当前验证记录) 维护。[Android 作业](https://github.com/giturass/B-box/actions/runs/44987095303/job/137099941203) 完成本次 libbox、Flutter Debug AAR、other/play Kotlin、AIDL 及模拟器应用/测试 APK；[JVM 报告](https://github.com/giturass/B-box/actions/runs/44987095303/artifacts/14739924613) 为 22 个套件、135 项测试，失败、错误和跳过均为 0。

四组 `results.json` 的源码 SHA、实际页大小及 UI/native 通过状态已核对；原生日志各记录 `OK (113 tests)`，113 次开始和完成状态均成功且无跳过。新增 `HTTPCompoundMatchConfigTest` 三项及 `profileHTTPRewritingUsesKeystoreRoutingAndReloadRecovery` 均逐项确认实际执行。每组三次后台记录均为 `requestedBackgroundSeconds=2`，只含短后台和返回阶段，UI/native PID 保持，运行时 VPN 前台服务检查通过。

| 环境 | 实际页大小（字节） | 原生 / UI | 实测短后台（秒） | 报告 |
| --- | --- | --- | --- | --- |
| [API 24](https://github.com/giturass/B-box/actions/runs/44987095303/job/137101655521) | 4096（`smaps`） | 113 项通过 / 通过 | 2.332～2.449 | [14740841100](https://github.com/giturass/B-box/actions/runs/44987095303/artifacts/14740841100) |
| [API 31](https://github.com/giturass/B-box/actions/runs/44987095303/job/137101655555) | 4096（`getconf`） | 113 项通过 / 通过 | 2.054～2.120 | [14740692677](https://github.com/giturass/B-box/actions/runs/44987095303/artifacts/14740692677) |
| [API 36 / 4 KiB](https://github.com/giturass/B-box/actions/runs/44987095303/job/137101655520) | 4096（`getconf`） | 113 项通过 / 通过 | 2.052～2.133 | [14740747504](https://github.com/giturass/B-box/actions/runs/44987095303/artifacts/14740747504) |
| [API 36 / 16 KiB](https://github.com/giturass/B-box/actions/runs/44987095303/job/137101655566) | 16384（`getconf`） | 113 项通过 / 通过 | 2.051～2.138 | [14741055541](https://github.com/giturass/B-box/actions/runs/44987095303/artifacts/14741055541) |

本次 APK、AAR、JVM 和四组 smoke 产物的 `workflow_run.head_sha` 均与上述源码一致。本机仅执行差异空白、源码约束、Go 格式、Python 语法、JSON 示例及文档链接/标题检查，并读取 Actions 日志和报告；ARM64 实机及自然 5 分钟回收未在本轮验收。后续验证记录提交仅补充文档。

2026-11-22 声明式复合匹配的功能源码 `f032d5e317b09e61c018f5bd6e24824b90dc92e9` 已通过 [统一工作流](https://github.com/giturass/B-box/actions/runs/44985360572) 的核心 Go（含 HTTP 改写 race）、Root CA、Flutter 和 Android 编译/JVM 作业。Flutter 的 721 项交互/布局测试与 ARM64 Debug/Release AAR 成功；[JVM 报告](https://github.com/giturass/B-box/actions/runs/44985360572/artifacts/14739374815) 为 22 个套件、135 项测试，失败、错误及跳过均为 0。新增三项复合匹配仪器测试和扩展的 HTTP/HTTPS 流均已编译，但四组 smoke 在实际原生执行结果取得前按用户要求取消，整套运行结论为 `cancelled`，不能作为模拟器通过记录。

日常 smoke 已移除三次真实 5 分钟闲置及额外系统调度等待，保留未完成导入、运行和停服时的 2 秒短后台往返，以及 VPN 进程和前台服务检查。下列回收秒数和完整闲置结论对应其明确列出的此前源码 SHA。

2026-11-22 系统任务回收与 smoke 调度调整的源码 `f6eabe313b75ef56f670e7f7a6944240ebb21f95` 已通过 [统一工作流](https://github.com/giturass/B-box/actions/runs/44973945451) 的全部 8 个作业：核心 Go、Root CA、Flutter、Android 及四组模拟器 smoke。[Flutter 作业](https://github.com/giturass/B-box/actions/runs/44973945451/job/137059541877) 的 719 项测试通过，分析为 97 项 info、0 warning/error，ARM64 Debug/Release AAR 构建成功；[Android 作业](https://github.com/giturass/B-box/actions/runs/44973945451/job/137059541742) 完成匹配核心、Flutter Debug AAR、other/play Kotlin 与 AIDL 编译及模拟器应用/测试 APK。[JVM 报告](https://github.com/giturass/B-box/actions/runs/44973945451/artifacts/14734634470) 为 22 个套件、135 项测试，包含 12 项系统任务触发回归，失败、错误及跳过均为 0。

四组 `results.json` 的源码 SHA、实际页大小及 UI/native 通过状态已核对；原生日志各记录 `OK (110 tests)`，逐项结束状态均为成功且无跳过。下表为进程时间线采样得到的 UI 回收秒数，均满足至少 300 秒闲置并在 600 秒观察窗口内完成。

| 环境 | 实际页大小 | 未完成导入（秒） | VPN 运行（秒） | 停服（秒） |
| --- | --- | --- | --- | --- |
| [API 24](https://github.com/giturass/B-box/actions/runs/44973945451/job/137061454527) | 4096 | 382.606 | 318.393 | 308.487 |
| [API 31](https://github.com/giturass/B-box/actions/runs/44973945451/job/137061454514) | 4096 | 320.351 | 378.849 | 301.016 |
| [API 36 / 4 KiB](https://github.com/giturass/B-box/actions/runs/44973945451/job/137061454529) | 4096 | 309.774 | 390.339 | 392.110 |
| [API 36 / 16 KiB](https://github.com/giturass/B-box/actions/runs/44973945451/job/137061454535) | 16384 | 341.164 | 435.033 | 338.953 |

12 次回收均记录对应旧 UI PID 的 `UI idle deadline reached` 及 UI 自身发送 `SIG: 9`，API 30+ 的系统记录均为 `SIGNALED`；API 36 两组的 6 次回收还逐项观察到 UI 冻结、任务绑定后解冻，以及 JobScheduler 的 `app called jobFinished` 完成记录。重新打开产生新 UI PID，未完成导入恢复和保存后不再重放通过。四组运行 VPN 时默认 PID 与前台服务均持续保持。16 KiB 在未运行 VPN 的导入阶段仍出现默认缓存进程 `4033` 于约 108 秒被系统以 `LOW_MEMORY` 回收，约 3 秒后自动重建为 `6231`，UI 与待完成导入恢复成功；该次默认进程不是由 UI 退出路径结束，不能记录为所有后台场景均保持默认 PID，也不代表低内存压力行为已全面验收。该组 job 日志确认模拟器 RAM 为 `6144M`，主机总内存为 15 GiB。

本次 APK、AAR、JVM 和四组 smoke 产物的 `workflow_run.head_sha` 均与上述源码一致。本机仅执行 `git diff --check`、`python3 tools/verify_newui.py`、Python/Manifest 语法及文档链接/标题检查，并读取 Actions 日志和产物；ARM64 实机、Doze 与任务配额延迟未验收。后续验证记录提交仅补充文档；下列结果对应各自列出的此前源码 SHA。

2026-11-22 后台闲置 5 分钟调整的源码 `4828522fdffaa1cf15a2fe6c58bcaee72c9d4604` 在 [统一工作流](https://github.com/giturass/B-box/actions/runs/44964909521) 通过核心、Root CA、Flutter、Android JVM/编译及 API 24/31 smoke；API 36 的 4 KiB/16 KiB UI 检查均在未完成导入场景失败。两组日志确认 Android 同时冻结 UI 和默认进程，进程内协程到 330 秒仍无法执行退出；两组原生回归均为 `OK (110 tests)`。

系统 JobService 修复源码 `4c7d88e304e245361955cc89fe38bfa5521a34bb` 的 [统一工作流](https://github.com/giturass/B-box/actions/runs/44969760043) 通过核心、Root CA、Flutter 与 Android JVM/编译；135 项 JVM（含 12 项任务触发回归）及四组各 110 项原生测试通过。API 24/31/36 的 4 KiB 导入场景分别在约 310/321/317 秒完成 UI 回收及恢复，API 36 日志确认系统任务解冻 UI 和默认进程。随后三组运行 VPN 的 UI 检查在 330 秒超时，诊断显示已到期的系统任务等待批处理闹钟；16 KiB 的 UI 和默认进程在约 60 秒因 `LOW_MEMORY` 被系统杀掉。该次整套结果为失败；后续调度等待和模拟器内存调整的验证见本节最新记录。

2026-11-22 UI 进程拆分的功能源码 `b9a6edd109ea955c82f3fa822da87fa2c676db0f` 已通过 [统一工作流](https://github.com/giturass/B-box/actions/runs/44937203265) 的全部 8 个作业：核心 Go、Root CA、Flutter 分析/交互/布局与 ARM64 AAR、Android JVM/编译，以及四组模拟器 UI/native 回归。[Flutter 作业](https://github.com/giturass/B-box/actions/runs/44937203265/job/136946338170) 记录 719 项测试全部通过，分析为 97 项 info、0 warning/error，ARM64 Debug/Release AAR 均构建成功；[Android 作业](https://github.com/giturass/B-box/actions/runs/44937203265/job/136946338177) 完成匹配核心与 Flutter Debug AAR、应用和测试 APK、other/play Kotlin 及 AIDL 编译，21 个 JVM 套件的 121 项测试全部通过，失败、错误和跳过均为 0。

[API 24](https://github.com/giturass/B-box/actions/runs/44937203265/job/136948501797)、[API 31](https://github.com/giturass/B-box/actions/runs/44937203265/job/136948501738)、[API 36 / 4 KiB](https://github.com/giturass/B-box/actions/runs/44937203265/job/136948501710) 和 [API 36 / 16 KiB](https://github.com/giturass/B-box/actions/runs/44937203265/job/136948501773) 各记录 `OK (110 tests)`，逐项核对均成功且无跳过，实际页大小为 4096/4096/4096/16384。四组共 12 次后台检查确认 UI PID 消失、重新打开产生新 UI PID，默认进程 PID 持续保留；运行场景的 VPN 服务均保持 `isForeground=true`，未完成导入恢复和完成确认通过。退出/权限、Intent、终端 Binder/PFD、背压/查询回复及日志级别重载的新增或适配用例均实际执行成功。

APK、AAR、JVM 报告和四组 smoke 产物的 `workflow_run.head_sha` 及设备结果源码 SHA 均已核对为上述功能提交。本机仅执行源码约束、Python/Manifest 语法、差异空白及文档链接检查，并读取 Actions 日志和产物；本轮未执行本机编译或设备测试，ARM64 实机、真实 SSH/Tailscale 连接及其他系统授权交互未逐项验收，未触发签名 Release 或发布。后续验证记录提交仅补充文档；下列记录对应各自列出的此前源码 SHA。

2026-11-21 普通本地模板修复的功能源码 `3798fa0b8334fd9402a032767c955e77db0fd79b` 已通过 [统一工作流](https://github.com/giturass/B-box/actions/runs/44826839888) 的全部 8 个作业：核心 Go、Root CA、Flutter 分析/交互/布局及 ARM64 AAR、Android JVM/编译，以及四组模拟器 UI/native 回归。Android 作业构建本次 x86_64 libbox、Flutter Debug AAR、应用和测试 APK，并编译 `play` Kotlin。

[API 24](https://github.com/giturass/B-box/actions/runs/44826839888/job/136605855091)、[API 31](https://github.com/giturass/B-box/actions/runs/44826839888/job/136605856420)、[API 36 / 4 KiB](https://github.com/giturass/B-box/actions/runs/44826839888/job/136605855387) 及 [API 36 / 16 KiB](https://github.com/giturass/B-box/actions/runs/44826839888/job/136605855118) 的原生日志各记录 `OK (77 tests)`。逐份日志确认本次新增的新建模板两种导入顺序、Remote/自定义根字段边界和原始 JSON 保存三项用例均实际执行一次并成功；覆盖停服时的真实新建、节点和回环订阅绑定、来源归属、完整保存及重复保存。本机仅执行 `python3 tools/verify_newui.py`、`git diff --check` 和文档本地链接/标题片段检查；新增代理的外网连通性及 ARM64 实机行为未验收，本次未触发签名 Release 或发布。后续验证记录提交仅补充文档；下列 Prism UI 验证对应其中明确列出的此前源码 SHA。

此前 Prism UI 0.1.3 同步在 `6df59c595fe0ff86ca4c96c884a14070b61620f9` 基础上完成，组件比较 SHA、来源清单、SDK 要求及交互覆盖由 [界面说明](flclash.md#参考版本与来源清单) 维护。Android 上游、核心、应用版本和安装身份保持原基线。

此前功能源码 `5931339c26bd4e4791b9fec3a68d4713f6780032` 的 [统一工作流](https://github.com/giturass/B-box/actions/runs/44692039380) 已完成，8 个作业全部通过：核心 Go 回归、Root CA、Flutter、Android 与四组 smoke。Flutter 分析、交互/布局测试、ARM64 AAR 及实际截图审阅由 [界面验证记录](flclash.md#当前验证记录) 维护。

[Android 作业](https://github.com/giturass/B-box/actions/runs/44692039380/job/136139916873) 完成 x86_64 核心、Flutter Debug AAR、`play` Kotlin 编译及模拟器应用/测试 APK 构建。[JVM 报告](https://github.com/giturass/B-box/actions/runs/44692039380/artifacts/14608814348) 实际包含 18 个 suite、100 项测试，失败、错误及跳过均为 0。下列 smoke 均使用该次 APK；四组 `results.json.sha` 与上述源码一致，UI/native 检查均为 passed，`native-tests.txt` 各记录 `OK (74 tests)`。

| x86_64 模拟器 | 实际页大小（字节） | 页大小读取来源 | 原生 / UI | 该次报告产物 |
| --- | --- | --- | --- | --- |
| [API 24 / Android 7.0](https://github.com/giturass/B-box/actions/runs/44692039380/job/136142750584) | 4096 | `/proc/self/smaps` | 74 项通过 / 通过 | [14610010882](https://github.com/giturass/B-box/actions/runs/44692039380/artifacts/14610010882) |
| [API 31 / Android 12](https://github.com/giturass/B-box/actions/runs/44692039380/job/136142750637) | 4096 | `getconf` | 74 项通过 / 通过 | [14610350884](https://github.com/giturass/B-box/actions/runs/44692039380/artifacts/14610350884) |
| [API 36 / Android 16](https://github.com/giturass/B-box/actions/runs/44692039380/job/136142750583) | 4096 | `getconf` | 74 项通过 / 通过 | [14610196981](https://github.com/giturass/B-box/actions/runs/44692039380/artifacts/14610196981) |
| [API 36 / Android 16 / ps16k](https://github.com/giturass/B-box/actions/runs/44692039380/job/136142750538) | 16384 | `getconf` | 74 项通过 / 通过 | [14610186221](https://github.com/giturass/B-box/actions/runs/44692039380/artifacts/14610186221) |

该次本机仅执行来源哈希、源码约束、`git diff --check` 及文档本地链接/标题片段检查；后续验证记录提交仅补充文档，功能源码与该次 Actions 一致。该次未触发签名 ARM64 Release 或发布；真实 GitHub 更新下载、跨版本覆盖安装及 ARM64 实机视觉未验收，旧 Release 产物不作为当前源码的通过依据。

### 历史验证记录

下表索引此前在 Actions 上记录过的运行，只用于查询，不是当前源码的通过声明。逐次的检查项、产物链接、失败原因和未覆盖范围保留在 Git 历史，可用 `git show 5017c42c890fa3cdaebd5edfa7323c7473107005:app.md` 查看整理前的完整记录。未注明时 smoke 为该行所列环境的 UI smoke 加原生测试；Flutter 数量见 [flclash.md](flclash.md#历史验证记录)。

| 日期 | 主题 | 验证源码 | Actions | 范围与备注 |
| --- | --- | --- | --- | --- |
| 2026-11-23 | 大正文完整读取首次回归 | `174fa0dfdec9f1bc35bcc46a61dddada9b7531c0` | [45133726683](https://github.com/giturass/B-box/actions/runs/45133726683) | 正文绑定及 lifecycle race、Android/JVM 通过；HTTP/1 关闭连接与 421 响应录制的旧断言不符，Flutter 恢复测试存在非法生命周期过渡；后续推送取消未完成 smoke，整套 cancelled，界面结果见 [UI 历史](flclash.md#历史验证记录) |
| 2026-11-23 | 大正文恢复与脚本等待定位 | `9a812b7896fc33e071dccdd73a3f5165336389e3` | [45136164614](https://github.com/giturass/B-box/actions/runs/45136164614) | Android/JVM 及四组 smoke 通过；全量 httpdebug race 发现脚本 HTTP 在取消路由退出前结束，Flutter 恢复用例仍失败，整套 failure；后续修复实际拨号等待并定位测试异步断言冲突 |
| 2026-11-23 | 脚本拨号退出与正文恢复诊断 | `4056b906b9518c665a7039cc626ed4bff860c070` | [45139786594](https://github.com/giturass/B-box/actions/runs/45139786594) | 核心全部通过，包含全量 httpdebug race 和后续 route；Flutter 诊断确认恢复请求正确，但桥接替身的异步 expect 与 pumpAndSettle 冲突，AAR 跳过；后续推送取消未完成 smoke，整套 cancelled |
| 2026-11-23 | 正文查看 SDK 接口修正前 | `3b2df5f9ebac0bdb1a2942ce979673f2bdbb8786` | [45055280397](https://github.com/giturass/B-box/actions/runs/45055280397) | Flutter 分析 4 error，测试及 ARM64 AAR 未执行；后续修正推送取消未完成作业，整套 cancelled，界面失败见 [界面历史](flclash.md#历史验证记录) |
| 2026-11-23 | 正文查看取消排序修正前 | `5fab9392dd924eed8a64c4bd016e1aa50fe9cbab` | [45055750463](https://github.com/giturass/B-box/actions/runs/45055750463) | 核心与 Root CA 通过；JVM 143 项中 1 失败，关闭原生脚本任务先释放结果、后取消协程的排序存在竞态，不能当作测试噪声；Flutter 图片等待超时，smoke skipped，整套 failure |
| 2026-11-23 | 正文查看关闭附着窗口补齐前 | `7cd74db2e86f892cc1e2d96f060c0419a3bd45bd` | [45057968879](https://github.com/giturass/B-box/actions/runs/45057968879) | 核心、Root CA、Flutter/AAR、Android/JVM 通过；后续补齐宿主关闭期间才附着任务的取消顺序及决定性回归，推送取消未完成四组 smoke，整套 cancelled，不能作为最终源码验证 |
| 2026-11-22 | 电池授权测试清理修复前 | `2d092f7bd5459862a97f43a4ee475f481c9664a8` | [45012453322](https://github.com/giturass/B-box/actions/runs/45012453322) | 核心、Root CA、Android/JVM 与 API 24 smoke 通过；Flutter 测试夹具清理失败，后续修正推送取消其余未完成作业；界面错误与旧截图由 [UI 历史](flclash.md#历史验证记录)维护 |
| 2026-11-22 | 电池授权参考测试首轮 | `01fce644e524363c8d07e4123a07b07aa7261b0a` | [45011527017](https://github.com/giturass/B-box/actions/runs/45011527017) | Flutter 分析失败，测试/AAR 跳过；后续修正推送取消未完成作业，整套为 cancelled；具体错误由 [UI 历史](flclash.md#历史验证记录)维护 |
| 2026-11-22 | 脚本调试首轮 | `3669e7f86bd877a8c2b1827f375c8e49b2bbdc73` | [44992556782](https://github.com/giturass/B-box/actions/runs/44992556782) | 核心、Root CA、Android/JVM 通过，四组 UI smoke 通过；Flutter 四项脚本回归失败，原生生命周期夹具持有配置快照锁后调用需同一锁的应用预检而超时，整套失败 |
| 2026-11-22 | 脚本截图字体与查找 | `7af1019e74e6d881bc3481076acc4433f9f27aca` | [44994399341](https://github.com/giturass/B-box/actions/runs/44994399341) | 核心、Root CA、Android/JVM 通过；Flutter 截图查找失败，后续修正推送取消未完成 smoke，整套为 cancelled，具体界面结果见 [界面历史](flclash.md#历史验证记录) |
| 2026-11-22 | 脚本截图字段定位 | `94f122ced99f0c54e77b6da0043ca26937f945d9` | [44995309984](https://github.com/giturass/B-box/actions/runs/44995309984) | 核心、Root CA、Android/JVM 通过；Flutter 截图误用 Key，后续修正推送取消未完成 smoke，整套为 cancelled，具体界面结果见 [界面历史](flclash.md#历史验证记录) |
| 2026-11-22 | 脚本生命周期并发准入 | `a4d6e9132a6bd02e1cbbd8fdf8f29efd90198550` | [44996187416](https://github.com/giturass/B-box/actions/runs/44996187416) | 核心、Root CA、Flutter、Android/JVM 通过，四组 UI smoke 通过；API 24 原生 116 项通过，其余三组各 115/116，脚本与普通出口探测共用生命周期互斥锁，稳定引擎下手动事件仍误报服务变化，整套失败；后续改用共享读锁并保留重载/停服立即拒绝，不扩大测试重试 |
| 2026-11-20 | Prism UI SDK 导入修复 | `6d9fac605557ff27067b03a01b47a4765954300c` | [44690773881](https://github.com/giturass/B-box/actions/runs/44690773881) | 核心、Root CA、JVM 及模拟器 APK 构建通过；Flutter 两项失败，ARM64 AAR 跳过；配置卡宽度与日志测试 Key 修正后推送取消四组 smoke，整套为 cancelled；具体失败由 [界面历史](flclash.md#历史验证记录) 维护 |
| 2026-11-20 | Prism UI 0.1.3 首轮同步 | `b5927256036a156b918063adcf873a49122aed2a` | [44689944833](https://github.com/giturass/B-box/actions/runs/44689944833) | 核心与 Root CA 通过；Flutter 分析因固定 SDK 不通过 widgets 导出 ScrollCacheExtent 而有 4 项错误，Android debug Flutter AAR 同类编译失败；Flutter 测试、ARM64 AAR、JVM 和 smoke 未运行，整套失败；两处显式导入修复由 [界面说明](flclash.md#参考版本与来源清单) 记录 |
| 2026-11-19 | 应用独立版本与更新下载/安装 | `556a8716e0f7152ae2c3b012145127bcd1fea6d2` | [44489197911](https://github.com/giturass/B-box/actions/runs/44489197911)、[ARM64 Release 44489951496/attempts/3](https://github.com/giturass/B-box/actions/runs/44489951496/attempts/3) | 8 个作业通过；100 项 JVM，四组各 74 项原生及 UI smoke 通过；应用 `1.0.1` / `749` 的签名 ARM64 构建、元数据和既有签名证书核对通过，`publish_release=false`；设备覆盖安装与实机视觉未验收，包含替换前的图标 |
| 2026-11-19 | 节点分享、首次接口通知与 XHTTP 关闭修正 | `a667cf0a3f71e04cc9802ecdcfb1d2f435c63a6a` | [44464053505](https://github.com/giturass/B-box/actions/runs/44464053505) | 8 个作业通过，306 项 Flutter、80 项 JVM，四组各 68 项原生及 UI smoke 通过；API 24/31/36 与 16 KiB；签名 ARM64 [44473957788/attempts/3](https://github.com/giturass/B-box/actions/runs/44473957788/attempts/3) 的源码为仅文档不同的 `27487bc54930d1217421684a817334e7ae5d21fb`，生成旧应用版本 `1.15.0-alpha.13` / `748`，该次未发布；不包含本轮独立版本及应用内更新 |
| 2026-11-19 | 首次通知回归断言修正与 XHTTP 关闭分类诊断 | `3d175de0dae76909a2a136ad5a40ae143628f6b2` | [44462310150](https://github.com/giturass/B-box/actions/runs/44462310150) | Android 80 项 JVM、`play`/APK 构建及 Root CA 通过；核心 XHTTP HTTP/1.1 关闭后的 `http.ErrBodyReadAfterClose` 未归类为正常关闭，回归失败；Flutter 分析/测试通过，ARM64 AAR 的 Kotlin 2.2.21 仓库依赖解析失败，x64 Debug AAR 已通过；新推送取消四组 smoke，整套为 cancelled |
| 2026-11-19 | 分享页简化与首次接口通知确认首轮 | `41834548e78196aec04f597995c6a7b724bf1809` | [44460811251](https://github.com/giturass/B-box/actions/runs/44460811251) | 核心、Root CA 与 Flutter 通过；80 项 JVM 中 79 项通过，唯一失败为异常传播回归用 `assertSame` 比较协程恢复堆栈后的异常副本；模拟器 APK 未完成，smoke skipped，整套失败 |
| 2026-11-19 | WARP WireGuard 与默认接口初始化诊断 | `bd720bcdf5742e6cc3f8697b16ab12e6569350a1` | [44455949442](https://github.com/giturass/B-box/actions/runs/44455949442) | 核心、Root CA、Flutter、76 项 JVM 与 `play`/APK 构建通过；API 31 和两组 API 36 原生各 67/68，WireGuard 地址列表的合法 JSON 斜杠转义被字符串断言误判；API 24 UI 通过，原生 54 项完成后第 55 项期间 `system_server/android.display` SIGSEGV 中断；API 36 / 4 KiB UI 在首次接口通知完成前开始下载规则集而失败，另两组 UI 通过；整套失败 |
| 2026-11-18 | 新建模板 Mozilla 可信库与 WARP 注册回归 | `5017c42c890fa3cdaebd5edfa7323c7473107005` | [44123007908](https://github.com/giturass/B-box/actions/runs/44123007908) | 8 个作业通过，62 项 JVM；API 24/31/36 与 16 KiB 四组各 64 项原生及 UI smoke 通过，实际页大小为 4096/4096/4096/16384 字节；API 24 默认配置进入 Running，历史证书链问题通过该路径；未触发签名 ARM64 Release |
| 2026-11-17 | WARP HTTP/3 回归导入修正与 API 24 诊断 | `9ab9f8a76d144f34680fa0d95ce63f63bdf95c78` | [44118343551](https://github.com/giturass/B-box/actions/runs/44118343551) | 核心与构建通过，API 31/36/16 KiB smoke 通过；API 24 原生 64 项通过，UI 等待 Running 失败，服务日志明确记录 GitHub 规则集 HTTPS 的证书链不受信任，整套未通过 |
| 2026-11-17 | WARP/停服选择夹具与服务异常日志 | `7e1ca0d0bc476fc3642f4daa58a2d52a284dfe9c` | [44116805564](https://github.com/giturass/B-box/actions/runs/44116805564) | Flutter 302 项与 ARM64 AAR、Android 62 项 JVM 及模拟器构建通过；核心因 HTTP/3 用例缺少导入失败；API 24 原生 64 项通过，UI 被预装 Messenger 系统崩溃弹窗阻挡；运行被后续推送取消，不计为整套通过 |
| 2026-11-17 | WARP 注册与传输重写首轮 | `d825ccfc59e8a79568a8b78457e425503cd631d0` | [44113437340](https://github.com/giturass/B-box/actions/runs/44113437340) | 核心与 Flutter 夹具失败后被后续推送取消，不计为通过 |
| 2026-11-17 | 停服代理组选择首轮 | `2167896c44aa6f9cc7e08c124fd868ebb4f96e87` | [44106959931](https://github.com/giturass/B-box/actions/runs/44106959931) | 重复标签/缓存属主夹具及 Flutter 列表选择用例失败；API 24 原生 60 项通过，UI 等待 Running 超时且没有具体服务异常依据，不能用后续 Messenger 弹窗解释 |
| 2026-11-17 | XHTTP/VLESS Encryption 与 Vision 指针修正 | `8c56b623b46c7ab4c5c4632b1db428ebc49dcb25` | [44086051274](https://github.com/giturass/B-box/actions/runs/44086051274)、[ARM64 Release 44086592572](https://github.com/giturass/B-box/actions/runs/44086592572) | 核心、Flutter 287 项及 ARM64 AAR、JVM 56 项通过；四组各 59 项原生通过，API 31/36/16 KiB UI 通过，API 24 两次 UI 等待 Running 超时，统一工作流未通过。签名 Release `1.15.0-alpha.13` / `748` 构建与 v2 签名/身份/产物校验通过，`publish_release=false`，未发布或实机验收；[APK Artifact](https://github.com/giturass/B-box/actions/runs/44086592572/artifacts/14330106966) 属于该旧源码 |
| 2026-11-17 | XHTTP/VLESS Encryption 移植首轮 | `c1a865fdc0a21d1d6572d27a0db0e2179817ccb2` | [44083485919](https://github.com/giturass/B-box/actions/runs/44083485919) | Vision 旧 `uintptr` 接口触发 `checkptr` 失败，后续推送取消；修正来源见 [SOURCE.md](https://github.com/giturass/sing-box/blob/b-box/.b-box/xhttp/SOURCE.md) |
| 2026-11-17 | 配置内订阅来源及跳过报告 | `5937367671729a0c726182500288732851aa969a` | [44070105954](https://github.com/giturass/B-box/actions/runs/44070105954)、[ARM64 Release 44070141753](https://github.com/giturass/B-box/actions/runs/44070141753) | 核心、287 项 Flutter、56 项 JVM、四组各 54 项原生回归通过；API 31/36/16 KiB UI 通过，API 24 默认联网启动失败；当时 XHTTP 明确跳过，不包含新增协议。签名 Release 通过且未发布，未实机验收 |
| 2026-11-17 | 默认名称、选中对号及弃用警告默认值 | `a4607728af065cb46a8b0c021480988bd9531442` | [43917329871](https://github.com/giturass/B-box/actions/runs/43917329871) | 8 个作业通过；271 项 Flutter；56 项 JVM；API 24/31/36 及 16 KiB 四组各 44 项原生测试和 UI smoke；API 24 默认文件和实际核心分组截图抽样通过，未覆盖本轮订阅来源；未触发签名 Release |
| 2026-11-16 | 配置内节点、默认文件及首页切换语义修复 | `041325d4824cfae8f115f25021f0f7a8160c68aa` | [43875039054](https://github.com/giturass/B-box/actions/runs/43875039054) | 8 个作业通过；271 项 Flutter；56 项 JVM；API 24/31/36 及 16 KiB 四组各 44 项原生测试和 UI smoke，API 24 默认文件及核心分组截图抽样通过；未触发签名 Release |
| 2026-11-16 | 配置内节点与默认配置初次 smoke | `662f6eedd569759c3ee1cc7cad0707cee3f19827` | [43869161640](https://github.com/giturass/B-box/actions/runs/43869161640) | 整套未通过：core、Flutter、Android 构建与 56 项 JVM 通过，四组 UI 均未点中合并语义的切换按钮；API 31/普通 API 36 原生各 43/44，唯一失败是备份用例的即时锁断言；API 36 / 16 KiB 原生 44 项通过；API 24 原生完成 21 项后因模拟器 system_server 图形线程崩溃中断。实际页大小为 4096/4096/4096/16384 字节；后续 Flutter 测试修正的取消运行见 [界面历史](flclash.md#历史验证记录) |
| 2026-11-14 | 配置页顶部精简及工具栏收纳 | `2be09f60fcf6244f9f30c7899c5da382359701e0` | [43570946186](https://github.com/giturass/B-box/actions/runs/43570946186) | 8 个作业通过；259 项 Flutter；56 项 JVM；API 24/31/36 及 16 KiB 四组各 41 项原生测试，未触发 ARM64 Release；详细核对见 Git `26ff355:app.md` |
| 2026-11-14 | 配置/代理合并、设置底栏与仪表盘铅笔 | `2adc1b653bd98acc68929deec19f77dfa04f0022` | [43562639502](https://github.com/giturass/B-box/actions/runs/43562639502) | 8 个作业通过；259 项 Flutter；56 项 JVM；API 24/31/36 及 16 KiB 四组各 41 项原生测试，未触发 ARM64 Release |
| 2026-11-14 | 代码整理与 MASQUE 网络重置修复 | `06eed8f5f830a90b9853995ced3b2e211deca628` | [43523435178](https://github.com/giturass/B-box/actions/runs/43523435178) | 8 个 job 通过；56 项 JVM；API 24/31/36 及 16 KiB 四组各 41 项原生测试；同源码 core 第二次重跑也通过，未触发 ARM64 Release |
| 2026-11-13 | Cloudflare WARP MASQUE | `e0d77c9a5507a3503c5942c1a0b38bd702dbfd5e` | [43434680819](https://github.com/giturass/B-box/actions/runs/43434680819) | 8 个 job 通过；56 项 JVM；API 24/31/36 及 16 KiB 四组各 41 项原生测试。同一源码的 [ARM64 Release](https://github.com/giturass/B-box/actions/runs/43435512552) 以 `publish_release=false` 构建并校验签名 APK，未发布 |
| 2026-11-13 | UI 性能优化 | `efe9028214cd52ef03f5a8b1e0143006be5ba6ad` | [43407927934](https://github.com/giturass/B-box/actions/runs/43407927934) | 8 个 job 通过；56 项 JVM；四组各 39 项原生测试 |
| 2026-11-11 | Android 协议、资源导入与正文读取修复 | `d3a1f178d6d2375291b698d7200ef9ab8ff98260` | [42914488877 第二次尝试](https://github.com/giturass/B-box/actions/runs/42914488877/attempts/2) | API 24 job 在同一源码重跑后通过；56 项 JVM；四组各 39 项原生测试 |
| 2026-11-11 | 路由、正文准入与资源缓存修复 | `6414cea3bfca092b8f5c146552f6c76738cb4bf1` | [42848220348](https://github.com/giturass/B-box/actions/runs/42848220348) | 56 项 JVM；四组各 38 项原生测试 |
| 2026-11-10 | 统一请求查看器 | `3922cd606f520f6581bd4fd0a7d211a68a24ca23` | [42760227283](https://github.com/giturass/B-box/actions/runs/42760227283) | 56 项 JVM；四组各 37 项原生测试 |
| 2026-11-09 | 特权增强移除 | `95a6f002170628911e2687af6e2dd39b3691bb3e` | [42570495902](https://github.com/giturass/B-box/actions/runs/42570495902) | 56 项 JVM；四组各 37 项原生测试。前序 [42563166489](https://github.com/giturass/B-box/actions/runs/42563166489) 与诊断运行 [42567022417](https://github.com/giturass/B-box/actions/runs/42567022417) 未通过，不计入 |
| 2026-11-08 | 持久化、配置恢复与后台检查优化 | `3ea124a980b0c8bdd205cc8ebdf79633a991210b` | [42477676213](https://github.com/giturass/B-box/actions/runs/42477676213) | 两个失败 job 在同一源码重试后通过；67 项 JVM；四组各 40 项原生测试。[ARM64 Release](https://github.com/giturass/B-box/actions/runs/42476210954) 在 `82ffed86f57891f68fd055d707124a1b1714ba14` 上以 `publish_release=false` 构建，未发布 |
| 2026-11-07 | 脚本修复合并 | `23fab54581bcbdfa06fd74fd3ca674c141386285` | [42357641137](https://github.com/giturass/B-box/actions/runs/42357641137) | 工作流结论为 `cancelled`，API 31 smoke 未完成，不计为 smoke 通过；61 项 JVM |
| 2026-11-07 | 一元 gRPC 与脚本 API 对齐 | `3f583b602fbde98814f90c5bbc0e4a1d41131890` | [42355749078](https://github.com/giturass/B-box/actions/runs/42355749078) | 61 项 JVM；仅 API 31，28 项原生测试 |
| 2026-11-07 | 订阅下载、备份回滚与配置删除修复 | `9eda9945d23ca6916844f2c294cfd314c1185cb0` | [42300191496](https://github.com/giturass/B-box/actions/runs/42300191496) | 50 项 JVM；仅 API 31，25 项原生测试。同一源码的 [ARM64 Release](https://github.com/giturass/B-box/actions/runs/42300615184) 以 `publish_release=false` 构建，未发布 |
| 2026-11-06 | 死代码清理 | `adb57d82be837bbe366dab0779ce0af3d5e2f57c` | [42242606570](https://github.com/giturass/B-box/actions/runs/42242606570) | 50 项 JVM；仅 API 31，20 项原生测试 |
| 2026-11-05 | Surge HTTP 处理对齐 | `75897bd75b15ead454e3fcfeac383f303de15108` | [42000793483](https://github.com/giturass/B-box/actions/runs/42000793483) | 50 项 JVM；仅 API 31，20 项原生测试 |
| 2026-11-05 | Prism UI 升级 | `d9254711ccf34cda547d2f2287b0e0a508e861a6` | [41982716632](https://github.com/giturass/B-box/actions/runs/41982716632) | 50 项 JVM；仅 API 31，20 项原生测试 |
| 2026-11-05 | MITM 与 Surge 对齐 | `5e40bd30a3695cb2e7ed84716955fc64e4a08495` | [41964904848](https://github.com/giturass/B-box/actions/runs/41964904848) | 50 项 JVM；仅 API 31，20 项原生测试 |
| 2026-11-05 | Root CA 与服务恢复修复 | `4d7dabb9b804706d3dd019b92be85fd4f68ba89c` | [41870624196](https://github.com/giturass/B-box/actions/runs/41870624196) | 50 项 JVM；仅 API 31，20 项原生测试。前序 [41857802322](https://github.com/giturass/B-box/actions/runs/41857802322) 的 API 31 回归失败，不计入 |
| 2026-11-04 | MITM 连接与正文处理优化 | `aa734faab8ae5edf76dba56b88aa5e8986fa47dc` | [41833768526](https://github.com/giturass/B-box/actions/runs/41833768526) | 50 项 JVM；仅 API 31，19 项原生测试。前序 [41818907770](https://github.com/giturass/B-box/actions/runs/41818907770)、[41820772969](https://github.com/giturass/B-box/actions/runs/41820772969) 失败，不计入 |
| 2026-11-04 | 界面刷新与存储优化 | `ef219625437f64eb7c6fc349d4617617bbea8dc8` | [41760772704 第二次尝试](https://github.com/giturass/B-box/actions/runs/41760772704/attempts/2) | API 24 job 在同一源码重跑后通过；50 项 JVM；API 24/31/35 各 19 项原生测试 |
| 2026-11-03 | 独立 MITM/TCP/Cron | `339ecfc8bf42c4a07d800a6b8024d2e02a466ae9`（核心与 Flutter）、`e1bbf0fcb1e3b06d4f4912943f3aa3487892b169`（Android） | [41637368901](https://github.com/giturass/B-box/actions/runs/41637368901)、[41636466736](https://github.com/giturass/B-box/actions/runs/41636466736) | 当时为两条独立工作流；44 项 JVM；API 24/31/35 各 19 项原生测试 |
| 2026-11-03 | JSON 配置改写 | `e62ddbe724a1b5f61e3bff96e48b1ba8e82c94fc` | [41575286785](https://github.com/giturass/B-box/actions/runs/41575286785)、[41575670538](https://github.com/giturass/B-box/actions/runs/41575670538) | 两条独立工作流；44 项 JVM；API 24/31/35 各 18 项原生测试 |
| 2026-11-03 | MITM 分支 | `b3dfe817c7838a7485497eced0aa1bcebe1ae6d6`（核心与 Flutter）、`8cc2ca6b64963891d479a671b4a6a58521a16ba1`（Android） | [41549420394](https://github.com/giturass/B-box/actions/runs/41549420394)、[41548479075](https://github.com/giturass/B-box/actions/runs/41548479075) | 两条独立工作流；44 项 JVM；API 24/31/35 各 17 项原生测试。[ARM64 Release](https://github.com/giturass/B-box/actions/runs/41546076303) 在 `8869e6992a59327c11d39ad98457a22f402a23cb` 上以 `publish_release=false` 构建，未发布 |

原 `MODIFICATIONS.md` 与 `NEWUI.md` 已按领域归入这四份文档。历史 MOD-001～004、007～008、012 的 Compose 界面由 Flutter 替代；MOD-005/006/009 的品牌、安装身份及发布约定在本文继续维护；MOD-011/015/016 的删除项以本次迁移后的现状为准；MOD-013/014 的核心与工具裁剪已回退；MOD-017 的 UI 适配见 [flclash.md](flclash.md)。旧实现、逐次构建日志与产物哈希可通过 `git log --all -- MODIFICATIONS.md NEWUI.md` 和对应提交的文件内容查询，不再混入当前项目约束。
