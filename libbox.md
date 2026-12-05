# libbox 与上游的差异

本文记录核心补丁和新增绑定；项目约束见 [AGENTS.md](AGENTS.md)，Android 调用及数据持久化见 [app.md](app.md)，FlClash 查询规则和界面适配见 [flclash.md](flclash.md)。

## 基线与集成方式

上游为 [SagerNet/sing-box](https://github.com/SagerNet/sing-box)，绑定位于 `experimental/libbox`。当前基线是 [`v1.15.0-alpha.16`](https://github.com/SagerNet/sing-box/tree/v1.15.0-alpha.16/experimental/libbox)，Go 为 `go1.27.4`；实际版本由 [version.properties](version.properties) 的 `CORE_VERSION_NAME` 和 `GO_VERSION` 决定，核心分支须以 `v${CORE_VERSION_NAME}` 为基础。应用版本独立维护，见 [app.md](app.md#应用版本与应用内更新)。

核心是上游的 fork [giturass/sing-box](https://github.com/giturass/sing-box/tree/b-box) 的 `b-box` 分支，以 git 子模块引入到 [core/](.gitmodules)；本仓库不存储 AAR。该分支在上游标签之上按提交保存构建改动、XHTTP/VLESS Encryption、WARP MASQUE、HTTP 调试、抓取引擎、路由适配及所有 `ui_*.go` 和相应测试，源码位于核心内的实际位置。sing-tun、sing-vmess、Goja 和 regexp2 的修改副本提交在 [.b-box/](https://github.com/giturass/sing-box/tree/b-box/.b-box)，由 `go.mod` 的本地 `replace` 引用，对应依赖补丁保存在 `.b-box/patches/`。CI 通过 [setup-core](.github/actions/setup-core/action.yml) 检出子模块，核对它基于 `v${CORE_VERSION_NAME}` 上游标签且工作树干净，运行 [verify.py](https://github.com/giturass/sing-box/blob/b-box/.b-box/verify.py) 核对四个依赖副本，并准备版本文件指定的 Go；CI 不应用补丁，也不整理依赖。本地 `replace` 使副本不再受 `go.sum` 校验，因此该脚本在已跟踪文件的临时副本上反向应用补丁、去除 B-box 新增文件，要求结果与固定版本的 Go 模块哈希（`h1`）一致。修改核心时先向 fork 的 `b-box` 分支提交并推送，再在本仓库更新子模块指针。Android 构建由 [build-libbox](.github/actions/build-libbox/action.yml) 生成标准 `libbox.aar`。仅有上游原版 AAR 不足以编译当前 B-box，因为它没有下面的 UI 扩展绑定，也不包含本仓库的路由和自动重定向兼容补丁。

此标签的[上游改动](https://github.com/SagerNet/sing-box/releases/tag/v1.15.0-alpha.16)更新 sing、sing-tun、sing-vmess、sing-quic/quic-go 及多个协议依赖，修复 DNS 连接复用、DHCP 网络重置、FakeIP 批量持久化、默认接口选择与自动重定向。Go 继续使用 `go1.27.4`，构建入口和 legacy 排除不变；sing-tun、sing-vmess 的本地副本已按新模块版本重建，Goja、regexp2 的固定版本不变。XHTTP HTTP/3 调用适配新增的 `PacketCodec` / `ListenOptions` 参数，保留 ECH 和拥塞控制；B-box 的全部 UI 扩展、路由生命周期、WARP 和原生模块继续保留。

上游 `AutoRedirectHandler` 将逐流 `JudgeFlow` 回调改为 `JudgeFlowFileDescriptor`，核心通过 Unix socketpair 传输判断请求；对应 Android FD 桥接及 Binder 事务兼容见 [应用文档](app.md#配置服务应用与备份)。`TunOptions.GetDNSMode` 返回实际默认模式。TUN 的 `auto_redirect_tproxy_mark` 选项已由上游移除；`route-options` / DNS `route-options` 拒绝未知字段，数字 `fallback_delay` 保持兼容并报告弃用，应使用 duration 字符串。配置保存仍按当前 `CheckConfig` 的结果决定，不能静默改写用户配置。

| 差异 | 文件 | 作用 |
| --- | --- | --- |
| 排除 legacy 产物 | [核心源码](https://github.com/giturass/sing-box/blob/b-box/cmd/internal/build_libbox/main.go) | 修改上游 `cmd/internal/build_libbox/main.go`，删除 API 21 AAR 分支及只供该分支使用的 `filterTags` |
| Android 自动重定向兼容 | [sing-tun-android-ingress.patch](https://github.com/giturass/sing-box/blob/b-box/.b-box/patches/sing-tun-android-ingress.patch) | 兼容 ingress discard BPF map 的 4/8 字节 value，保留接口归属检查和原值恢复 |
| XHTTP 与 VLESS Encryption | [核心源码](https://github.com/giturass/sing-box/tree/b-box/transport/v2rayxhttp)、[xhttp/](https://github.com/giturass/sing-box/tree/b-box/.b-box/xhttp) | 在当前核心基线上移植固定来源的 XHTTP 传输与 VLESS 加密，标准 AAR 启用 `with_xhttp` |
| Vision 指针兼容 | [sing-vmess-vision-pointer.patch](https://github.com/giturass/sing-box/blob/b-box/.b-box/patches/sing-vmess-vision-pointer.patch) | 固定 sing-vmess 副本的 TLS/Encryption 注册保留 Go 指针来源，缓冲字段经布局核对后用 `unsafe.Add` 访问，兼容 race/checkptr |
| Cloudflare WARP 注册与 MASQUE | [出站实现](https://github.com/giturass/sing-box/blob/b-box/protocol/masque/b_box_outbound.go)、[masque/](https://github.com/giturass/sing-box/tree/b-box/transport/masque)、[ui_warp.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_warp.go) | MASQUE/WireGuard 设备注册、原生 WireGuard 端点、`masque` 出站、ECDSA 认证、公钥固定、HTTP/3 datagram 与 HTTP/2 capsule 及传输回退 |
| 运行时内存绑定 | [ui_dashboard.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_dashboard.go) | 读取 Go 运行时内存和 goroutine 数，提供释放内存操作 |
| HTTP/WebDAV 与下载绑定 | [ui_http.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_http.go)、[ui_download.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_download.go) | 返回 HTTP 状态码与完整响应，通过 `UIHTTPTask` 传播 Android 取消；APK 直接流式写入私有暂存文件并返回大小/摘要与进度 |
| 订阅下载绑定 | [ui_profile.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_profile.go) | 可取消的完整订阅下载，失败响应不读取正文 |
| 节点导入与订阅更新 | [ui_nodes.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_nodes.go)、[ui_nodes_profile.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_nodes_profile.go)、[ui_nodes_subscription.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_nodes_subscription.go)、[核心源码](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/config.go) | 节点直接写入所选配置，远端订阅只更新代理节点并保留本地配置和追加节点，格式化保留配置内的本地节点注释 |
| VMess 外部节点加密选择 | [ui_nodes_scheme.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_nodes_scheme.go) | Clash 和 VMess 分享链接的 `auto` 在导入时解析为明确 AEAD，避免 TLS 下被核心改为 `zero` |
| 配置分组与停服选择 | [ui_groups.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_groups.go) | 读取配置分组及 selector 缓存，停服时只更新对应选择缓存，不启动核心 |
| 远程规则集手动更新 | [ui_rule_set.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_rule_set.go)、[rule_set_remote.go](https://github.com/giturass/sing-box/blob/b-box/route/rule/rule_set_remote.go) | 更新运行实例的远程规则集，复用 transport、校验、缓存及回调，串行下载并支持取消和退出等待 |
| 路由规则实时匹配测试 | [ui_route_match.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_route_match.go) | 对运行中的本地路由实例执行无副作用规则匹配，支持域名/IP/URL/端口/协议/包名、可选 DNS 解析及出站组链路追踪 |
| DNS 实时查询与缓存诊断 | [ui_dns_lookup.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_dns_lookup.go) | 列出运行中本地实例的 DNS 传输、按 DNS 路由规则或指定服务器执行多记录类型（含 PTR 反向）查询，并支持禁用缓存与一键清空 DNS 缓存 |
| 端点与 TLS 握手探测 | [ui_endpoint_probe.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_endpoint_probe.go) | 经运行中本地路由规则或指定出站执行 TCP/TLS/HTTP(S) 连通性探测，返回分阶段耗时、TLS 协商参数、叶证书详情与 SHA-256 指纹及 HTTP 响应头摘要 |
| 出口探测绑定 | [ui_egress.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_egress.go) | 可取消的设备网络/运行中路由探测、出口 IP 多源查询与质量请求传输 |
| 路由生命周期 | [ui_route.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_route.go) | 出口探测与脚本共用路由准入、取消及退出等待，包含脚本指定出站的拨号 |
| 正则取消 | [regexp2-cancel.patch](https://github.com/giturass/sing-box/blob/b-box/.b-box/patches/regexp2-cancel.patch)、[goja-regexp-cancel.patch](https://github.com/giturass/sing-box/blob/b-box/.b-box/patches/goja-regexp-cancel.patch) | 将请求取消和 VM 中断传入回溯执行，不对不同请求共用可变期限 |
| 局域网代理配置绑定 | [ui_lan.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_lan.go) | 读取 mixed/http/socks 监听端点、修改 listen 或显式新增 mixed 入站 |
| 请求与数据流抓取 | [httpdebug/](https://github.com/giturass/sing-box/tree/b-box/experimental/httpdebug)、[route/](https://github.com/giturass/sing-box/tree/b-box/route)、[ui_capture.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_capture.go)、[ui_capture_body.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_capture_body.go)、[ui_capture_inject.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_capture_inject.go)、[ui_capture_replay.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_capture_replay.go)、[ui_capture_breakpoint.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_capture_breakpoint.go) | HTTP/1.1/2/3 录制及 MITM、TCP/WebSocket 消息与注入、请求重放与 HTTP 断点、平台签名、域名提取、可取消正文读取与派生视图、记录及导出绑定 |
| 独立配置处理 | [核心源码](https://github.com/giturass/sing-box/tree/b-box/experimental/httpdebug)、[ui_processing.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_processing.go)、[processing.go](https://github.com/giturass/sing-box/blob/b-box/option/processing.go) | 独立的 MITM、HTTP 改写及 HTTP/Stream/Cron/事件/Generic 脚本，统一校验及服务生命周期 |

## 新增接口与行为

### 节点导入与配置合并

[ui_nodes_parse.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_nodes_parse.go) 的 `ParseUINodes` 读取节点分享 URI、Base64 订阅、Clash 节点列表、SIP008、wg-quick 以及 sing-box 出站/端点，返回节点、逐项拒绝原因和完整配置提示。节点按当前核心的出站及端点注册表判断协议，并经过选项解码和构造检查；Clash 内容只作为节点来源，不作为应用配置或静默转换整份 Clash 配置。WireGuard 保存在 `endpoints`，服务端、Tailscale、代理组及 direct 不作为可导入代理节点。

`AddUIConfigNodes(config, nodes, defaultProfile)` 返回 `UIConfigNodeUpdate` 的 `Config`、`Added`、`Skipped`，直接追加到所选配置的 `outbounds` / `endpoints`。重名的新节点按“名称 2”等空闲名称保存，并同步改写同批节点之间的 detour 引用；重复导入相同节点跳过。可用节点加入配置中的 selector/urltest，未解析、循环或通过代理组的 detour 不自动加入组，以避免分组产生循环。`GetUINode(config, tag)` 返回单节点的 `endpoint` 和格式化 `content`；`SetUIConfigNode` 修改配置节点及所有旧名称引用，`RemoveUIConfigNodes` 清理成员和默认选择，其他引用仍在使用时拒绝删除。

本地追加的节点名称以配置开头的 `// b-box-local-nodes: ["名称"]` JSON 注释保存。sing-box 原生 JSON 解码忽略该注释，`CheckConfig` 和服务直接读取完整配置，没有额外运行时展开或共享节点库；本地追加节点不绑定 URL 来源。标记随配置分享、导出与备份保留，单节点改名及删除同步更新它。`PreserveUIConfigNodes(previous, edited)` 在平台 JSON 编辑移除注释后保留仍存在的本地节点标签；`edited` 自带标记时以它为准，空数组同样有效。[核心源码](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/config.go) 修改原有 `FormatConfig` 的返回路径，使标准格式化调用也保留标记。Android 持久化与修订检查见 [应用配置写入](app.md#配置服务应用与备份)。

`ApplyUISubscriptionNodes(current, subscription, previousTags, defaultProfile)` 把一个 URL 来源的节点写入现有选中配置，返回 `UISubscriptionNodeUpdate` 的 `Config`、`Tags`、`Added`、`Skipped` 和 `Warnings`；`Tags` 是实际保存名称的 JSON 数组，`Skipped` 为因明确不支持的能力而跳过的节点数，`Warnings` 为按固定原因聚合的 `[{"reason":"原因","count":数量}]` JSON 数组，无跳过时返回 `[]`。报告不包含节点链接、名称或凭据。新增来源传入 `[]`，只追加节点并保留全部现有节点；更新传入该来源上次的 `Tags`，只替换这些名称对应的代理节点，不删除其他来源、本地标记节点或非代理出站/端点。配置内容及来源名称由 Android 在同一成功提交中保存，来源数据及应用/恢复流程见 [应用配置写入](app.md#配置服务应用与备份)。此接口要求 `current` 已存在，不创建配置或独立节点库。

订阅来源的地址、更新策略及节点归属由 Android 保存为配置元数据；节点通过上述接口直接写入 `outbounds` / `endpoints`。核心配置不提供 `providers` 字段或 selector/urltest 的 `use` 引用，启动、校验及停服分组读取不会展开订阅来源缓存。[源码检查](tools/verify_newui.py) 拒绝已移除的 provider 实现文件及这两个配置字段。

订阅只读取上述格式中的实际代理节点，忽略 DNS、路由、入站、代理组、配置处理和本地标记，不读取提供者、覆写或脚本。sing-box JSON 只把 `outbounds` / `endpoints` 交给节点解析，其他根级 `servers`、`proxies` 或提供者元数据不会抢先改变格式判断。WireGuard、原生 `masque-client` 等代理端点按当前注册表保留在 `endpoints`；Tailscale 和服务端等基础设施仍保留原配置能力，不作为订阅代理导入。已识别但当前核心明确不支持的能力（如 KCP 传输或 SSR）只跳过对应节点，并由上述结果返回数量和原因；Android 随来源保存报告，界面在导入、更新及来源列表中明确展示。能力拒绝在对应转换器检查到不支持项时返回，该节点后续字段不再构造或保存。未知链接协议、非法列表或协议字段、受支持节点的非法选项，以及失效或循环 detour 仍拒绝整个更新；detour 指向被跳过节点，或存在未命名的被跳过节点而无法确定依赖时，同样拒绝，不能改绑配置中的同名节点。全部节点被跳过、没有可用节点或仅有提供者时失败，旧内容及来源不变。能力拒绝使用独立错误类型，不能把一般解析或校验错误当作可忽略节点。

订阅更新保留已有节点原名称，订阅节点与已有名称冲突时另取“名称 2”等空闲名称，并同步调整本批 detour。节点可以通过当前配置保留的本地节点、其他来源节点或 direct 拨号；通过本地代理组的节点不自动加入组，避免分组产生循环。更新只清理在具体成员组中形成拨号循环的代理成员，包括经本次更新节点间接形成循环的其他来源和本地节点；通过其他组拨号但不形成循环的合法成员关系及节点内容保留，嵌套组成员保留，组没有合法成员时更新失败。订阅自行定义但已丢弃的代理组只能报错，不能误绑定当前配置的同名组。每轮先移除本来源旧代理再添加新节点，重复更新不会持续增加重名节点。组成员保留仍有效的原顺序，清理已消失名称后追加新名称；失效的默认选择清理。`defaultProfile` 表示需要处理内置模板的 auto 兜底，不等同于不可删除的默认配置身份；Android 的系统默认及普通本地模板判定见 [应用配置流程](app.md#配置服务应用与备份)。其他组及非模板配置明确声明的 direct 成员保留。路由、DNS、本地节点或其他来源仍直接引用已消失节点时整个更新失败，不删除用户规则。订阅节点不获得本地标记，完整 `CheckConfig` 和原子保存由 Android 共用流程完成。

`RetainUISubscriptionNodes(current, tags)` 在移除来源时把仍存在的代理节点加入本地标记，仅改注释，保留文件正文和节点内容，后续来源或旧远端更新不会删除这些节点。缺失名称和非代理节点不获得本地标记。`UpdateUISubscriptionNodes(current, subscription)` 保留旧单 URL 远端配置的兼容行为：替换全部非本地代理，空 `current` 使用默认配置；该旧 StringBox 绑定没有报告通道，含不支持节点时仍拒绝整个更新，避免静默应用部分来源。多来源应用使用 `ApplyUISubscriptionNodes` 按来源维护所有权。`MergeUIConfigNodes(current, incoming)` 仍保留原兼容绑定，新来源不通过它覆盖整份配置。

行为核对参考 Throne `dev` 的固定提交 [`48273be2870fd2c81059628ff2cc439ac711808e`](https://github.com/throneproj/Throne/tree/48273be2870fd2c81059628ff2cc439ac711808e)：[SubscriptionParser.cpp](https://github.com/throneproj/Throne/blob/48273be2870fd2c81059628ff2cc439ac711808e/src/configs/sub/SubscriptionParser.cpp#L267) 识别 `outbounds` / `endpoints` 并分别遍历代理，跳过基础设施类型；[Protocols.cpp](https://github.com/throneproj/Throne/blob/48273be2870fd2c81059628ff2cc439ac711808e/src/configs/common/Protocols.cpp#L95) 包含 WireGuard / MASQUE 的解析能力。B-box 将节点写入选中配置，由本仓库独立实现，未复制 Throne 代码或引入其依赖，无新增许可归属。

[ui_nodes_subscription_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_nodes_subscription_test.go) 和 [ui_nodes_subscription_utls_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_nodes_subscription_utls_test.go) 覆盖配置设置保留、分享 URI/Base64/sing-box/Clash/SIP008/wg-quick、严格拒绝无效更新及 Plain/Base64 中的未知 URI 协议、Clash 协议字段结构检查、Plain/Base64/Clash 混合 KCP 的明确跳过报告及修复后清空报告、被跳过节点的 detour 不改绑保留或同批同名节点、VMess 拒绝名称来自内层 JSON、46 条脱敏混合链接（包含 7 条 XHTTP）全部导入的完整核心校验、组循环清理与合法 detour 成员保留、本地/来源重名及 detour、重复更新、双来源更新隔离、来源移除转本地、WireGuard/MASQUE 端点及元数据不改变端点格式。脱敏混合样例含 REALITY，使用 `with_xhttp,with_utls` 在统一工作流的发货核心协议步骤运行，通用来源报告用例也在无该标签的基础检查运行。测试源码及静态检查不代表真实订阅网络已经验收。

`GetUIDefaultConfig` 提供无账号的合法 sing-box 模板：proxy 默认包含 auto，auto 在未添加节点时使用 direct。模板显式使用 `certificate.store: "mozilla"`，以当前固定核心内置的可信 CA 校验 HTTPS，避免旧 Android 系统证书库无法验证当前公共证书链；仍检查链、域名及有效期。机制与可信库范围见同版本的 [官方证书配置](https://github.com/SagerNet/sing-box/blob/21ce047e1941eddc15f3bb99e77f99f3163a1f05/docs/configuration/certificate/index.md)。配置可显式选择 `system` / `chrome` / `none` 或增加自有 PEM 证书；没有改变这些原生选项的语义。已有文件的保留规则见 [应用配置流程](app.md#配置服务应用与备份)。

`AddUIConfigNodes` / `ApplyUISubscriptionNodes` 的 `defaultProfile=true` 在添加、导入或刷新节点时，只要受内置默认模板管理的 auto/urltest 组中存在合法代理成员，就移除所有指向 direct 出站的兜底成员，保留代理成员顺序；已有 direct 与代理混合成员、没有新增节点的重复导入同样清理。按实际出站类型识别 direct，direct 出站本身及 DNS/路由引用保留；没有合法代理成员时保留兜底，既有代理可通过其他合法分组拨号但不能形成回到 auto 的循环。读取配置和启动服务不执行此清理。`RemoveUIConfigNodes` 使用同一模板判定，在删除最后一个节点时恢复配置中已有 direct。其他组、非模板本地配置及已有远端配置保留明确声明的 direct 成员，缺少合法成员时仍拒绝删除；证书设置和其他根级配置保留。默认配置的显示及配置卡片布局由 [Flutter 配置页](flclash.md#导航与交互约定) 维护。

### 远程规则集手动更新

[ui_rule_set.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_rule_set.go) 的 `CommandServer.NewUIRuleSetUpdateTask(tag)` 绑定当前运行实例中已有的 remote 规则集，拒绝停服、重载准入及 local/inline 条目。任务创建后开始更新，`Run` 单次等待结果，`Close` 取消下载，`Join` 等待下载、解析、缓存提交和回调退出；服务重载、停止及 CommandServer 关闭均先取消并等待这些任务，再销毁实例。Android 的配置与会话校验见 [应用说明](app.md#配置服务应用与备份)。

[rule_set_remote.go](https://github.com/giturass/sing-box/blob/b-box/route/rule/rule_set_remote.go) 的 `RemoteRuleSet.Update` 复用该规则集原有的 HTTP transport、ETag、source/binary 解析、语义校验、缓存及更新回调，与自动更新串行。新内容通过解析和语义校验后，先成功保存启用的缓存，再发布运行规则；下载、解析或缓存保存失败保留原规则、ETag 和更新时间。304 保留原内容并更新检查时间，缓存写入失败返回错误。手动更新不修改配置 JSON，也不重置自动更新调度。

### 节点分享

`ShareUIConfigNodes(config, tags)` 从所选配置的 `outbounds` 和 `endpoints` 读取代理节点，按传入标签的顺序返回各节点的可用分享链接及完整节点 JSON 数组。当前可生成 SIP002 Shadowsocks、v2rayN VMess、VLESS、Trojan、Hysteria、Hysteria2、TUIC、AnyTLS、SOCKS、Naive 和单对端 WireGuard 的常见链接。核心重新解析生成的链接并比较 sing-box 选项。证书路径、配置内的拨号依赖和无法在 URI 中表达的选项会使该节点使用 JSON 分享。JSON 保留节点的配置内引用，接收端若要使用该节点，仍需有对应的配置或文件。[核心实现](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_nodes_share.go) · [编码与回读回归](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_nodes_share_test.go) · [Shadowsocks SIP002](https://shadowsocks.org/doc/sip002.html) · [Hysteria 2 URI](https://v2.hysteria.network/docs/developers/URI-Scheme/)

### VMess 外部节点的 auto 加密

行为参考 [MiChongs/sing-box 修复提交 `22c9be74053d383baa831ccd7ea11c3a65bb2c29`](https://github.com/MiChongs/sing-box/commit/22c9be74053d383baa831ccd7ea11c3a65bb2c29) 的 [VMess 订阅加密解析](https://github.com/MiChongs/sing-box/blob/22c9be74053d383baa831ccd7ea11c3a65bb2c29/provider/parser/vmess.go)。当前官方核心的 [VMess 出站](https://github.com/SagerNet/sing-box/blob/21ce047e1941eddc15f3bb99e77f99f3163a1f05/protocol/vmess/outbound.go) 在启用 TLS 时将 `security: "auto"` 改为 `zero`，与外部节点来源所表达的自动 AEAD 加密不同。

[uiNodeVMessNode](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_nodes_scheme.go) 在 Clash `cipher`、VMess Base64 JSON 的 `scy` 及 VMess URI 的 `encryption` 为 `auto` 或缺省时，按当前固定 [sing-vmess 的 `AutoSecurityType`](https://github.com/SagerNet/sing-vmess/blob/f97239c0f17eb5f86b032be7631c423fd543227b/protocol.go#L137) 写入明确的 `aes-128-gcm` 或 `chacha20-poly1305`，有无 TLS 使用同一规则。显式 `none`、`zero` 和其他受支持 cipher 保留；原生 sing-box JSON 的 `security` 不经过此转换，继续使用核心原有语义。已有节点通过重新导入或刷新对应订阅来源获得修复，不批量改写已有配置。

[ui_nodes_vmess_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_nodes_vmess_test.go) 覆盖上述导入格式、TLS 开关、显式 cipher、原生 JSON 保留及订阅应用后的配置校验。该文件由统一工作流的基础 `^TestUI` 和发货协议 `^TestUINode` 检查运行；测试源码的存在不代表当前源码已通过 Actions 或外部服务互通验收。

### 配置分组与停服选择

[ui_groups.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_groups.go) 的 `GetUIConfigGroups(config)` 使用当前核心的配置解码器读取 selector/urltest，按配置顺序返回与运行时相同的 `OutboundGroupIterator`，成员保留原生协议类型，包含 direct、嵌套组及端点。selector 的选中项按当前核心顺序取合法缓存、显式 default 或首个成员；没有运行内核时，自动组的选中项和所有成员的延迟保持未知，不虚构测速结果。未被分组引用的出站不额外组成虚拟节点组。

`SelectUIConfigGroup(config, group, tag)` 检查完整配置、手动组及成员后，以单次 bbolt 事务只写入核心的 `selected` 缓存。路径与 libbox 服务一致，使用工作目录及 `experimental.cache_file.path`，命名空间沿用 `cache_id` 的 `0x00 + ID` bucket；不修改其他组、DNS、规则集等缓存，不清空或重建损坏文件。读取只打开已有文件，缺少文件时使用配置默认选择；锁定或损坏报错。两项绑定仅供本机停服路径调用，Android 在配置及启动快照锁内确认状态及修订，见 [应用说明](app.md#配置服务应用与备份)。

当前上游 [`box.go`](https://github.com/SagerNet/sing-box/blob/21ce047e1941eddc15f3bb99e77f99f3163a1f05/box.go) 在提供平台日志写入器时总是启用缓存，Android daemon 的启动路径提供该写入器，因此未声明或关闭 `cache_file.enabled` 也需使用同一缓存。上游 [`selector.go`](https://github.com/SagerNet/sing-box/blob/21ce047e1941eddc15f3bb99e77f99f3163a1f05/protocol/group/selector.go) 启动时先读取缓存再读取 default；停服选择直接保存该缓存，启动无需改写配置或补发选择命令。

[ui_groups_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_groups_test.go) 覆盖分组成员、未命名节点的实际标签、重复出站/端点标签拒绝、默认及缓存选择、缓存路径/命名空间隔离、自动组和失效成员拒绝、缓存锁定/损坏保留，以及启动 selector 读取停服选择。启动夹具按测试进程的 UID/GID 配置文件管理上下文，对应 Android 的 libbox `Setup`，不修改生产属主设置。统一工作流的 `TestUI` 入口安装并运行这些扩展；实际运行结果见 [应用验证记录](app.md#当前验证记录)。

### XHTTP 与 VLESS Encryption

协议源码移植自 [MiChongs/sing-box](https://github.com/MiChongs/sing-box/tree/f88982450a13a818f680de884663fa914798e84a) 的固定提交 `f88982450a13a818f680de884663fa914798e84a`，该分支以 reF1nd/sing-box 为基础，协议行为参考 [Xray-core v26.9.30](https://github.com/XTLS/Xray-core/tree/b26a91de4f3294e26a0ad0a970b81a386a41f789)。B-box 核心继续以官方 `v1.15.0-alpha.16` 为基础，只加入相关 option、传输、加密及 TLS 适配，不使用参考分支的 Provider 或其他协议扩展。[来源清单](https://github.com/giturass/sing-box/blob/b-box/.b-box/xhttp/manifest.json) 记录移植时的原始和本地文件哈希；源码和集成改动在核心分支的 [XHTTP 实现](https://github.com/giturass/sing-box/tree/b-box/transport/v2rayxhttp) 中，标准 Android AAR 启用 `with_xhttp`，HTTP/3 另使用现有 `with_quic`。没有新增 gomobile 导出接口。

`transport.type` 为 `xhttp`，与 VLESS、VMess、Trojan 等已有 V2Ray 传输层协议配合使用；同时提供入站和出站。支持 HTTP/1.1、HTTP/2、HTTP/3，模式为 `auto`、`packet-up`、`stream-up`、`stream-one`。明文默认 HTTP/1.1，REALITY 使用 HTTP/2，TLS 的 ALPN 仅为 `h3` 时使用 HTTP/3，仅为 `http/1.1` 时使用 HTTP/1.1，其余使用 HTTP/2。`auto` 在 REALITY 下选择 `stream-one`（上下行分离时为 `stream-up`），其他情况选择 `packet-up`。

核心 JSON 将 XHTTP 字段直接放在 `transport` 中：`host`、`path`、`mode`、`headers`、填充/会话/序号/上行混淆选项、`xmux`、`download_settings` 及 QUIC 参数，具体字段由 [v2rayxhttp.go](https://github.com/giturass/sing-box/blob/b-box/option/v2rayxhttp.go) 定义。范围值接受整数或 `"最小值-最大值"`。`download_settings` 的 XHTTP 参数不从上行继承，应显式提供；服务器地址和端口分别回退到上行，支持只指定下行端口。HTTP/3 忽略 uTLS 指纹，使用标准 TLS，同时保留 SNI、证书验证与当前核心支持的 ECH 设置；不增加参考分支独有的 TLS 字段。

VLESS 出站新增 `encryption`，入站新增 `decryption`，空值或 `none` 保持原 VLESS 行为。加密方式为 `mlkem768x25519plus`，外观支持 `native`、`xorpub`、`random`；客户端使用 `0rtt` 或 `1rtt`，服务端使用票据有效期（如 `600s`、`300-600s` 或禁用复用的 `0s`），随后为可选填充和服务端提供的密钥参数。加密层使用 ML-KEM-768 与 X25519 混合握手，支持 X25519 或 ML-KEM-768 服务端认证、0-RTT 票据和重放拒绝。启用加密后 `xtls-rprx-vision` 可与 XHTTP、WebSocket 等传输配合，不要求外层 TLS；未启用加密时沿用原 Vision 的 TLS/REALITY 要求。

例如服务器提供加密参数后，可在已有配置的 `outbounds` 中添加下列节点（占位值必须替换，不是可直接连接的账号）：

```json
{
  "type": "vless",
  "tag": "xhttp-vless",
  "server": "example.com",
  "server_port": 443,
  "uuid": "服务器提供的 UUID",
  "encryption": "mlkem768x25519plus.native.0rtt.服务器提供的客户端密钥",
  "flow": "xtls-rprx-vision",
  "tls": { "enabled": true, "server_name": "example.com" },
  "transport": { "type": "xhttp", "path": "/xhttp", "mode": "auto" }
}
```

节点分享链接识别 `type=xhttp` 和 `type=splithttp`（保存为 `xhttp`）、`host`、`path`、`mode` 与 `extra`；Clash 节点支持 `network: xhttp/splithttp` 和 `xhttp-opts`，VLESS 的 `encryption` 按原值保存，大小写不会改变密钥。Xray/Clash 的 XHTTP 设置转换为核心选项，再统一解码和构造校验；不支持的额外设置明确报告，非法模式、范围或加密参数不能作为可忽略节点静默保存。sing-box JSON 节点直接保留原生字段。所有导入仍只提取节点，保存前检查完整配置，更新只替换对应来源节点。

[XHTTP 传输测试](https://github.com/giturass/sing-box/tree/b-box/transport/v2rayxhttp) 覆盖各模式、真实 HTTP/1.1/2/3 传输、上下行分离、连接复用、取消/关闭/期限、混淆及证书拒绝；[加密测试](https://github.com/giturass/sing-box/blob/b-box/protocol/vless/encryption/encryption_test.go) 覆盖认证/握手、0-RTT、票据过期、重放和 Vision。节点解析、实际 Android AAR 的配置及来源回归由统一测试工作流运行。这些回归及源码来源不代替与外部 Xray 服务的互通或 ARM64 实机验收，实际运行结果见 [应用验证记录](app.md#当前验证记录)。

HTTP/1.1 stream-up 的 POST 结束后，隧道读取可能遇到 Go 的 [http.ErrBodyReadAfterClose](https://github.com/golang/go/blob/go1.27.4/src/net/http/transfer.go#L845)。XHTTP 用 `errors.Is` 将该标准错误及其包装链归类为正常关闭，保留原始错误与消息；同文案普通错误不匹配。分类回归覆盖直接/包装值和同文案反例，现有各 HTTP 版本的 E2E 关闭断言保持原语义。

移植保留 MiChongs/sing-box 的 GPL-3.0-or-later 许可及 Xray-core 的 MPL-2.0 来源；原始许可随应用打包并通过许可证页展示：[MiChongs/sing-box](flutter/assets/licenses/michongs-sing-box-LICENSE)、[Xray-core](flutter/assets/licenses/xray-core-LICENSE)。

### Cloudflare WARP MASQUE

B-box 的 WARP 注册支持选择 MASQUE 或 WireGuard：MASQUE 保存为 `outbounds` 中的 `type: "masque"`，WireGuard 使用上游原生 `endpoints` 中的 `type: "wireguard"`。新增 MASQUE 出站复用当前上游 MASQUE 的 IP 栈、TCP/UDP/ICMP、路由、代理组和网络切换生命周期。上游 `masque-client` / `masque-server` 继续使用标准 CONNECT-IP。WARP MASQUE 使用自己的 `cf-connect-ip` 握手和注册时分配的地址；只将普通 MASQUE 端点改为 WARP 服务器并不能完成认证。

注册与传输核对 Throne 固定提交 [`48273be2870fd2c81059628ff2cc439ac711808e`](https://github.com/throneproj/Throne/tree/48273be2870fd2c81059628ff2cc439ac711808e) 的 [注册流程](https://github.com/throneproj/Throne/blob/48273be2870fd2c81059628ff2cc439ac711808e/core/internal/warp/register.go)、[API 请求](https://github.com/throneproj/Throne/blob/48273be2870fd2c81059628ff2cc439ac711808e/core/internal/warp/api.go)、[WireGuard 配置](https://github.com/throneproj/Throne/blob/48273be2870fd2c81059628ff2cc439ac711808e/src/configs/outbounds/wireguard.cpp)、[MASQUE 配置](https://github.com/throneproj/Throne/blob/48273be2870fd2c81059628ff2cc439ac711808e/src/configs/outbounds/masque.cpp)，以及其 `core/go.mod` 固定的 [throneproj/sing-box `183cf759ed909d9200d2baccab233f3221d034b1`](https://github.com/throneproj/sing-box/tree/183cf759ed909d9200d2baccab233f3221d034b1/transport/warpmasque)。传输范围同时参考 [Cloudflare 官方网络要求](https://developers.cloudflare.com/cloudflare-one/team-and-resources/devices/cloudflare-one-client/deployment/firewall/#masque)。B-box 独立实现所需行为，继续使用官方核心及其已有 TLS、QUIC、HTTP/2、WireGuard 和 IP 栈，不替换整个核心或引入 Throne 的运行时依赖；既有 MASQUE 节点仍保存在 `outbounds`。

[ui_warp.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_warp.go) 的 `NewUIWARPRegistrationTask` 用于本机停服时的设备网络；运行中的 `CommandServer.NewUIWARPRegistrationTask` 使用当前服务路由及既有取消/退出等待边界，不在路由失败后回退直连。两个注册绑定只返回可追加的单节点 JSON，不返回 token、设备 ID 或许可证；同一任务只能调用其中一个绑定一次。任务总时限为 45 秒，响应上限各为 1 MiB，`Close` 取消在途请求，禁止重定向及自动重试非幂等注册。API 错误不包含响应正文或凭据。完整成功响应在取消边界仍返回节点，供 Android 保留待保存项；配置提交继续由调用方复核取消、会话、所选配置与修订。

`Register(name, httpVersion)` 保留 MASQUE 兼容绑定：先向 `https://api.cloudflareclient.com/v0a4471/reg` POST Curve25519/WireGuard 注册，再以返回的 Bearer token PATCH 同一设备为 P-256/secp256r1 MASQUE。`RegisterWireGuard(name)` 只执行初始 POST，直接保留同次注册的 Curve25519 私钥和 WireGuard 响应，不再 PATCH 为 MASQUE。

#### WireGuard 注册端点

WireGuard 输出结构核对当前核心 [`v1.15.0-alpha.16` 的选项](https://github.com/SagerNet/sing-box/blob/21ce047e1941eddc15f3bb99e77f99f3163a1f05/option/wireguard.go)及[端点文档](https://github.com/SagerNet/sing-box/blob/21ce047e1941eddc15f3bb99e77f99f3163a1f05/docs/configuration/endpoint/wireguard.md)。`AddUIConfigNodes` 将注册结果追加到当前所选配置的 `endpoints`，标记为本地节点，并加入可用的 selector/urltest；配置的 DNS、路由、入站、既有端点及分组选择保持原值。接口地址至少一种地址族有效，peer 公钥必须是 Base64 编码的非零 32 字节公钥，`client_id` 必须解码为三个字节；无效响应拒绝生成节点。

| 字段 | 注册结果 |
| --- | --- |
| `type` / `tag` | `wireguard` 与用户输入的节点名称 |
| `address` | 注册接口分配的 IPv4 `/32`、IPv6 `/128` 地址 |
| `private_key` | 同次 POST 使用的 Curve25519 私钥，按 WireGuard 规则 clamp 后保存为 Base64 原始 32 字节 |
| `peers[0].address` / `port` | 注册响应首个 peer 的 `endpoint.host`；缺失时依次使用 `endpoint.v4`、`endpoint.v6`，全部缺失时沿用 Throne 的 `engage.cloudflareclient.com:2408`。拆分主机和端口，IPv6 不保存方括号；已提供但无效的地址或端口拒绝保存 |
| `peers[0].public_key` | 同次注册返回的 WireGuard peer 公钥 |
| `peers[0].allowed_ips` | `0.0.0.0/0` 和 `::/0`，允许被路由至该节点的流量通过隧道 |
| `peers[0].reserved` | 注册节点将 `config.client_id` Base64 解码为三个 JSON 整数字节，保留 `0`–`255` 的值；标准核心格式化可将字节序列规范化为 Base64 字符串，两种表示均按同一字节值解码 |
| `mtu` | `1280`，不申请系统 WireGuard 接口 |

#### MASQUE 出站

注册节点使用 Throne 的 `162.159.198.2:443`：注册接口返回的 `.1` 在 TCP 上是普通 CDN 边缘，不能用于 HTTP/2 MASQUE。注册后的地址、客户端私钥和对端公钥来自同一次账号注册；写入目标与修订、服务应用和失败重试由 [Android 注册流程](app.md#配置服务应用与备份) 维护。

| 字段 | 作用 |
| --- | --- |
| `server` / `server_port` | 当前网络可用的 WARP MASQUE 服务地址，端口默认 `443`；IPv6 地址不加方括号 |
| `private_key` | 已注册 MASQUE 设备的 ECDSA P-256 私钥；支持 PEM、Base64 DER，SEC1 或 PKCS#8 |
| `peer_public_key` | 同一注册结果中的服务端 ECDSA P-256 公钥；支持 PEM 或 Base64 DER SubjectPublicKeyInfo |
| `address` | 同一注册结果的隧道地址，IPv4 使用 `/32`、IPv6 使用 `/128`；每种地址族最多一个，至少一个 |
| `tls` | 使用当前核心的 TLS 选项，须启用；省略整个 `tls` 时默认 SNI 为 `consumer-masque.cloudflareclient.com`，显式 `tls` 沿用核心的 SNI 规则。自定义 SNI 或 `insecure` 仍校验注册公钥；客户端证书/密钥由 `private_key` 派生，拒绝 REALITY、外部客户端证书和与 `peer_public_key` 冲突的证书/固定公钥设置 |
| `http_version` | `0`（默认）或 `3` 优先 QUIC/HTTP/3（UDP），失败后回退 TLS/HTTP/2（TCP）；`2` 仅使用 HTTP/2 |
| `disable_version_fallback` | 禁止传输回退，默认关闭；无 QUIC 的构建在允许回退时使用 HTTP/2 |
| `version` / `server_name` | 兼容先前 B-box 配置；显式 `version` 固定原传输，`server_name` 映射到 TLS SNI，与新字段冲突时拒绝 |
| `mtu` | IP 栈 MTU，默认 `1280`，有效范围 `1280`–`65535` |
| HTTP/2 / QUIC 字段 | 复用当前核心的 `HTTP2Options` / `QUICOptions`；HTTP/3 默认初始包大小 `1242`，启用 datagram |
| 通用拨号字段 | 使用 sing-box 原生 `detour`、`bind_interface`、`domain_resolver` 等，沿用 Android socket 保护 |

可直接通过 [工具页 WARP 注册](flclash.md#配置页与内核差异) 生成节点；已有账号也可填写 [warp-masque.json](examples/warp-masque.json) 后导入。示例的 `2001:db8::2/128` 是文档地址，须替换为注册结果；没有 IPv6 隧道地址时删除该项。usque 配置的 `private_key` 对应这里的 `private_key`，`endpoint_pub_key` 对应 `peer_public_key`，`ipv4` / `ipv6` 加上主机前缀长度后填入 `address`。HTTP/3 和 HTTP/2 使用同一组 MASQUE 设备凭据；WireGuard 的 Curve25519 私钥和 peer key 不能用于这个出站。

每次 TLS 握手使用已注册的私钥签发临时客户端证书；证书更新不替换注册私钥。服务端证书以注册公钥固定校验，缺少公钥、密钥格式错误、重复地址族和失败的 CONNECT 都返回错误。HTTP/3 使用核心受保护的非连接 UDP socket，保留 detour、DNS 和 QUIC 的原生 UDP 能力；发送 WARP 旧 datagram setting，在服务端未声明 extended CONNECT 时仍完成 `cf-connect-ip`：quic-go 0.66 的请求流在发送 extended CONNECT 前也检查对端设置，[b_box_warp_http3.go](https://github.com/giturass/sing-box/blob/b-box/transport/masque/b_box_warp_http3.go) 确认 datagram 设置后将这条隧道独占连接收到的设置标为已启用。握手后读取并丢弃有界控制 capsule，datagram 容量为 QUIC packet number 预留四字节。HTTP/2 接受 `h2` 或空 ALPN，使用普通 CONNECT 和 WARP 专用头，capsule 内直接传 IP 数据，不添加 HTTP/3 的 context ID。允许回退时 HTTP/3 握手最多等待五秒再尝试 HTTP/2，成功传输用于后续重连；握手期限不会取消已建立的隧道。

注册地址在认证完成后配置给 IP 栈，拨号等待就绪，不等待 WARP 不发送的 `ADDRESS_ASSIGN`；普通 MASQUE 仍保留地址请求/分配。取消握手、停服和网络切换会关闭旧 TCP/QUIC 连接，已成功打开的隧道不被握手期限结束取消；重连沿用上游的退避与服务生命周期。网络切换取消会话时立即撤销其就绪状态，此后的拨号等待新隧道认证完成，不把首批报文写入已取消的旧隧道；上游客户端在重连循环回收旧会话前仍报告就绪，该修正由同一补丁维护，标准 MASQUE 端点同样生效。

`masque` 出站由出站注册表创建，IP 栈在初始化阶段建立，重连循环在启动后阶段开始。上游自 `v1.15.0-alpha.14` 起将带端点标记的出站交给端点管理器：出站管理器只为它转发 Start 阶段，端点管理器只驱动自己注册表创建的端点。[b_box_outbound.go](https://github.com/giturass/sing-box/blob/b-box/protocol/masque/b_box_outbound.go) 因此返回隐藏该标记的包装，使出站管理器继续驱动全部启动阶段；路由、流量判定和网络切换接口仍由被包装的客户端提供。

选项、出站和传输在核心分支的 [MASQUE 实现](https://github.com/giturass/sing-box/tree/b-box/transport/masque) 中，注册扩展与其他 `ui_*.go` 同在核心子模块，使统一测试、Android smoke 和 ARM64 Release 使用同一实现；正式 libbox 构建已有 `with_quic`。

[注册回归](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_warp_test.go) 使用本地 API 替身检查 MASQUE 两阶段与 WireGuard 单阶段注册、已注册私钥对应关系、地址和 reserved 字节、API peer 地址及缺省地址、WireGuard 端点追加/代理组/本地标记/重复保存、完整配置校验、错误状态/非法响应、响应上限、重定向拒绝、关闭取消及完整响应在取消边界的保留；[传输回归](https://github.com/giturass/sing-box/blob/b-box/transport/masque/b_box_warp_test.go) 与 [HTTP/3 回归](https://github.com/giturass/sing-box/blob/b-box/transport/masque/b_box_warp_http3_test.go) 检查握手、公钥固定、空 ALPN、传输回退、报文、失败/取消与重连，以及网络重置后拨号等待替换隧道；[ui_masque_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_masque_test.go) 检查配置/格式化及真实 IP 栈经 selector 传输 UDP 和网络重置。Android 配置绑定与节点持久化回归由 [应用文档](app.md#android-仪器测试) 维护。实际运行记录维护在 [app.md](app.md#当前验证记录)；本地模拟服务不代表 Cloudflare 真实网络或注册流程已经验收。

### 运行时内存

`ReadUIRuntimeMemory` 返回 `UIRuntimeMemory`，包含总量、在用/空闲堆、栈、其他运行时内存及 goroutine 数；总量为 `Sys - HeapReleased`。`CollectUIRuntimeMemory` 调用 `debug.FreeOSMemory`。Android 的 `BoxDashboard` 将这些值与同进程 RSS 结合显示；它们不是独立核心进程的系统内存统计。

### HTTP 与 WebDAV

`UIHTTPResponse` 保留 `Status` 与 `Content`，不修改上游 `HTTPRequest.Execute` 的行为。

- `UIWebDAVRequest` 支持 GET、PUT、OPTIONS、MKCOL，使用上游 HTTP 客户端的证书库和 Modern TLS，完整读取请求/响应，不设固定容量或下载时限。
- WebDAV 不跨源转发凭据和正文，不接受 HTTPS 降级；会改变请求方法的重定向交回调用方判断，防止把失败写入报告为成功。
- `UIHTTPGet` 用于匿名 Release 元数据 GET；`UIHTTPGetWithTimeout` 接受可表示为 Go duration 的正整数毫秒，`-1` 不增加期限，响应不设固定容量上限。调用方可传入剩余时限，让一轮查询共享期限。Android 使用同一任务的 `UIHTTPTask.GetWithTimeout`（绑定 `task.getWithTimeout`），使协程取消立即关闭正在等待的请求；静态绑定保留兼容。元数据允许访问重定向后的资产地址，剥离凭据头且禁止 HTTPS 降级。版本查询调度与缓存见 [app.md](app.md#应用版本与应用内更新)。
- `UIHTTPTask.DownloadFile`（绑定 `task.downloadFile`）使用相同 HTTP 客户端和 Modern TLS，以匿名 HTTPS 下载 APK；跨源重定向继续要求 HTTPS，不携带认证或 Cookie。调用方给出已确认大小和私有绝对路径，文件以独占方式创建为 `0600`，不覆盖已存在的文件。64 KiB 缓冲流式写入并报告实际存储进度，最多读取预期大小加一字节以拒绝超长响应；声明大小、实际大小、响应状态或写入失败均删除暂存文件，`Close` 同时中止等待响应头和正文。完成同步写入后返回 `UIHTTPDownloadResult` 的 `Status`、`Size`、`Digest`（SHA-256），不将完整 APK 经绑定或 Dart 传递；Android 的 APK 身份/签名验证由 [应用内更新](app.md#应用版本与应用内更新) 维护。
- `UIProfileGet` 下载订阅原始文本，完整读取实际响应及 gzip 解压后的内容，不设固定容量或总时限；节点解析及按来源配置合并由上述 `ApplyUISubscriptionNodes` 完成。保留 SFA User-Agent、URL 认证、证书库及 Modern TLS；非 HTTP 200 只报告状态并关闭正文。重定向检测重复的 URL 与方法，不按固定次数拒绝。
- Android 订阅/WebDAV 使用 `NewUIHTTPTask` 的 `ProfileGet` / `WebDAVRequest`；协程取消立即调用 `Close`，使正在等待响应头、正文或 TLS 握手的阻塞绑定退出。原静态绑定保留兼容。没有 B-box 的固定 TLS 握手期限；调用方期限与取消继续生效。

[ui_profile_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_profile_test.go)、[ui_http_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_http_test.go) 和 [ui_download_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_download_test.go) 覆盖订阅认证/重定向、超过原容量的声明长度/分块/gzip 正文、WebDAV 大文件、等待响应头/正文时的取消、调用方期限、错误响应不读正文、APK 流式摘要/进度、大小不匹配和失败清理、独占文件创建，以及非法地址和重定向循环；通过统一测试工作流的 `TestUI` 入口运行。

这些接口不使用下述 `UIEgressProbe` 路由注入。需要查询当前 sing-box 出口时必须走探测接口，不能用一般 HTTP 请求替代。

### 出口 IP 和质量查询传输

`NewUIDirectEgressProbe` 创建设备当前网络上的探测；Android 桥接只在本地服务停止时使用它。`CommandServer.NewUIEgressProbe` 绑定当前服务实例，经 `RouteConnectionEx` 和 `b-box-dashboard` 入站上下文使用 sing-box 路由，服务更换后拒绝旧实例请求。这里的入站上下文不是新增配置监听器。

服务持有自身的路由探测集合，创建探测与停服/重载共用生命周期锁。[服务生命周期实现](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/command_server.go) 在关闭核心之前取消这些探测，并等待已登记的 `RouteConnectionEx` 调用退出；探测关闭后不再允许 HTTP 客户端登记新的异步路由调用。这样，已经通过实例检查但尚未进入 DNS/拨号的请求不会在核心关闭后继续访问它。普通 `Close` 发出取消后快速返回，探测在路由退出后才从服务集合移除，因此后台停服仍会等待已经由界面取消的请求，不依赖 Flutter 收到状态通知后的清理时序。

探测与脚本使用同一 [uiRouteLifecycle](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_route.go)。停止先关闭路由准入并取消，随后停止处理引擎、等待已登记调用退出，最后关闭核心；脚本显式 `policy` 的 `DialContext` 也在此边界内。取消后才成功返回的连接立即关闭。[ui_route_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_route_test.go) 检查路由/指定出站退出等待、关闭与登记竞争，以及迟到拨号结果。

`UIEgressProbe` 提供：

- `LookupOutboundIP`：对八个来源错峰竞速，间隔 800 毫秒，不设置固定总时限、并发名额或响应容量上限；每个 HTTP 200 响应先按对应来源解析并校验公网 IP 与国家字段，首个完整解析成功的结果才取消其余请求。解析失败立即继续其他来源，未结束的来源不阻塞后续来源启动。国家字段允许空字符串表示未知。返回 IP、地理信息、来源与查询时间。
- `Get`：供 Flutter 质量查询使用，保留 HTTP 状态及完整正文，调用方可指定可表示的正整数毫秒期限，`-1` 不增加期限；两种查询的重定向都检测循环，不按固定次数拒绝。
- `Close`：取消本次探测的请求和等待中的连接。每个请求独立持有连接与截止时间，不将 IP 竞速连接复用于后续质量查询。

两种探测共用 libbox TLS 证书库；运行中的路由查询失败不能回退到设备网络。远程会话不提供本机出口探测。FlClash 来源、分批质量查询、缓存和界面刷新规则见 [flclash.md](flclash.md)；其中质量解析与缓存主要在 Dart/Android 层，不能将它们误记为 Go 核心补丁。

[ui_egress_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_egress_test.go) 用可控的路由退出时机检查探测关闭和服务关闭：取消必须传到请求，普通取消快速返回，停服须等仍在退出的路由结束，关闭中的探测拒绝后续请求；统一测试工作流另以 Go race detector 运行路由、出口探测、HTTP 任务和订阅回归。实际运行按 [应用验证记录](app.md#验证与历史记录) 中的源码 SHA 区分。

### 局域网代理

`ReadUILANProxyListeners` 解析配置及设备接口地址，返回每个 mixed/http/socks 入站的监听地址、端口、接口限制、认证/TLS 标志及可复制端点。省略 listen 按当前上游 TCP 实现解释为 `127.0.0.1`；通配地址转换为设备实际 IPv4/IPv6 地址并遵守 `bind_interface`。端口 0 和独立网络命名空间的监听不作为可用端点展示，IPv6 端点使用方括号。

`SetUILANProxyEnabled` 在回环与通配监听之间切换，开启时保留既有显式局域网地址。保留各入站的端口、tag、认证、TLS、接口限制和配置中的路由。无代理入站且要求开启时，必须提供合法端口；检查配置内端口占用，使用不冲突的 `b-box-lan` tag 新增 mixed 入站。不引入 Mihomo 的全局 `allow-lan` 或 `mixed-port`。

该绑定只返回变换后的 JSON，不负责保存和启动服务。Android 调用方必须继续执行内容修订检查、完整 `Libbox.checkConfig`、原子写入、服务应用及失败恢复；运行时复制端点使用已成功启动的配置快照。

### HTTP/HTTPS 请求调试

[httpdebug/](https://github.com/giturass/sing-box/tree/b-box/experimental/httpdebug) 在 sing-box 已选定路由后记录 HTTP、普通 TCP 以及配置允许解密的 HTTPS/TLS/HTTP/3 流。请求记录、[MITM](#独立-mitm-配置)、[HTTP 改写](#json-配置中的-http-改写)和[脚本](#独立脚本与-cron)分别控制；没有另开代理监听端口。手动抓包设置 version 3 含 `packages`、`ports`、`bodyLimit`、`extractHosts` 和默认关闭的 `rawTCP`，不含解密域名、证书、规则或脚本。`rawTCP` 在所选端口/应用范围记录非 HTTP 明文 TCP，不自动开启 TLS 解密。

[路由钩子](https://github.com/giturass/sing-box/blob/b-box/route/b_box_httpdebug.go) 将嗅探结果仅用于接管选择。转发继续调用原选定出站的 `ConnectionHandler` 或原连接管理器，保留原目的地址、解析结果、网络策略、TLS 分片、规则、代理组和应用归属。需要 HTTP/TLS 探测的 CONNECT/SOCKS 候选隧道先通过核心握手成功接口响应客户端，再等待请求或 ClientHello；这些客户端可能等待成功回复才发送请求，所以离线 Map Local/脚本 Mock 与保留所有源站建连失败码不能同时成立。默认不探测 SSH、SMTP、MySQL 等服务器先发的未知协议端口，直接保留原路由握手及错误；显式端口或 host:port 属于用户选择探测范围。需要观察的流通过普通 stream 路径处理；未命中流保留嗅探读到的所有字节继续原路由。

普通 TCP 路由及抓包嗅探的预读使用 [httpdebug_cache.go](https://github.com/giturass/sing-box/blob/b-box/route/b_box_httpdebug_cache.go)，缓存读取、转交和释放与关闭使用同一互斥锁；阻塞网络读写及底层关闭在锁外，停服仍可中断。预读字节按原顺序回放，保留跟踪器、流量计数和半关闭接口。

HTTP 转发保留 Host、原始查询参数、重复响应头和客户端提供的 Forwarded/X-Forwarded 字段。正文边转发边保存前缀，不因存储限额截断实际传输；SSE 立即刷新。请求/响应 trailers 单独保存；并发 HTTP/2 和 HTTP/3 流独立记录，取消保留已收到的正文及未完成标志。HTTP/3 通过原选定 UDP 出站建立 QUIC，客户端与上游分别校验/协商 TLS，复用相同的 HTTP 录制、改写、脚本及 HAR 路径；映射到其他目标仍由 sing-box 路由，可使用 HTTP/1.1/2 出站。

HTTP/3 入站和上游 UDP 由独立生命周期管理；停服先尝试发送 QUIC `CONNECTION_CLOSE`，上游原出站管道封闭写方向，等待处理器完成当前物理 UDP 转发并回调 `onClose` 后再取消路由。仅关闭阶段允许一秒写入宽限，写入 deadline 与直接取消/关闭底层 socket 的看门狗防止阻塞；待拨号和待握手仍立即响应取消，不增加运行中握手或流的固定期限。

[WebSocket 引擎](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/websocket.go) 处理标准 HTTP/1.1 Upgrade 的 WS/WSS。握手保留为 HTTP 记录，文本/二进制 data message 独立保存为 `WebSocket`，支持分片、掩码及 `permessage-deflate` 的上下文接管；Ping/Pong/Close 控制帧按协议转发。压缩消息保留各方向的原始解压历史，脚本改写、丢弃和注入不破坏后续消息的字典。无正文脚本时使用临时文件和分块处理；仅命中 [stream 脚本](#tcpwebsocket-消息脚本与注入) 时在用户限额内读取完整消息。不支持的扩展或握手带具体原因保持原流透传；HTTP/2/3 extended CONNECT WebSocket 不在此 Upgrade 实现范围。

[TCP 引擎](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/mitm_tcp.go) 保留普通 TCP 和已解密 TLS/TCP 的双向字节流与半关闭；[原出站内存管道](https://github.com/giturass/sing-box/blob/b-box/route/b_box_httpdebug_stream.go) 分开读写方向，客户端 EOF 后仍可接收服务器响应，取消时关闭双方管道。流记录保留双向正文；启用 `rawTCP` 后另外按每次网络读取保存独立数据块，支持重新开启录制后从下一数据块记录。TCP 数据块没有应用协议消息边界，不把 SSH、MQTT 等私有协议自动解释为 HTTP。两个协议的独立消息均带 `streamId`、可选的 `parentId`、`direction`（`client`/`server`），WebSocket 另带 `opcode`（文本 `1`、二进制 `2`）；正文沿用同一存储、分页和预览。`injected`/`dropped` 如实区分注入与未转发消息，动态 `streamActive` 来自当前处理引擎，记录完成不表示连接已关闭。

[proxy.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/proxy.go) 也录制当前录制条件允许的本地错误响应：请求处理的 413/502、上游连接或响应处理的 502，以及 authority 校验的 400/421 和 nested CONNECT 的 501。保存实际写出的状态、显式响应头、客户端 HTTP 协议及响应写入器接受的字节，并沿用每方向正文保留上限；HEAD 保存空正文。短写、写入失败或取消不标记正文完整，脚本 abort 不合成响应；服务已停止时返回的 503 不重建录制记录。

每条请求/响应记录保留独立 `id`，详情查询、正文文件和导出继续使用它。路由入口从 sing-box [trafficcontrol.Tracker](https://github.com/SagerNet/sing-box/blob/21ce047e1941eddc15f3bb99e77f99f3163a1f05/common/trafficcontrol/tracker.go) 读取原始客户端连接的 UUID，写入可选的 `metadata.connectionId`，与 libbox 连接列表的 ID 一致；读取会穿过嗅探缓存等连接包装。同一连接的 HTTP/1.1 请求、HTTP/2/3 流和 TCP/WebSocket 消息共享此关联，HTTPS 与 TLS/TCP 记录也保留它，跨目标改写不替换为新出站连接的 ID。

没有跟踪器的流、跟踪前的 QUIC 域名观察和旧记录可缺省该字段；旧 `captureId` 不作为连接 ID。关联以字符串随记录保存，连接关闭或从连接历史淘汰不删除请求记录，请求记录保留到明确清空；启停抓包接口不接收连接 ID。

[列表摘要](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/store.go) 也返回可选 `connectionId`、规范化后的 `contentType`（响应优先、回退请求）、来源/目标、入站、出站、规则、应用及改写前 URL，供统一请求查看器直接关联、搜索和展示，无需逐条读取详情或正文。`requestBytes`/`responseBytes` 为该请求两个方向的实际正文计数，`bytes` 为二者之和；它们不是保存前缀大小或底层连接流量。旧记录的缺省关联保持缺省。

`ExportUICaptureHARSelection(path, idsJSON)` 接收请求 ID 数组，校验 ID 并按选择顺序去重导出，空数组导出空 HAR，不设条数或参数字节配额。选择后已清理的记录跳过，不以新记录或整份历史替换；仅域名、TCP/TLS 与 WebSocket 消息继续排除，WebSocket 的 HTTP 握手可导出。原有按搜索文本的 HAR 绑定保留。详情与 cURL 使用请求 ID，关闭连接仍使用连接 UUID，两者不能交换。界面筛选及分页规则见 [统一查看器](flclash.md#导航与交互约定)。

[store_query.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/store_query.go) 与 [query_filter.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/query_filter.go) 提供 `QueryUICapture(optionsJSON)`，接受搜索词（支持自由关键词与 `method:`、`status:`、`type:`、`host:`、`header:`、`body:`、`reqbody:`、`resbody:`、`min-ms:`/`duration:`、`min-bytes:`/`size:`、引号短语及 `-` 排除语法）、All/Captured/Active/Finished 状态、Created/Duration/Status/Speed/Upload/Download 排序、可选精确连接 ID、正整数 `limit`、非负 `offset`、当前连接搜索元数据和窗口内已知摘要版本。内存条件（含头部/trailers 匹配）在索引锁内过滤；当查询包含正文搜索时，先在锁内剪枝，再在锁外通过快照流式解压并扫描每方向最多 512 KiB 正文前缀，不阻塞并发录制与清空。已完成记录的检索文本只生成一次，连接元数据每次查询只转小写一次，HTTP 工作完成不代表 keep-alive 连接关闭。核心遍历保留索引，以只容纳 `offset + limit` 条引用的堆选取窗口，随后才创建摘要；不为整个历史创建摘要或正文数组。响应提供窗口 ID 顺序、摘要 SHA-256 版本、变化项、匹配总数、总记录数、HTTP 匹配数及下一页标志。父连接去重覆盖全部匹配记录，但只返回调用方当前连接集合内的 ID；相同排序值按请求 ID 稳定排列，请求速度仍保持未知。

`SelectUICaptureHAR(optionsJSON)` 使用相同搜索及状态条件，返回全历史匹配 HTTP ID，不受分页范围影响，也不创建完整摘要。Android 在文件选择器打开前固定该选择，调用约定见 [应用桥接](app.md#请求抓取与-mitm)。两项新绑定与既有 `ListUICapture` 分别保留，原版上游 AAR 不包含这些扩展。

[import_har.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/import_har.go) 与 `ImportUICaptureHAR(path)` 支持将标准 HAR 1.2 文件（Chrome DevTools、Charles、Proxyman 及 B-box 导出）导入当前抓取存储，返回 `{"imported": N, "skipped": M}`。导入限定单文件 64 MiB、5000 条记录与单方向 4 MiB 正文上限；优先还原 B-box 导出的 `_bBox.timings`、`_bBox.metadata`（剥离在线连接 ID）及 `_rawBody` 原始压缩正文；对外部 HAR 中已解压的 `content.text` / `postData.text` 自动剥离 `Content-Encoding` 头避免二次解压错误，并支持 `postData.params` 表单重构、Base64 二进制正文与标准 `timings`（按 HAR 1.2 拆分 `connect` 中的 `ssl` 耗时）。

资源与完整性边界：

- 不设固定的接管连接、HTTP/2 并发流、每主机连接、HTTP 头或正文容量配额，也不增加固定读头、空闲、正文读取、MITM 探测和 TLS 握手期限。[tls_selection.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/tls_selection.go) 跟踪探测、待交接与正式处理的生命周期，调用取消及服务停止会回收连接。ClientHello 使用当前 Go `crypto/tls` 的解析边界；路由入口保留上游协议嗅探的回退期限，缓冲区按需增长并完整回放，不以初始容量拒绝大请求头。
- [recording.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/recording.go) 将记录策略与服务处理引擎分开。启停记录不替换引擎或关闭已有 HTTP、SSE、WebSocket、TCP/TLS 及 QUIC 连接；停止时封存已有前缀和当时的完整性状态，迟到正文、响应及 EOF 不再更新该记录。重新开启从已有拦截连接的新 HTTP 请求、WebSocket data message 或启用 `rawTCP` 后的新 TCP 数据块开始记录，不能补录正在传输的旧消息；尚未被接管的连接需由应用重新建立。服务停止/重载才关闭旧处理连接，记录不会自动恢复。
- 抓包端口默认 80、443、8080、8443，端口、应用和 MITM 主机列表不设条数配额；按原始目标端口筛选。应用列表为空表示不限；未知归属不能匹配指定应用，共享 UID 使用同一归属结果。这些设置只限制记录，不改变配置中的解密或处理范围。
- 请求条数、磁盘总量、头部和 trailers 不设固定配额。每方向正文默认保留 64 KiB，用户可填写任意可表示的正整数字节数，`-1` 保存完整正文；旧记录的截断标记保留。需要完整图片或完整格式解读时，正文必须已经完整保存；超过当前保留上限的内容须先调大限额或设为 `-1`，再重新录制，派生视图不能补回未保存的字节。存储失败、截断、未完成和流错误分别保留。
- 正文处理、预览、派生视图和 HAR 使用相同的 Content-Encoding 解析，支持 identity、gzip/x-gzip、deflate（zlib/raw）、br 和 zstd，合并重复头后按应用顺序逆序解码。处理阶段沿用 [content_encoding.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/content_encoding.go) 的逐层用户限额；读取和导出使用串联流式解码器，完整正文及中间层不进入全量内存数组。[timings.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/timings.go) 记录 HTTP/1.1、MITM HTTP/1.1/2、改写上游、HTTP/3、本地响应及重放的实测分阶段耗时（`dnsMs`、`connectMs`、`tlsMs`、`sendMs`、`waitMs`、`receiveMs`，`-1` 表示复用连接或未发生），并随详情保存在 `timings` 中。HAR 请求/响应保留原始保存内容与完整性标志，用 `_trailers` 保存尾部字段；带实测分阶段耗时的记录按 HAR 1.2 输出 `timings`（`connect` 包含 `ssl`）并标注 `_bBox.timingAccuracy: "measured"`，旧记录无分阶段数据时回退为 `total-only`；二进制请求体以 Base64 写入 `postData.text`，除 `_encoding` 外另在 `postData.comment` 说明，HAR 1.2 的 `postData` 没有标准编码字段。cURL 仅允许完整、未截断且无 trailers 的 HTTP 请求；TCP/TLS、WebSocket 消息和仅域名记录不进入 HAR，也不能导出 cURL。

[store.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/store.go) 为每条记录的两个方向按需保留正文文件句柄，方向内串行写入，EOF、用户正文限额、完成和清空均释放句柄；达到前缀上限后继续累计实际转发字节。正文写入在索引锁外执行，完成标志等待在途写入提交计数，迟到写入不能重建已清理记录。元数据先在索引锁内更新并标记待保存，随后在锁外按记录串行序列化并原子替换，已清理的记录不会被迟到的保存重建；其他连接的记录和界面查询不等待磁盘。流消息记录（WebSocket 消息、TCP 数据块）和仅观测的连接只在完成时写入一次元数据，进程在此之前退出时这些未完成记录不保留。详情、正文页和导出在锁内复制元数据并打开文件，随后在锁外通过受快照字节数约束的 SectionReader 读取，保留并发追加及清空期间的快照一致性。兼容绑定 `ListUICapture` 仍支持 `limit=0` 返回全部摘要，新界面使用上述分页查询。

[body_preview.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/body_preview.go) 将每方向详情限制为首个 16 KiB 正文页，兼容绑定 `ReadUICaptureBody(id, response, offset, raw)` 保留按需读取。`offset` / `nextOffset` 始终是所选字节表示的偏移：默认使用 HTTP 解码后的字节，`raw` 使用原始保存字节；文本边界保留完整字符，二进制页以 Base64 表示。`hasMore` 表示仍可翻页，与保存或解码的 `truncated` 分开。不支持 HTTP 编码或无法取得任何解码前缀时，零偏移读取可回退到保存字节并返回 `source: raw` 及原因，后续沿用该来源；已有解码前缀发生错误时保留前缀及错误标志。16 KiB 是读取窗口，不改变抓取保留范围。

交互读取使用 [ui_capture_body.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_capture_body.go) 的 `NewUICaptureBodyTask` / `Read` 和 [BodyReader](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/body_reader.go)。每个 reader 绑定一个正文方向和字节来源；未压缩页直接定位，压缩正文的已解码前缀流式写入任务独享的临时文件，继续翻页复用解码器，返回已读页面直接定位已有前缀。保存长度、编码或来源文件变化会使缓存失效。调用方取消传到每层解码和字符转换，关闭任务释放解码器、正文快照及临时文件；读取前后检查原记录仍被保留，清空后不发布旧缓存中的页面。

[body_charset.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/body_charset.go) 只从正文开头最多 1 KiB 确定字符集，优先使用 BOM，再使用 HTTP `Content-Type` 的 `charset`、XML 声明或 HTML meta，最后默认 UTF-8；后续页面沿用该结果。UTF-16 BOM 决定字节序，泛用 `charset=utf-16` 没有 BOM 时按大端解释。支持 UTF-8、UTF-16、GBK/GB18030、Big5、Shift_JIS、EUC-JP/KR 及受支持的单字节字符集，ASCII 和 ISO-8859-1 保留其声明语义。页面的 `text` / `encoding` 仍表示原字节，`charset` 与 UTF-8 `displayText` 供显示使用，不改变字节偏移；可解码的非 UTF-8 页面始终带 `displayText`，包括全 ASCII 页面。未知字符集或无效字符数据保留可查看的字节；[严格字符转换](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/body_charset_reader.go) 不以替换字符掩盖源数据错误，完整 JSON 派生遇到此类错误会失败。

[body_view.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/body_view.go) 的 `WriteBodyView` 只接受完整、未截断的正文，先完整处理 HTTP 编码，再生成文件视图。`UICaptureBodyTask.PrepareView` 通过临时文件和原子改名发布结果：图片返回完整解码文件路径；JSON、protobuf 和 gRPC 输出完整派生文本，再由 `ReadView` 按 16 KiB UTF-8 页面读取。派生页使用 `source: view`，偏移属于派生文件，不与原正文页混用。生成和分页均可取消，清空原记录后拒绝旧视图；关闭任务清理文件，原抓取正文、保留计数与导出内容保持原表示。完整视图不受首个正文页或旧 64 KiB 格式化窗口限制。

[JSON 格式化](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/body_view_json.go) 流式验证完整语法并保留数字词法、重复键和转义拼写；[protobuf 解读](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/body_view_proto.go) 完整遍历字段，保留 uint64、重复字段和跨页长文本，按字段编号展示可判定的文本与嵌套结构。没有 schema 时不推断字段名称或业务类型，不可解读的二进制字段保留字节摘要，完整字节仍可从原正文页查看。gRPC 完整遍历消息帧，支持帧内 gzip/deflate、gRPC-Web trailers、HTTP trailers 和独立填充的 grpc-web-text Base64 块；`+json` 优先按声明的 JSON 解读，其余可识别消息按 protobuf 展示。帧内编码不可用或损坏时保留压缩字节摘要及提示，HTTP 编码损坏、帧封装错误或不完整正文不发布完整视图。

[export.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/export.go) 的 HAR 逐条、逐字段写入；解码大小及请求文本编码通过一次流式扫描确定，第二次流式写出完整保存内容，保留压缩原文 `_rawBody`。文本转义和 Base64 编码均分块进行，解码错误保留前缀、原文及错误标记。`ExportUICaptureCurlFile(path, id)` 直接流式生成脚本文件；旧 `ExportUICaptureCurl` 字符串绑定只为已有调用者保留，Android 文件导出使用新绑定。正文页、HAR 和 cURL 不共享全量正文数组。此边界对应 [Android 进程内存管理](https://developer.android.com/topic/performance/memory-overview)；它不是设备容量测量或新的抓取配额。

`extractHosts` 额外保存可见 TLS/QUIC 名称，标为“仅域名”；它不启用解密、阻断 QUIC 或恢复 ECH 隐藏的名称。域名导出对当前搜索条件下的保留记录去重。保存记录在停服后仍可读取。

没有独立抓包日志页面、缓冲或读写绑定。[logging.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/logging.go) 将运行错误与脚本 console 输出送到当前核心的普通日志，遵守配置日志等级；停止服务后释放日志回调。正文预算不足、编码/流式跳过、ClientHello 无法解析和 MITM 范围未命中保留具体原因；请求处理日志带连接/请求 ID，错误页指向请求详情及现有服务日志。TLS 客户端/上游握手错误区分阶段；握手完成但未收到 HTTP 请求就结束另记 `tlsNoRequest`，只提示可能的 pinning 或客户端取消，不认定已证实的证书固定校验失败。正常服务取消不产生该提示。

`ReadUICaptureStatus` 保留抓包状态、计数和最近错误，并报告 `bodyBudgetReserved`/`bodyBudgetLimit`、`httpScriptsRunning`/`cronScriptsRunning`/`eventScriptsRunning`/`genericScriptsRunning`，供平台确认状态；请求页不展示配置已生效横幅。

`CommandServer.StartUICapture(directory, config, certificate, signer)` 与核心重载/关闭串行；后两个参数保留生成调用兼容，解密策略及 CA 只取已启动配置的 MITM。`GenerateUICaptureCA(publicKeyDER, UICaptureSigner)` 只接收平台公钥和签名回调，不接收或导出根私钥。其他 `Open/Validate/Stop/Read/List/Clear/ExportUICapture*`、`ExtractUICaptureHosts` 提供本地访问；列表轮询传摘要，详情按需读取保存的正文。

### 独立 MITM 配置

`experimental.mitm` 是与 `experimental.http_rewrite`、`experimental.scripts` 平级的扩展，定义见 [mitm_config.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/mitm_config.go)，示例见 [examples/mitm.json](examples/mitm.json)。生成 schema、完整配置校验、格式化、分享和备份均保留它；CA 私钥和本机证书不进入 JSON。

| 字段 | 含义 |
| --- | --- |
| `enabled` | 启用 HTTPS/TLS 解密，默认 false；不依赖改写、脚本或抓包开关 |
| `hosts` | 支持域名、IP、`*` / `?` 通配符、`-` 排除前缀及 `:port`（`:0` 匹配所有端口）；按顺序取首个匹配项，排除项应放在前面。空列表不解密任何连接，非法项拒绝保存 |
| `ports` / `packages` | 额外限定原始目的端口及应用，与 `hosts` 取交集；为空时不增加该项限制 |
| `tcp` | 默认 false；开启后支持非 HTTP TLS 字节流，无 ALPN 时先识别 HTTP/1.x 请求，其他内容按 TCP 转发 |
| `h2` | 默认 true；客户端与上游分别协商 HTTP 版本。显式 false 保留在格式化结果中；关闭时仅接管可使用 HTTP/1.1 的 HTTP 客户端，只提供 h2 的连接原样透传 |
| `h3` | 默认 false；开启后，在域名/端口/应用范围直接解密 QUIC v1/v2 的 HTTP/3，要求构建包含 `with_quic`。只接管实际 ClientHello 提供 `h3` 的连接，无法接管的 QUIC 协议按 `block_quic` 决定回退或透传 |
| `skip_server_cert_verify` | 默认 false；开启后跳过 MITM 上游服务器证书校验 |
| `block_quic` | 默认 true；在 MITM 启用且命中域名/IP、端口及应用时，对无法直接接管的 QUIC 请求 TCP 回退；可接管的 HTTP/3 由 `h3` 解密。显式 false 保留透传，开启 `h3` 不会关闭其他版本或 ALPN 的回退 |

HTTP/2 默认值按 Android 客户端兼容性选择，不沿用 Surge 的默认关闭策略。[gRPC Android](https://grpc.io/docs/platforms/android/java/quickstart/) 的 [OkHttp TLS 传输](https://github.com/grpc/grpc-java/blob/v1.85.1/okhttp/src/main/java/io/grpc/okhttp/OkHttpTlsUpgrader.java) 只接受 h2；关闭 h2 时，ClientHello 选择阶段直接回放这类连接，不向它宣告 HTTP/1.1，也不将它转成原始 TCP 解密。已有显式 false 配置继续生效。

[mitm_hosts.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/mitm_hosts.go) 按 Surge [Host List](https://manual.nssurge.com/profile/host-list.html) 和 [MITM](https://manual.nssurge.com/http/mitm.html) 的规则匹配。未写端口的项默认匹配 443；名称来自实际 TLS/QUIC SNI 时，未写端口的项可匹配其他端口，显式端口仍按原始目标端口判断。IPv6 端口写为 `[2001:db8::1]:8443`；支持 `<ip-address>`、`<ipv4-address>`、`<ipv6-address>` 和 `<simple-hostname>`。例如 `["-private.example.com", "*.example.com:0"]` 排除前项命中的连接后匹配其他子域。

[MITM 处理器](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/mitm.go) 用只读 TLS 探测器读取实际 ClientHello，探测阶段不写 ServerHello 或 alert。域名以实际 SNI 为准；没有 SNI 时仅接受已知 IP 目标，不以 DNS 映射冒充 SNI。无法解析的 hello、未命中域名及关闭 TCP 解密时的非 HTTP ALPN 流原样回放。route 的端口覆写不改变原始筛选端口和抓取 authority。

没有命中 HTTP 处理程序的普通 MITM 先通过原路由完成上游握手，默认使用 `adapter.RootPoolFromContext` 的当前证书库验证服务器链、有效期和名称，再签发客户端证书；原连接直接复用，后续连接沿用本配置的校验选项。支持 TLS 1.2/1.3。HTTP/1.1、HTTP/2 进入 HTTP 引擎；HTTP/1 客户端的上游也使用 HTTP/1，保留 WebSocket/Upgrade；HTTP/2 客户端的上游可独立协商或降级 HTTP/1，分别记录客户端 `alpn` 和 `upstreamALPN`。旧记录缺少上游 ALPN 时保留未知，不补写协商结果。HTTP 协商方式对照 Surge [HTTP 协议版本说明](https://kb.nssurge.com/surge-knowledge-base/zh/technotes/http-protocol-version)。同时提供 HTTP 和其他 ALPN 的客户端先协商上游，已协商的非 HTTP 协议继续按原始流处理。

`tcp=false` 时没有 ALPN 的连接按 HTTP/1.1 处理。`tcp=true` 时，[mitm_detect.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/mitm_detect.go) 在已建立的 TLS 连接上识别完整 HTTP/1.x 请求行；识别成功后，HTTP 改写、脚本及 HAR/cURL 导出照常工作。探测同时观察上游首字节，服务器先发数据时直接选择原始流；客户端探测最多 64 KiB 请求行、10 秒，二进制或不符合 HTTP 的内容提前结束探测。探测结束先回收两个读取任务，再完整回放双方已读字节，保留半关闭；停止服务取消探测并关闭双方连接。探测限额仅决定处理方式，不截断转发内容。

[mitm_tcp.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/mitm_tcp.go) 双向转发已确定为非 HTTP 的解密字节，支持服务器先发数据、二进制和 TLS 半关闭；不执行 HTTP 改写或 HTTP 脚本，可按独立 stream 脚本处理数据块。开启记录时保存为 `TLS/TCP`，分别保留两个方向的有界前缀和完整性状态，元数据带 `rawTCP`。HTTPS、HTTP/3 和 TLS/TCP 均记录真实 SNI、双方 TLS 版本、双方 ALPN 和上游叶证书 SHA-256。

[签发器](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/authority.go) 使用平台 P-256 `crypto.Signer`，根私钥留在 Android Keystore。三年期自签名 CA 的名称包含公钥摘要；启动验证 CA 约束、有效期、公钥及随机挑战签名。[绑定](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_capture_signer.go) 只接受 SHA-256 摘要并验证返回的 ECDSA 签名。叶证书只含当前名称的一个 SAN，有效期不超过十二小时及根有效期；缓存按名称保存，最多 512 条 LRU，证书到期前一分钟清除。平台签名在缓存锁之外串行执行，排队等待可由握手 context 取消，已缓存名称的握手不等待新名称签发。HTTP authority 不同时返回 421，防止 HTTP/2 合并连接越过允许域名。

HTTP 离线 Mock 的握手方式见下文。TCP 的 TLS 解密支持直接建立 TLS 的连接，不解密任意私有加密协议、STARTTLS 升级、真实 ECH 或客户端证书认证；嵌套 CONNECT 不支持。HTTP/3 接管使用 [只读 ClientHello 选择](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/http3_selection.go) 和 [原 UDP 路由适配](https://github.com/giturass/sing-box/blob/b-box/route/b_box_httpdebug_packet.go)，未命中流完整回放所有已读数据报，不能仅凭 UDP 端口或 DNS 映射启用解密。证书固定校验或独立信任库可拒绝连接，可移除该域名或由目标客户端调整信任。保留的 QUIC 回退处理已恢复 SNI 或无 SNI 的实际目标 IP 匹配流，不保证应用会回退。证书安装及平台限制见 [app.md](app.md#请求抓取与-mitm)。

握手设计参考 mitmproxy [`b08148b35d7679bc9be8d4a3d85b32bcea5ce250`](https://github.com/mitmproxy/mitmproxy/tree/b08148b35d7679bc9be8d4a3d85b32bcea5ce250) 的 `addons/tlsconfig.py`、`proxy/layers/tls.py` 和 `certs.py`；生产实现使用 Go `crypto/tls`。FlClash 补充参考见 [界面来源](flclash.md#参考版本与来源清单)。

叶证书缓存同时按有效期和 LRU 清理，随服务实例释放。TLS 透传回放保留底层连接解包、缓存读取和半关闭接口。

尚未识别协议时默认只在 80/443/8080/8443 主动读取客户端首字节，避免延迟 SSH/SMTP 等服务器先发协议；显式 `ports`、主机的 `:port` / `:0` 可扩展探测范围，已识别 TLS 仍按原主机规则匹配。`tcp=true` 且存在 HTTP 处理规则的无 ALPN 连接先完成客户端握手并短暂等待 HTTP 请求；需要时才投机拨上游，识别为 HTTP 可取消该拨号并离线 Mock，其他流恢复双向探测。

HTTP/3 的 QUIC 握手空闲期限为 10 秒、接受连接总期限为 20 秒、会话空闲期限为 30 秒；上游连接关闭时回收 socket 和取消回调。启用 H3 时，多目的 UDP association 在路由前按目标拆分，单站 QUIC 不接管同 socket 的 DNS 或其他目标。

协议和配置的回归范围见 [回归文件覆盖](#回归文件覆盖)，Android 路由回归及实际运行记录见 [app.md](app.md#验证与历史记录)。

### JSON 配置中的 HTTP 改写

`experimental.http_rewrite` 包含声明式 HTTP 规则及资源，定义见 [rewrite_config.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/rewrite_config.go)，示例见 [examples/http-rewrite.json](examples/http-rewrite.json)。MITM 和脚本由平级扩展独立启用。以下配置为指定 HTTPS 域名提供本地 Mock：

```json
{
  "experimental": {
    "mitm": {"enabled": true, "hosts": ["api.example.test"]},
    "http_rewrite": {
      "enabled": true,
      "map_local": [{
        "pattern": "^https://api\\.example\\.test/mock$",
        "data": "{\"ok\":true}",
        "headers": [{"name": "Content-Type", "value": "application/json"}]
      }]
    }
  }
}
```

HTTPS MITM 需准备并安装 CA，入口见 [配置编辑](flclash.md#配置页与内核差异)。所有扩展 `enabled` 默认 false，随本地服务启动/重载生效，停止服务或移除配置后结束；抓包只控制记录。失败恢复见 [app.md](app.md#配置处理生命周期)。示例使用测试域名，使用前替换域名及映射地址，再合并到自己的 sing-box JSON。

| 字段 | 含义 |
| --- | --- |
| `enabled` | 启用声明式 HTTP 处理，默认 false |
| `ports` / `packages` | 原始目的端口及应用范围；默认端口 80、443、8080、8443，应用为空表示不限 |
| `max_request_body_bytes` | 请求正文及改写输出上限，正整数按字节限制，缺省或 `-1` 不限制 |
| `max_response_body_bytes` | 响应正文及改写输出上限，正整数按字节限制，缺省或 `-1` 不限制 |
| `max_body_bytes` | 兼容旧配置，作为未指定方向的共同值；正整数按字节限制，`0` / `-1` 不限制，方向字段优先 |
| `resources` | 资源字典，值包含 `data_type`、`data`，文件/URL 资源可设 `update_interval`，见[资源加载](#文件和-url-资源加载) |

规则、资源数量及扩展 JSON 不设固定容量配额。规则的 `pattern` 与 `match` 至少填写一个，同时填写时两者都须满足；`name`/`disabled` 可选，`disabled` 默认 false。匹配依次尝试原始完整 URL（含查询参数）、替换为可见 Host 的 URL、替换为底层连接域名的 URL，任一候选完整满足规则即可；同一规则中的全部 URL 条件必须在同一候选上成立，不能把不同 Host 候选的命中拼接。请求和响应使用相同候选，URL 替换基于实际命中的候选，捕获仅来自顶层 `pattern`；省略 `pattern` 的 URL Rewrite / Map Remote 替换完整 URL，`match` 内的捕获不传给替换模板。HTTP 脚本同样使用这些条件和候选。HTTP/1 absolute-form 的 Host 可见性受 Go HTTP 解析器约束：以请求目标的 authority 填充 Host 时，独立的原始 Host 头无法再作为另一候选恢复。

声明式复合条件定义见 [rewrite_match.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/rewrite_match.go)，五类改写和 `scripts.http` 共用。`match` 是一个条件对象：组节点只包含非空的 `all`（全部满足）或 `any`（任一满足）数组，子节点可以继续嵌套；叶节点包含 `subject` 和 `equals` 或 `regex`，二者互斥。按数组顺序短路判断，支持跨字段的 AND/OR。条件及分组不设额外条数或深度配额。

| `subject` | 比较值 |
| --- | --- |
| `url` | 完整 URL 候选；`equals` 为字符串 |
| `request.method` | 原请求方法；`equals` 为字符串 |
| `request.header` | 另填 `header` 头名；`equals` 为字符串 |
| `response.status` | 原响应状态；`equals` 为 100～999 的整数，`regex` 比较十进制文本 |
| `response.header` | 另填 `header` 头名；`equals` 为字符串 |

`equals` 精确比较且区分值的大小写，头名不区分大小写；重复头任一值命中即可，缺失头不等同于存在但为空的值。请求 `Host` 取 HTTP 请求的真实 Host 字段。`regex` 使用下述同一正则引擎，支持 `(?i)`、`(?m)`、`(?s)` 等内联选项并遵守请求取消。条件只读取 URL、方法、状态和头部，不读取正文或执行代码；显式 `match: null`、空组、混合节点、未知字段及非法正则拒绝保存，禁用规则同样校验。生成 schema 描述递归节点、字段和比较类型，非空组仍由完整 `CheckConfig` 检查。

请求方法和头部在请求改写前固定，响应状态和头部在响应改写前固定；后续 Header、URL、正文或脚本的修改不会改变本次匹配结果。响应规则可以引用原请求条件；URL Rewrite、Map Remote、Map Local 及其他请求阶段规则不能引用尚不存在的响应条件。未命中的正文规则或需正文脚本不触发缓冲；正文可处理范围仍遵守现有流式及编码检查。例如，以下响应规则只处理 POST 请求的成功 JSON 响应，`X-Client` 两种值满足其一即可：

```json
{
  "pattern": "^https://api\\.example\\.test/",
  "match": {
    "all": [
      {"subject": "request.method", "equals": "POST"},
      {"any": [
        {"subject": "request.header", "header": "X-Client", "equals": "mobile"},
        {"subject": "request.header", "header": "X-Client", "equals": "desktop"}
      ]},
      {"subject": "response.status", "equals": 200},
      {"subject": "response.header", "header": "Content-Type", "regex": "(?i)^application/json\\b"}
    ]
  },
  "phase": "response",
  "jq": ".debug = true"
}
```

该对象放入 `experimental.http_rewrite.body_rewrite`。条件主体的固定 FlClash 设计参考由 [来源说明](flclash.md#参考版本与来源清单) 维护；上述结构化 `match` 是 B-box 的 JSON 接口。

正文规则与脚本同时命中时按参与处理的最大限额读取，各处理项再独立检查自己的输入/输出限额，较小项跳过而不阻止其他项。响应正文正则膨胀超限保留原响应并记录原因。回溯正则与 jq 每次执行另有 1 秒兜底期限。Map Local、reject、重定向和请求脚本生成的本地响应不再经过响应改写/脚本；录制仍有界消费请求正文。HTTP 脚本仅修改 URL 时同步 Host，显式 Host 仍优先。

#### Surge 行写法

`url_rewrite`、`header_rewrite`、`body_rewrite` 和 `map_local` 的每一项可以是上述对象，也可以是一行字符串，语法为 Surge 对应段落的一行，由 [surge_line.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/surge_line.go) 解析；格式化和保存时原样保留该行。行内无法表达 `name`、`match` 和 `disabled`，需要它们时使用对象。同一列表内两种写法可以混用，顺序即执行顺序。

| 列表 | 行语法 | 依据 |
| --- | --- | --- |
| `url_rewrite` | `<正则> <替换> [header\|302\|307\|reject]`，省略类型为 `header`；`reject` 的替换值写 `-` | [URL Rewrite](https://manual.nssurge.com/http/url-rewrite.html) |
| `header_rewrite` | `[http-request\|http-response] <URL 正则> header-add\|header-del\|header-replace\|header-replace-regex <头名> [值] [模板]`，省略阶段为请求；值取到行尾 | [Header Rewrite](https://manual.nssurge.com/http/header-rewrite.html) |
| `body_rewrite` | `http-request\|http-response <URL 正则> <正则> <替换> [<正则> <替换>…]`，多组按顺序执行；`http-request-jq\|http-response-jq <URL 正则> '<jq 表达式>'` | [Body Rewrite](https://manual.nssurge.com/http/body-rewrite.html) |
| `map_local` | `<URL 正则> data-type=text\|base64\|tiny-gif\|file data="…" status-code=200 header="a:b\|c:d" update-interval=秒`，省略 `data-type` 为 `file` | [Map Local](https://manual.nssurge.com/http/map-local.html) |

jq 行是 JSON 正文规则的推荐写法：

```json
"body_rewrite": [
  "http-response-jq ^https?://api\\.example\\.test/json$ 'del(.debug) | .source = \"B-box\"'"
]
```

表达式外层的一对单引号被去除，jq 自身没有单引号字符串；双引号不去除。正文正则行按空白分段，正则或替换值含空格时使用对象写法。Map Local 的引号值按转义引号解析，内容中的参数名不截断正文；头值中的 `\|` 表示字面管道，未转义的 `|` 分隔头；`header` 不含冒号时按 Base64 的头部文本解码。对象的 `update_interval` 与行内 `update-interval` 等价，只用于文件和 URL 数据，Surge 的 `-1` 不支持。对象写法的 `jq` 字段继续有效。


[正则实现](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/rewrite_regex.go) 对普通表达式使用 Go RE2，对扩展语法回退 regexp2，支持正向/负向前查找 `(?=…)`/`(?!…)`、正向/负向后查找 `(?<=…)`/`(?<!…)`，以及正则内部数字和命名反向引用。替换模板保留 `$1`、`${name}`、`$$`，中文和 emoji 按字节位置正确切片；正文 `^`/`$` 按行匹配，索引按实际捕获组数量分配。表达式、捕获组、替换次数、回溯栈和并发不设 B-box 配额；输出遵守用户正文限额。回溯执行持续检查当前请求取消，并设独立 1 秒期限；每次调用使用独立 runner 缓存，不修改共享表达式的期限；不支持从右向左模式。

| 能力 / 字段 | 规则内容及行为 |
| --- | --- |
| Header Rewrite / `header_rewrite` | `phase`: request/response；`operation`: add、delete、replace、replace_regex；指定 `header`，普通操作用 `value`，正则用 `regex`/`replacement`。add 保留重复字段；replace 仅替换已存在字段，新增或覆盖可依次 delete/add。请求 Host 仅允许 replace/replace_regex |
| URL Rewrite / `url_rewrite` | `action`: header 透明改写并更新 Host，302/307 返回重定向，reject 返回 403；`reject-200` 返回 200 空正文，`reject-dict` 返回 200 和 `{}`（application/json），提供空响应语义，不改变已有 reject；`reject-tinygif` 返回 1×1 透明 GIF。`replacement` 为绝对 HTTP(S) URL 模板，header 另支持 `ws://`/`wss://`，保留原 Upgrade 头并分别使用 HTTP/HTTPS 传输。302/307 支持 `{{{GATEWAY_ADDRESS}}}`，取运行中核心默认接口的真实网关，IPv6 加方括号，无网关时跳过。首条有效命中处理，展开后非法目标或缺少网关时跳过并继续匹配 |
| Map Remote / `map_remote` | `replacement` 为绝对 HTTP(S) URL，默认更新 Host，`preserve_host: true` 保留 Host；首条命中生效。与 URL header 同时匹配时决定最终目标 |
| Body Rewrite / `body_rewrite` | `phase`、`pattern`/`match`，使用正文 `regex`/`replacement` 或 `jq`，二者互斥；匹配规则依次执行。JSON 规则推荐写成 [jq 行](#surge-行写法) |
| Map Local / `map_local` | 首条匹配返回本地响应，`status` 默认 200，接受 200～999；`headers` 为 `{name,value}` 数组；`data_type` 支持 text、base64、tiny-gif、file，`data` 为内容或路径/URL；可用 `resource` 引用资源，与 data/data_type 互斥。为兼容已有 B-box JSON，省略类型仍按 text 处理 |

[jq](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/rewrite_json.go) 支持请求和响应的完整 JSON 值、保留大整数，多个输出值以换行连接。非法 JSON/表达式、执行失败、取消或超过用户输出限额时跳过该规则并告警；无输出（如 `empty`）保持原文。表达式、输出值数量和输出嵌套不设 B-box 配额，执行使用当前请求的 context，并设独立 1 秒期限；无外部模块、文件、输入和环境变量加载器。gojq 与原版 jq 并非逐项完全等价。

顺序为请求 Header → URL → Map Remote → Body（含 jq）→ 请求脚本 → Map Local → 上游 → 响应 Header → Body（含 jq）→ 响应脚本。重定向、拒绝、Map Local 或脚本 Mock 返回本地响应，不再经过响应阶段。脚本未捕获异常、超时或源码加载失败时，本次脚本不生效，保留前序改写后的报文并继续，记录告警并继续后续匹配脚本。`$done({abort:true})` 终止当前 HTTP 交换：HTTP/1 关闭连接，HTTP/2 只重置当前流，不返回合成错误页。非法 `$done` 结果、分帧错误、正则处理错误和上游失败返回 502，超限请求正文返回 413。

HTTP/1 请求处理错误立即终止后续正文读取并关闭连接，避免半上传阻塞错误响应；HTTP/2 只关闭本次请求正文。只缓冲需要正文的匹配规则，编码及分层限制见 [HTTP 调试](#httphttps-请求调试)。压缩前后检查限额；不支持/无效编码和非 UTF-8 文本保留原文。响应超限回放已读前缀继续转发；SSE、未显式选择[一元处理](#一元-grpc-正文脚本)的 gRPC/grpc-web、NDJSON、JSON sequence、multipart/x-mixed-replace、协议升级、HEAD 和 206 响应跳过正文处理，无需正文的规则仍可执行。普通 HTTP 改写后移除旧压缩、摘要、ETag、范围及 trailer，重算 Content-Length；gRPC 改写保留协议 trailers。禁止手动改变分帧/升级头或 101 状态。HEAD/204/205/304 不发送不允许的正文。B-box 保留 chunked 和 Expect 上传处理，不完全复制 Surge 的跳过条件。

[body_budget.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/body_budget.go) 按实际正文缓冲长度记账，生产环境不设全局容量配额，不再按配置上限倍数预留。脚本主动请求先检查累计次数、取消与服务可用性，再解析选项；目标校验通过后才访问 body getter 或 JSON 序列化。字符串按 Goja UTF-16 精确计算 UTF-8 字节数，TypedArray 按子视图长度检查用户限额，并在分配自己的正文副本前登记；异步 worker 将所有权交给 VM 回调，结束或取消后释放。JSON 序列化本身发生在 VM 内，统计不涵盖任意 JS/gojq 分配、缓冲容量或进程 RSS，也不是实机容量测量。HTTP、Stream、WebSocket、gRPC 的输入副本、输出及注入正文均登记；结果及响应回放保持登记直到正文关闭，`bodyBudgetLimit=0` 表示没有全局配额。

保留的数值边界来自格式或表示范围：端口和 gRPC 长度字段、DNS 标签/域名长度、Go 整数与 duration 范围，以及 [RFC 9113](https://www.rfc-editor.org/rfc/rfc9113.html#section-6.5.2) 的 HTTP/2 SETTINGS/帧长度字段。HTTP zstd 保留 [RFC 9659 §3](https://www.rfc-editor.org/rfc/rfc9659.html#section-3) 要求的 8 MiB 最大窗口，采用流式解码；这不限制完整正文长度。`crypto/tls` 的 ClientHello 解析边界由固定 Go 版本决定，见 [Go 1.27.4 源码](https://github.com/golang/go/blob/go1.27.4/src/crypto/tls/conn.go)。Surge iOS/macOS 的容量值不作为 Android 容量依据。

未改变 origin 的请求沿用原出站、解析结果和网络选项；跨 origin 重新进入同一核心，保留入站、来源和应用归属，清除旧目的地/规则缓存并防止递归处理，无直连回退。记录保留原 URL 和命中说明，路由字段表示原连接。

为支持离线静态/脚本 Mock，[rewrite_transport.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/rewrite_transport.go) 对确定按 HTTP 处理且配置了 HTTP 规则的 TLS 连接先完成客户端握手，实际转发时才连接上游。真实上游沿用 MITM 证书校验和 HTTP/2 选项，Mock 不伪造上游 TLS 信息。纯 MITM 使用上游优先握手；启用 HTTP 处理的无 ALPN TCP 流先完成客户端握手并在 100 毫秒窗口内探测 HTTP，未识别时并行尝试上游握手和继续探测，识别 HTTP 后取消探测拨号，原始 TCP 则恢复双向转发。

### 文件和 URL 资源加载

[processing_resources.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/processing_resources.go) 供 Map Local 和脚本共用。`data_type: "file"` 的 `data` 为相对实际配置文件目录的路径或 HTTP(S) URL；文件和脚本源码不设固定容量上限。文件读取、下载及每层解压随实际大小[登记正文缓冲](#json-配置中的-http-改写)。拒绝绝对本地路径、目录逃逸及非普通文件。配置 JSON 的校验、编辑、格式化、导入及应用内备份不读取其引用的文件，不下载或执行代码，缺失资源在运行时处理。Android 的主动本地资源导入负责复制用户选择的文档并写入相对引用，见 [应用导入流程](app.md#配置处理生命周期)。配置导出仅携带引用，不打包实际文件或下载缓存。

本地 Map Local 每次命中重新读，按后缀推断 MIME，显式 Content-Type 优先；内嵌资源引用继承其 data_type。本地脚本编译结果默认缓存到服务结束，`debug: true` 每次重新读/编译。URL 资源在服务成功激活后经当前核心路由自动下载、后台刷新，默认 86400 秒；资源 `update_interval` 或脚本 `script_update_interval` 接受可表示为 duration 的正整数秒。下载由调用方及服务取消，并有 30 秒兜底期限；检测重复 URL/方法的重定向循环并最多跟随 10 跳。同资源合并并发下载，不同资源独立刷新，同一身份使用最短配置间隔，不递归改写/脚本。

URL 内容和成功时间原子存入私有 `captures/resource-cache/`，按资源身份哈希命名，不设累计磁盘配额。处理配置激活时按当前引用集合清理过期身份及未提交的 `.pending`；只处理缓存拥有的 64 位十六进制文件名，不删除无关文件、目录或符号链接，不淘汰仍在引用的最后可用版本。缓存写入与清理共用锁，保持临时文件、同步及原子替换。更新、磁盘提交或新脚本编译失败保留上次可用缓存；无缓存时，Map Local 跳过并回到上游，脚本保留报文，均告警。首次命中可能等待下载，加载也计入用户脚本期限；有缓存则使用缓存并后台刷新。停止/重载取消下载、等待后台退出。清空抓包不删除缓存；目录和备份边界见 [应用生命周期](app.md#配置处理生命周期)。

后台刷新尚未到期时不重读磁盘或编译脚本。URL 脚本默认按资源身份及内容 SHA-256 缓存编译结果，命中磁盘或重新下载相同内容时复用；`debug: true` 每次重新编译。每个资源仅保留当前一份编译结果，随服务结束释放，重载后首次读取重新编译。新下载脚本只有编译及磁盘提交均成功才更新编译缓存；各次执行仍使用独立 Goja VM。

### 独立脚本与 Cron

`experimental.scripts` 定义见 [script_config.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/script_config.go)，示例见 [examples/scripts.json](examples/scripts.json)。`enabled` 默认 false，分别用 `http`、`stream`、`cron`、`event`、`generic` 数组配置 HTTP、TCP/WebSocket 消息、定时、事件及手动脚本；任务、资源数量、源码和 JSON 不设固定配额。每条规则从 `source`、`resource`、`script_path` 中选一个：非空内联源码、字典资源引用、文件/URL 路径。包括禁用任务在内，校验编译内联代码、事件名和时间表达式，外部源码按[资源加载](#文件和-url-资源加载)在运行时处理。

`ports`/`packages` 限制被处理的 HTTP、TCP/WebSocket 流，默认端口同改写，不限制脚本主动请求。被拦截正文及脚本输出 `max_body_bytes` 缺省、`0` 或 `-1` 不限制，正整数按字节限制，HTTP/Stream 规则可覆盖。主动 HTTP 客户端可独立配置限额。

HTTP 规则指定 `pattern` 或 [复合 `match`](#json-配置中的-http-改写)、`phase`（request/response）、可选 `name`/`disabled`，每个方向按列表顺序执行全部匹配脚本；匹配使用原报文快照，后条读取前条已经应用的 URL、头和正文。显式中止或生成本地响应结束请求链。HTTPS 必须另启 MITM 并匹配域名。[script.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/script.go) 提供：

- `$request` 有 url/method/headers/id；请求阶段 `requires_body: true` 时有 body（空正文为 `""` 或空 Uint8Array），响应阶段 request 不带正文；URL 是前序规则处理后的值。
- `$response` 有 status/headers，`requires_body: true` 时有 body，包含前序正文规则和 jq 的结果；空正文仍提供空字符串或空 Uint8Array。
- `$done()`/`$done({})` 保持当前报文并结束执行；请求可返回 url/headers/body/response/abort，以及 B-box 的 method；响应可返回 status/headers/body/abort。Mock response 支持 status/headers/body，状态码 200～999。`abort: true` 终止当前 HTTP/1 连接或 HTTP/2 流。
- body 默认 UTF-8，`binary_body: true` 用 Uint8Array。替换当前 body 要求 requires_body，Mock response.body 不要求读取请求正文。
- `full_headers: true` 以 `{field,value}` 数组保留重复头，返回值接受数组/对象，普通输入对象每字段只取首值。
- 各类脚本均提供 `$environment["surge-version"] = "B-box"`，供 BoxJS 等脚本选择 Surge 兼容的 HTTP 和持久存储接口。该字符串是兼容标识，不是 Surge 版本号；不提供虚构的构建号或 Surge 控制 API。
- 非空 `argument` 通过 `$argument` 提供；未配置或为空时不注入该全局，避免脚本把缺省参数当成空 JSON。`$script` 有 name/type/binaryBodyMode/startTime/sessionID，name 优先取配置名称，startTime 为 Unix 秒数，sessionID 每次执行独立生成。console.log/info/warn/error/debug 进入服务日志，对象按 JSON 输出，不设每次执行的条数或单条截断配额；HTTP 脚本 `debug: true` 还将同一内容附到请求备注。

各类脚本的 `timeout_ms` 均默认 5000，正整数使用可表示的毫秒期限，`-1` 不增加期限；资源加载、网络、定时器和执行共享调用方期限及服务取消。每次使用独立 Goja VM，不设固定解释器数量或 B-box 调用栈配额。JS 原生正则在回溯循环中检查同一 VM 的中断，不另加匹配时限；一个 VM 的取消不会影响共享编译代码的其他 VM。Goja 并非 WebView 或进程级内存隔离。

Cron 规则含 `cron`、可选 `name`/`disabled`、`timezone`、`argument`、`timeout_ms` 和源码字段。支持五段“分 时 日 月 周”或六段“秒 分 时 日 月 周”，范围、列表、步长及月份/星期名称；IANA 时区未指定时跟随 Android 当前时区，时区/时钟广播更新调度，包含 tzdata；系统时间回拨重新计算下一次执行，无到期补跑。没有 Cron 或任务均显式指定时区时，不校验无关的设备时区。`$cronexp` 是原表达式，`$script.type` 为 cron，无 `$request`/`$response`。常规 HTTP、自动 Cron 和自动事件执行不注入 `$trigger`。

[调度器](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/script_cron.go) 只在本地服务启动成功后运行；重载/停止取消任务并等待退出，抓包启停不重置调度。不同到期任务独立开始，不经过固定 worker 配额或排队；同任务仍在运行时跳过重复到期并记日志，防止自身重叠。设备休眠错过周期不补跑、不申请系统唤醒；必须调用 `$done`，异常及用户期限超时进入日志。

各类脚本通过 `PlatformInterface.ReadScriptPlatformInfo()` 取得执行时真实 `$environment.system/language` 与 `$network["cellular-data"].carrier/radio`；Android 使用当前系统/应用语言与默认底层网络，读不到无线制式或没有权限时保持空，不主动请求电话权限。`$network` 同时保留当前接口地址、DNS 和核心已取得的 Wi-Fi 信息。`network-changed` 的 `$event.data` 保留原有触发时快照字段，并增加 `before` / `after`；快照深拷贝防止脚本污染后续事件。前后快照是 B-box 扩展，可能与稍后执行时的 `$network` 不同。

`$notification.post(title, subtitle, body, options)` 支持 `action: open-url/clipboard`、`url` / `text`、`media-url` 或 `media-base64` / `media-base64-mime`、`auto-dismiss`、`sound`。链接限无凭据 HTTP(S)，媒体形式互斥，文字总量 64 KiB、URL 8 KiB、媒体编码/解码后最多 2 MiB；只接受受支持的静态图片。URL 媒体复用实例路由与证书信任、脚本取消和 `http_client.allowed_origins`，最长 10 秒，重定向链最多发出 10 次请求，禁止另走 Android 直连。`sound` 默认 true、`auto-dismiss` 默认 false 是 B-box 约定；Android 的复制预览、10 秒自动消失和图片解码限制见 [平台实现](app.md#模块导入与面板)。`$done` 参数错误可被 JS 捕获并修正后重试；console 使用宿主保留的 JSON 序列化函数，不受脚本覆盖全局 JSON 影响。

#### 事件与手动调试

`event` 任务的 `event` 字段必填，支持下列三个名字；其他事件拒绝保存。事件与 `generic` 任务共用可选的 `name`、`disabled`、`argument`、`timeout_ms`、源码、资源刷新、`debug`、`http_client` 及 `storage_namespace` 字段，不配置 HTTP 匹配或 Cron 时间表达式。

| 事件 | 触发边界 |
| --- | --- |
| `network-changed` | 默认/自动接口监控通知接口或 DNS 更新；关闭 `auto_detect_interface` 且指定 `default_interface` 时跟随绑定接口的离线、恢复、索引、MTU、地址等状态，不接收无关接口或 DNS-only 通知。初始接口确认不作为切网事件 |
| `engine-started` | 核心成功启动并激活本配置处理后触发一次；此时默认接口的首次确认已完成，缺少网络仍可能处于内核暂停网络状态 |
| `profile-reloaded` | 已运行核心成功重载并激活新配置后触发一次；初次启动不作为重载，核心校验或启动失败不执行该配置的事件脚本 |

事件注入 `$event = {name: "事件名", data: {...}}`，除 `network-changed` 的真实网络快照外 data 为空对象；`$script.type` 为 event。`generic` 的 `$script.type` 为 generic，只按用户请求运行，不随启服、切网或 Cron 自动运行。两类任务均无 `$request`/`$response`；源码加载、HTTP 客户端、存储和定时器复用现有实现，无须启用 MITM 或记录。

[统一任务执行器](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/script_tasks.go) 按任务类别及原配置数组下标登记运行，同名或未命名任务仍可分别选择。Cron 自动调度、事件触发及手动执行共用同任务互斥：运行中收到自动触发时跳过并记录原因，手动重复请求明确失败；不同任务独立开始。停止/重载先关闭准入，再取消并等待全部调用退出，旧处理实例的迟到网络回调不能触发新配置；抓包启停不重置这些任务。

`CommandServer.NewUIScriptTask(type, index)` 返回可取消的手动任务，`Run()` 等待并返回包含 `result`（`$done` 参数的 JSON 字符串）、`error` 和 `logs`（本次 console 文本数组）的 JSON；`Close()` 发出取消，`Join()` 等待源码、VM、定时器及网络清理完成。只接受当前已激活的 Cron/event/generic 任务，停服、重载、脚本未启用、任务禁用、非法下标及 HTTP 类型均拒绝。Android 对当前本地配置和修订的复核见 [应用生命周期](app.md#配置处理生命周期)。

手动任务、出口探测及记录开始共享稳定实例的生命周期读锁，普通探测或记录操作不会误报服务变化；重载、停服的写锁已排队或正在持有时立即拒绝脚本准入，不等待后按新配置的相同下标执行。记录设置和探测成员仍由各自的锁串行维护。

手动运行注入 `$trigger = "editor"`；Cron 仍有 `$cronexp`，事件的 `$event.name` 为 `manually`、`data` 为空对象。必须调用 `$done`，结果无法 JSON 编码时作为执行错误返回；失败和超时保留此前 console 输出。调试输出随调用返回，也继续写入现有服务日志，不保存独立调试历史。界面对字符串及 `{title, content}` 结果提供可选中、可复制的显示，空值显示“无输出”，交互见 [脚本配置](flclash.md#配置页与内核差异)。事件名、手动上下文与 Generic 语义核对 Surge 官方 [Event](https://manual.nssurge.com/scripting/event.html)、[Generic](https://manual.nssurge.com/scripting/generic.html) 及 [Cron](https://manual.nssurge.com/scripting/cron.html)，固定 FlClash 设计参考与源文件哈希见 [来源清单说明](flclash.md#参考版本与来源清单)。

#### TCP/WebSocket 消息脚本与注入

`experimental.scripts.stream` 为 [script_stream.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/script_stream.go) 定义的独立数组，每项沿用脚本的 `name`、`disabled`、`source`/`resource`/`script_path`、资源更新、`timeout_ms`、`argument`、`debug`、`http_client` 和 `storage_namespace`。`type` 为 `tcp` 或 `websocket`，`direction` 可省略或为 `client`/`server`，`pattern` 匹配完整 TCP/TLS/WS/WSS URL，省略匹配全部。`binary_body` 控制输入为 UTF-8 字符串或 `Uint8Array`；非 UTF-8 消息需要二进制模式。`max_body_bytes` 省略或为零时继承 section 的用户限额，`-1` 不限。匹配规则按配置顺序执行，每条规则按前序结果检查正文限额；WebSocket 预加载仅采用首条匹配且启用规则的输入限额。无抓包时脚本仍可处理流量；HTTPS/WSS/非 HTTP TLS/HTTP/3 解密仍要求命中独立 MITM。

每次调用得到 `$message`，包含 `body`、`type`、`direction`、`opcode`、`url`、`streamId`、`parentId` 和 `id`；`id` 在同一消息的规则间保持一致，不同消息独立，有录制记录时使用该消息的记录 ID。`$done()` 保留原数据；`$done({body: ...})` 用字符串或 `Uint8Array` 替换；`drop: true` 丢弃当前消息；`abort: true` 终止连接；`inject` 数组在当前消息后发送额外数据，每项必须带 `direction` 和 `body`，WebSocket 的 `opcode` 可为文本 `1` 或二进制 `2`。注入不再运行同一消息脚本，避免递归；每次执行的注入累计遵守用户 `max_body_bytes`，空消息按 1 字节计数。TCP 按当前读取数据块调用，不保证业务协议的消息边界；WebSocket 在完整分片消息上调用，注入等待当前输出消息结束。普通脚本异常或超限保留原消息并记录原因，显式 abort 或连接取消终止流。运行时、HTTP 客户端、持久存储和取消沿用既有脚本生命周期。

```json
{
  "type": "websocket",
  "name": "WebSocket 示例",
  "disabled": true,
  "direction": "client",
  "pattern": "^wss://example\\.com/",
  "binary_body": false,
  "source": "if ($message.body === 'ping') $done({body:'hello', inject:[{direction:'server', opcode:1, body:'pong'}]}); else $done();"
}
```

[stream.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/stream.go) 为当前引擎登记活跃流；`NewUICaptureInjectTask().Inject(streamId, direction, opcode, dataBase64)` 通过 [可取消绑定](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_capture_inject.go) 向明确的活跃流注入数据，TCP 使用 opcode `0`。`client` 模拟客户端发送到上游，`server` 模拟上游发送到本机应用。过期流、服务替换、非法方向、二进制格式或 WebSocket 文本编码均拒绝，不重启服务或录制。每方向写入串行化；取消 TCP 注入中断本次写入并恢复写期限，取消无法单独中断的 WebSocket 写入会结束该连接。界面及平台任务的定向取消见 [应用说明](app.md#请求抓取与-mitm)。

#### 请求重放与 HTTP 断点

[replay.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/replay.go) 将一条已记录的 HTTP 请求经当前 sing-box 路由重新发送，并保存为新记录。`ReplayOptions` 为严格 JSON，可含 `method`、`url`、`headers`（`name`/`value` 数组）和 Base64 的 `body`；省略的字段沿用记录值，替换正文上限 1 MiB。仅解析出的 HTTP 请求可重放，仅域名记录、raw TCP 和非 HTTP 协议被拒绝。URL 须为不带凭据和片段的绝对 HTTP(S) 地址；记录的请求头被截断时必须提供 `headers`，记录正文不完整、被截断或带请求 trailer 时必须提供替换 `body`。`Upgrade` 请求不能重放；`Content-Length`、`Transfer-Encoding`、`Trailer`、`Connection`（及其声明的逐跳头名）、`Proxy-Connection`、`Keep-Alive` 由发送端重新决定，`TE` 仅保留 `trailers`，提供替换正文时移除 `Content-Encoding` 及与旧正文绑定的完整性/范围头（`Content-MD5`、`Digest`、`Content-Digest`、`Repr-Digest`、`Content-Range`）并写入备注。修改 URL 且未将 `Host` 改为新值时，`Host` 自动跟随新 URL；若当前存在 MITM 配置，重放的 HTTPS 传输一并继承其上游 H2 与证书校验策略。

新记录的入站为 `b-box-replay`、来源为 `Replay`、无应用 UID，备注注明原请求 ID；重放不经过配置改写、脚本和断点，重定向只记录不跟随。`Store.Compose` 共用同一路由、逐跳/正文头清理、MITM 策略继承、耗时测量与录制落库管线，直接按 `ReplayOptions`（必填 `url`、`method` 缺省为 `GET`）构造并发送自定义 HTTP(S) 请求，记录来源为 `Composer`。`ReplayResult` 返回新记录 `id` 和 `status`；发送失败时记录仍然存在，结果同时带 `id` 与 `error`。`CommandServer.NewUICaptureReplayTask()` 需要运行中的服务实例，[绑定](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_capture_replay.go) 以 `b-box-replay` 入站上下文调用 `RouteConnectionEx`；`Replay(id, optionsJSON)` 与 `Compose(optionsJSON)` 每个任务只能调用一次，`Close()` 取消在途发送，停服时关闭全部任务并等待路由退出。

[breakpoint.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/breakpoint.go) 在处理引擎内暂停匹配的 HTTP 请求或响应。`BreakpointConfig` 为严格 JSON：`enabled` 和至多 64 条 `rules`，每条含 `enabled`、可选 `url`（对绝对请求 URL 的不区分大小写子串，或 `regex: true` 时的 Go 正则表达式，至多 2048 字符，空为任意）、可选 `method`（合法 token，转为大写）、可选 `status`（响应状态码过滤，如 `404`、`5xx`、`400-499` 及逗号列表，要求启用 `response`）以及 `request`/`response`，两个阶段至少选一。设置只保存在进程内存，不写入配置或数据库。仅正在录制的交换会暂停，同时至多保留 64 条；超出时记录备注并直接转发。请求在配置改写和脚本之后、发往上游之前暂停，本地应答的请求不暂停；响应在响应脚本之后、返回客户端之前暂停，101 响应不暂停。

`PausedMessage` 含 `id`、`exchangeId`、`phase`、`pausedAt`、`method`、`url`、响应的 `status`、`headers`（请求阶段包含可见 `Host`）、`bodyEditable`、`bodyBytes` 及可选 `contentLength`；单条读取在正文可编辑时另带 Base64 的解码后 `body`。超过 1 MiB、`206 Partial Content` 或不满足正文读取条件的流式正文（如 SSE/gRPC）不可编辑并原样转发，HEAD 响应没有正文。正文由后台预读，5 秒内未到齐的正文同样按不可编辑的流暂停，消息头此时即进入暂停列表，读端可直接消费已缓冲字节而不会等待后台读取结束。`BreakpointDecision` 的 `action` 为 `continue`、`abort` 或（请求阶段）`respond`：继续时请求阶段接受 `method`（不能改为 CONNECT）、`url`、`headers`（含显式修改 `Host`）、`body`，响应阶段接受 `status`（200–599）、`headers`、`body`；请求阶段 `respond` 接受 `status`（200–599）、`headers`、`body`，直接返回本地模拟响应而不连接上游，并跳过后续响应改写与响应断点；跨阶段字段、不可编辑正文的 `body`（`respond` 除外）和非法值在 `ResolveBreakpoint` 中拒绝并保持暂停，不使交换失败。`Content-Length`、`Transfer-Encoding`、`Trailer`、`Content-Encoding` 始终跟随实际转发的正文。等待在收到决定、客户端放弃、显式全部放行或引擎结束时终止；录制启停切换使用代次核对避免旧连接滞留暂停列表；请求阶段的预读失败视为客户端已断开并释放暂停槽位，客户端已放弃的消息拒绝新的决定。关闭断点、调用 `ReleaseBreakpoints`（保持规则开启）或停止录制会原样放行全部暂停消息。记录备注标明暂停阶段及是否被修改，中止以 `HTTP exchange aborted at breakpoint` 结束交换。

[libbox 绑定](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_capture_breakpoint.go) 提供 `ValidateUICaptureBreakpoints`、`SetUICaptureBreakpoints`、`ReleaseUICaptureBreakpoints`、`ReadUICaptureBreakpoints`、`ReadUICapturePausedMessage` 和 `ResolveUICaptureBreakpoint`；抓包状态 JSON 增加 `breakpointRules`（断点开启时的启用规则数）和 `pausedMessages`。平台桥接见 [应用说明](app.md#请求抓取与-mitm)，界面见 [flclash.md](flclash.md#导航与交互约定)。

[throttle.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/throttle.go) 在路由器入口 [route.go](https://github.com/giturass/sing-box/blob/b-box/route/route.go)（通过 [b_box_httpdebug.go](https://github.com/giturass/sing-box/blob/b-box/route/b_box_httpdebug.go) 的 `wrapThrottledConn`）为匹配的路由 TCP 连接提供进程级弱网模拟（下行/上行 KB/s 令牌桶限速、往返方向切换附加延迟 `latencyMs` 与可选 `*`/`?` 主机通配符范围）。禁用时仅一次原子指针读取，零开销；封装连接实现 `Upstream() any` 保留 tracker/握手解包，关闭或停用/更新配置立即唤醒在途休眠。[libbox 绑定](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_capture_throttle.go) 提供 `ValidateUICaptureThrottle`、`SetUICaptureThrottle` 与 `ReadUICaptureThrottle`；抓包状态 JSON 增加 `throttleActive`、`throttleDownloadKBps`、`throttleUploadKBps` 与 `throttleLatencyMs`。

#### 一元 gRPC 正文脚本

[grpc_body.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/grpc_body.go) 为 HTTP 脚本增加 B-box 的 `grpc_mode: "unary"`，同时要求 `requires_body: true` 和 `binary_body: true`。仅给已知的一元 RPC 方法配置此选项；HTTP Content-Type 不包含一元/流式调用信息，不能据此自动判断。默认继续透传 gRPC，普通 Body Rewrite/jq 不直接修改其分帧。示例见 [grpc-scripts.json](examples/grpc-scripts.json)。

支持 `application/grpc`、`application/grpc+*`、二进制 `application/grpc-web[+*]` 和 `application/grpc-web-text[+*]`。原生 gRPC 脚本接收完整的单个消息帧，与 Surge 二进制正文一致：第一个字节为压缩标记，后四字节为大端消息长度，其后才是 Protobuf 或其他消息内容。gRPC-Web 将尾部状态帧留在传输层；text 形式在进入脚本前解码 Base64，支持消息内部的独立填充块。脚本接收/返回相同的单消息帧格式，传输层随后追加原有状态帧并恢复 Base64。

校验输入和输出的消息数、标记和长度；压缩消息支持 `grpc-encoding: gzip/deflate`，同时检查压缩前后限额。脚本自己解析消息；`$utils.ungzip` 可处理 gzip，其他消息解码器由脚本提供。替换消息时必须更新四字节长度及压缩标记，返回未压缩消息应使用标记 0。HTTP 的 `Content-Encoding` 与消息的 `grpc-encoding` 分别处理。替换后保留 HTTP trailers（包括真实 `grpc-status`、`grpc-message` 和状态详情）及 gRPC-Web 尾帧；无需伪造成功状态。有 HTTP trailers 时去掉固定 Content-Length，由传输层正确结束消息。

无消息、多个消息、损坏分帧、不支持的压缩或响应超过用户限额时均跳过脚本、记录原因并保留原文；请求正文及解压消息超过用户限额仍返回 413。非法输出拒绝转发。`$done()`、异常等未提供替换正文时保留原有压缩和传输字节。读取使用当前请求的取消，不增加固定正文期限；声明为 unary 的调用必须等完整正文才能处理，不能将此模式作为流式处理。SSE 和持续流式 RPC 的正文改写不在本次支持范围。

协议依据为 gRPC 官方 [HTTP/2 协议](https://github.com/grpc/grpc/blob/master/doc/PROTOCOL-HTTP2.md) 和 [gRPC-Web 协议](https://github.com/grpc/grpc/blob/master/doc/PROTOCOL-WEB.md)。Surge 脚本行为对照官方 [HTTP 请求](https://manual.nssurge.com/scripting/http-request.html)、[HTTP 响应](https://manual.nssurge.com/scripting/http-response.html)及 [JavaScript API](https://manual.nssurge.com/scripting/api.html)。B-box 不提供 WebView/Node 或完整 Surge 控制 API；`reject-200`/`reject-dict` 是 B-box 空响应动作，不将它们记为 Surge 官方 URL Rewrite 类型。

#### B-box 模块

B-box 模块文件使用 **`.bbmd`** 扩展名，内容为 UTF-8 JSON。模块直接声明当前 sing-box/B-box 已有选项，不解析或转换 Surge 分节文本、策略名称、参数占位符或行规则。完整示例见 [example.bbmd](examples/example.bbmd)。

文档根对象必须包含 `"format": "b-box-module"`、`"version": 1`，可填写 `name`、`description`。当前贡献范围如下；数组中的规则使用对应原生 JSON 对象及规范小写字段名，资源/附件名及 HTTP 头字典保持原样；大小写别名不能绕过文件隔离，未知字段、重复键、非法类型、未知版本或任一无效条目使整个模块校验失败。完整文档先经标准 `encoding/json` 语法检查，再保留数字并检查重复键，深度边界沿用原生 JSON 解码器。

| 模块字段 | 当前能力及合并方式 |
| --- | --- |
| `dns.servers` / `dns.rules` | 原生 DNS 服务器追加、DNS 规则前插 |
| `route.rule_set` / `route.rules` | 原生规则集追加、路由规则插入基础配置开头的 sniff/hijack-dns 序列之后；支持 inline 和 remote 规则集，不支持需要模块文件落盘的 local `path` 或 remote `initial_path` |
| `mitm.hosts` | 严格校验的主机模式放在基础列表之前，保留模块顺序；不修改协议/证书选项 |
| `http_rewrite` | URL、Header、Body、Map Local、Map Remote 对象数组前插，以及原生 `resources` 字典 |
| `scripts` | HTTP 和 TCP/WebSocket `stream` 数组前插；Cron、event、generic 追加到基础任务后；支持原生 `resources` 字典 |
| `panels` | JSON 面板对象，绑定本模块内唯一同名的 generic 任务 |

模块按列表顺序合并，模块内数组顺序保留。DNS 服务器、规则集和策略引用保持原生标签；重复标签和缺失引用由完整配置检查报错，不生成 `DIRECT` 出站或猜测策略。模块不能设置全局 `enabled`、处理端口/应用范围、正文限额、基础 DNS/路由默认策略、入站或代理节点；对应设置继续由配置页面管理。启用模块不会替用户打开 MITM、HTTP 改写或脚本总开关。

`experimental.modules` 在所属配置中保存唯一 `id`、`name`、`enabled`、JSON 原文 `content`、可选来源 `url`、`updated_at`（Unix 毫秒）和按文件名索引的 base64 `attachments`。格式化、导出和备份保留模块文档，不将贡献规则写回基础配置。检查、CA 需求判断和服务启动共用 [ui_modules.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_modules.go) 的展开函数，禁用或移除后对应贡献消失；数字通过 `UseNumber` 保留，JSON 注释及本地节点标记仍遵循配置自己的保存规则。

模块中的 `script_path` 及资源/Map Local 的 `data_type: "file"`、`data` 使用现有资源模型：HTTP(S) 地址直接使用，远程相对地址相对于模块来源 URL 解析，本地相对地址先按字面文件名匹配该模块附件（支持 `#`、`?`、`%`、`:`），脚本附件还须为 UTF-8。模块来源 URL 不接受用户名、密码或片段。本地附件内嵌为 base64 或脚本源码，不读取配置目录里的同名脚本/数据文件。脚本命名空间按模块 ID 与声明的命名空间隔离，不与主配置或其他模块共用；资源字典按模块 ID 隔离，并只改写显式 `resource` 引用；同名资源不会替换基础配置或其他模块的资源。校验不下载资源或执行脚本，运行中资源的缓存、取消及失败恢复沿用[既有加载器](#文件和-url-资源加载)。

面板字段为 `name`、`title`、`content`、`style`、`script`、`update_interval`；`style` 可为 `good`、`info`、`alert`、`error`，不接收 SF Symbol 或 Surge 面板字段。脚本绑定缺失、重名或面板名重复时报错。面板和模块详情的 generic/Cron/event 下标包含基础任务、前面已启用模块及禁用任务占位；首项下标 `0` 同样显式序列化，界面不猜测缺失下标。描述中的脚本及绑定面板还带有原生 `disabled` 标记，界面据此控制运行入口；执行继续复用真实服务的互斥、取消和生命周期检查。

新描述绑定为 `DescribeModule`、`DescribeProfileModule`、`DescribeProfileModulePanels`；返回原生贡献项、脚本种类/下标和面板。Surge 模块及旧 `arguments` 字段直接废弃，不提供兼容解析、迁移或转换。非 B-box 格式和无效内容返回错误诊断，导入、更新和启用均须拒绝；有效配置展开遇到启用的无效模块同样报错，不能静默跳过或只应用部分内容。界面与平台事务见 [模块管理](flclash.md#b-box-模块)和 [Android 桥接](app.md#模块导入与面板)。

[ui_modules_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_modules_test.go) 的原生模块回归由统一工作流的 `^TestUI` 步骤运行；旧 Surge 目录转换回放工具已移除，历史结果不能作为 `.bbmd` 模块的验证结论。

#### 脚本解压工具

[script_utils.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/script_utils.go) 向各类脚本提供 `$utils.ungzip(Uint8Array)`，支持 TypedArray 子视图，成功返回 Uint8Array，参数无效、gzip 损坏或取消返回 null。不设固定输出容量，读取计入正文缓冲统计，成功结果的登记持有至当前 VM 结束，失败立即释放。它不增加任意文件或设备控制能力。

#### 脚本 HTTP 客户端

各类脚本共用 [script_http.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/script_http.go)：`$httpClient.get/post/put/patch/delete/head/options(url或选项对象, callback)`。网络在 worker 异步执行，JS 回调在本次 VM 事件循环顺序执行，网络等待期间顶层代码和定时器可继续运行。回调为 error/response/data；成功时 error 为 null，response 有 status/headers，data 默认为 UTF-8；失败时 error 为字符串、response 为 null、data 为 undefined。

| 选项 | 行为 |
| --- | --- |
| `url` / `headers` / `body` | HTTP(S) URL，头接受对象或完整头数组；body 支持字符串、JSON 对象/数组、TypedArray 子视图；对象自动序列化并在缺少类型时设 application/json |
| `timeout` | 单次请求秒数，默认 5，接受可表示的正数或 `-1` 不增加期限，同时受脚本总期限约束 |
| `auto-redirect` / `auto-cookie` | 默认 true；检查重定向循环，最多跟随 10 跳，307/308 可重放正文；Cookie 在同次执行内共享，可分别关闭 |
| `binary-mode` / `full-header-mode` | 默认 false；分别返回 Uint8Array 或保留重复响应头的 `{field,value}` 数组 |
| `insecure` | 默认 false；true 仅关闭该客户端请求的 TLS 证书校验 |
| `policy` | 当前实例中真实 outbound tag（含 selector）；未知 tag 回调报错，无直连回退。不支持 Surge `policy-descriptor`，会明确报错 |

`$httpClient` 将 `X-Surge-Skip-Scripting` 作为本地控制头处理：接受布尔值或字符串 `true`/`false`，不向目标服务器发送。B-box 的脚本请求始终不递归进入脚本；此头不会改变路由、目标限制或证书校验。其他头仍须是有效字符串。

各类脚本默认允许经核心主动联网。`http_client.allowed_origins` 可限制精确 HTTP(S) origin：省略/null 不限制，显式 `[]` 禁止，格式化保留区别。不设条数配额，无通配符、凭据、非根路径、查询或片段；规范化大小写、末尾点及默认端口，不能用 Host 或重定向越过限制，每跳校验。允许列表与 MITM 域名独立。

脚本不设固定并发请求数；`http_client.max_requests` 可显式设正整数限制累计调用，失败和被拒绝调用也计数。客户端 `max_body_bytes` 缺省、`0` 或 `-1` 不限制，正整数限制输入/输出，与拦截正文限额独立。准入及复制前检查见[正文记账](#json-配置中的-http-改写)，worker 与回调交接同一登记，待回调队列不按固定数量丢弃事件。`$done`、异常、超时、取消和停服结束在途网络并释放队列及登记。

每次 HTTP 调用独立登记 Transport 的完整拨号回调。请求结束时先取消单次上下文、关闭新拨号准入并关闭空闲连接，再等待已准入的路由及其取消后的连接清理；脚本 Join 和停服不能把 `client.Do` 已返回当作实际路由退出。此等待不阻塞其他脚本的 HTTP 调用。

响应按 Content-Encoding 解码，传输字节及各层解码结果分别检查客户端限额，编码/层数/完整性见[共用解码器](#httphttps-请求调试)。未知、损坏、截断编码、超限或非 UTF-8（未设 binary-mode）回调报错，不返回部分正文。客户端不添加 Accept-Encoding，保留脚本显式值；解压成功移除 Content-Encoding/旧 Content-Length。HEAD/204/304 返回空正文并保留表示元数据。

无 policy 时以 `b-box-scripts` 入站上下文重新匹配当前实例路由、使用其证书库，不新增监听器、不回退设备直连、不递归改写/脚本/记录。指定 policy 由同一实例的对应出站拨号；两种路径都在[共享路由生命周期](#出口-ip-和质量查询传输)登记，核心关闭前等待其退出。

#### 脚本持久存储

内联脚本身份按去除位置/注释信息的 AST 编码；数值溢出为 Inf/NaN 时使用稳定标记，不再退回受注释影响的源码哈希。升级前旧版本仅保存原源码 SHA 的存储，无法从不可逆哈希恢复已经修改过的历史源码；当前源码对应旧键可自动迁移，其他旧值保留供查看，不猜测合并。需跨实际源码版本稳定共享时显式设置命名空间及键。


[script_storage.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/script_storage.go) 默认共享 `default` 命名空间；`storage_namespace` 使用非空 ASCII 字母、数字、点、下划线或连字符，首字符为字母/数字。规则只能用固定命名空间，不能枚举/切换；非模块脚本的同名空间在本机配置及各类脚本间共享，模块命名空间按上述模块规则隔离。名称用于私有文件名，实际文件系统错误继续报告，不另设经验长度上限。

- `$persistentStore.read(key)` 返回字符串，不存在为 null，空字符串有效；`write(value,key)` 成功为 true，字符串原样写入，其他可序列化值按 JSON 写入，null/undefined 删除。省略 key 按脚本身份生成，同一文件/URL 的各类脚本共享；内联脚本按忽略注释和源码位置的 AST 生成默认 key，改注释/改名/排序不改变；兼容迁移原源码哈希键。
- 读取失败抛异常；存储不可用、值无法序列化或 I/O 写入失败为 false，I/O 首次失败记日志；非法 key 抛异常。key 为非空合法 UTF-8 字符串，不用作文件路径。不设调用次数、键/命名空间数量、键/值长度或空间容量配额。
- 写入持锁读取最新数据，同步临时文件并原子替换后才更新内存。等锁和提交前检查取消；每次调用独立原子化，read 后 write 不是事务，成功写入不因脚本异常/非法 `$done` 回滚。
- 打开时校验版本及内容，损坏命名空间改名为 `.corrupt-*` 隔离并保留，健康文件继续工作；快照符号链接隔离且不跟随，专用目录符号链接拒绝打开；中断写入不提升为快照。移除规则不自动删数据，删除最后一键释放空间。目录、备份和清理见[应用生命周期](app.md#配置处理生命周期)。

#### 脚本定时器

[script_timers.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/script_timers.go) 提供 `setTimeout(function,delayMs,...args)`、`setInterval(function,delayMs,...args)` 和可互换句柄的 `clearTimeout`/`clearInterval`。回调须为函数，不执行字符串；delay 默认 0，接受可表示为 duration 的非负有限毫秒数，实际最小调度间隔 1 毫秒。

待执行定时器、累计注册及回调次数不设固定配额。顶层返回后，定时器和 HTTP 回调在同一事件循环运行，可调用 HTTP、存储和 `$done`。重复定时器从回调结束后计下一次，不补跑错过间隔；不延长调用方期限、不跨执行/重启保存、不提供系统唤醒。无待执行定时器、HTTP 调用和排队回调且未调用 `$done` 时立即报错退出，`timeout_ms: -1` 也不会留下空闲任务槽；它与 Cron 日历调度独立。

上述语义对照 2026-11-05 的 Surge [HTTP Processing](https://manual.nssurge.com/http/overview.html)、[URL Rewrite](https://manual.nssurge.com/http/url-rewrite.html)、[Header Rewrite](https://manual.nssurge.com/http/header-rewrite.html)、[Body Rewrite](https://manual.nssurge.com/http/body-rewrite.html)、[Map Local](https://manual.nssurge.com/http/map-local.html)、[脚本概览](https://manual.nssurge.com/scripting/overview.html)、[请求](https://manual.nssurge.com/scripting/http-request.html)、[响应](https://manual.nssurge.com/scripting/http-response.html)、[Cron](https://manual.nssurge.com/scripting/cron.html)及 [JavaScript API](https://manual.nssurge.com/scripting/api.html)。B-box 使用 JSON 和 Goja，不沿用仅有 iOS/macOS 出处的固定容量配额；用户配置的正文限制及执行期限继续生效。核心不读取 Surge INI，改写列表保留独立[单行写法](#surge-行写法)；不提供 Node.js 或完整 WebView/Surge API，也不引入 Mihomo 覆写。

核心固定 [Goja a177d211bf606f6275674a35bc0d31d8ee0ee396](https://github.com/dop251/goja/tree/a177d211bf606f6275674a35bc0d31d8ee0ee396)、[regexp2/v2 v2.11.0](https://github.com/dlclark/regexp2/tree/v2.11.0)、[gojq v0.12.17](https://github.com/itchyny/gojq/tree/v0.12.17)、[timefmt-go v0.1.6](https://github.com/itchyny/timefmt-go/tree/v0.1.6) 和 [robfig/cron v3.0.1](https://github.com/robfig/cron/tree/v3.0.1)。核心 `go.mod` 的最低 Go 版本为 1.26.11，CI 工具链见[基线与集成方式](#基线与集成方式)；Goja 引入 sourcemap 和 pprof，核心选用 x/text v0.44.0。正文解码复用核心的 [brotli v1.1.0](https://github.com/andybalholm/brotli/tree/v1.1.0) 和 [klauspost/compress v1.20.2](https://github.com/klauspost/compress/tree/v1.20.2)。许可证随 Flutter assets 注册；统一测试和 Release 共用核心准备入口。

核心分支将固定版本的 Goja/regexp2 副本提交在 [.b-box/](https://github.com/giturass/sing-box/tree/b-box/.b-box)，其中已应用取消补丁和 [Goja 扩展](https://github.com/giturass/sing-box/blob/b-box/.b-box/goja/bbox_regexp_interrupt.go)、[regexp2 扩展](https://github.com/giturass/sing-box/blob/b-box/.b-box/regexp2/bbox_context.go)，并由 `go.mod` 的模块替换引用。升级依赖时须重新核对补丁位置、runner 隔离和 VM 中断行为。JS 正则字面量、构造器、`.compile`、match/replace 的取消与并行 VM 回归见 [script_admission_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/script_admission_test.go)。

### 旧抓包配置清理

抓包筛选为应用私有设置。`experimental.http_debug` 已退役，[兼容处理](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_capture_migration.go) 在解析前删除它，不解释、迁移或执行其中规则/脚本。旧本机 HTTPS 设置不会被提升为可执行配置，原子迁移见 [app.md](app.md#请求抓取与-mitm)。

旧 `http_rewrite.mitm` 和 `http_rewrite.scripts` 会移到平级扩展，保留原来的应用/端口/正文范围及脚本资源；原改写关闭时迁移目标仍关闭。旧 MITM 的默认端口（含空/null 列表）显式保留为 80/443/8080/8443，避免变为任意 TLS 端口；域名空列表不解密。存在旧排除项时关闭该 MITM，待用户重新确认允许域名；排除字段被移除。若平级与嵌套字段同时存在则明确报错，不覆盖任一份配置。其他未知字段继续由核心校验。

打开存储时，[存储清理](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/store_migration.go) 删除旧 `wire/` 中以 64 个十六进制字符 ID 命名的 `.wire` 包/密钥日志及 warning.txt，失败返回错误；不读取内容、不跟随符号链接，保留请求及无关文件，仅删除已清空的专用目录。

## Android 自动重定向兼容

当前核心依赖 [sing-tun `f1dd9d4d8bb9b62ab9134ba0d71b220c87af20c3`](https://github.com/SagerNet/sing-tun/tree/f1dd9d4d8bb9b62ab9134ba0d71b220c87af20c3)，模块版本为 `v0.9.7-0.20261130054406-f1dd9d4d8bb9`。该版本的 `redirect_ingress_discard_android.go` 只接受 hash 类型、16 字节 key、8 字节 value 的系统 map；[AOSP Android 15 的实现](https://android.googlesource.com/platform/packages/modules/Connectivity/+/refs/tags/android-15.0.0_r1/bpf_progs/netd.c) 使用两个接口编号。一加 10 Pro / Android 15 的问题报告返回 `type 1, key 16, value 4`，因此会在自动重定向启动时被上游的布局检查拒绝。不能仅按 Android 版本号选择布局。

[兼容补丁](https://github.com/giturass/sing-box/blob/b-box/.b-box/patches/sing-tun-android-ingress.patch) 从 BPF map 元数据读取实际 value 大小，支持单接口编号的 4 字节值及双接口编号的 8 字节值。只处理当前 TUN 的 IPv4 地址，且所有 value 槽位都必须匹配当前 TUN 接口编号；其他 map 类型、key 长度和 value 大小继续报错。保存条目保留原始长度及字节，关闭时只向布局未变且 TUN 接口编号仍匹配的 map 恢复，继续使用 `BPF_NOEXIST` 避免覆盖系统新建条目。不跳过整张系统 map 的校验或清空无关规则。

核心分支将固定版本的 sing-tun 源码副本提交在 [.b-box/sing-tun/](https://github.com/giturass/sing-box/tree/b-box/.b-box/sing-tun) 并应用该补丁，通过核心 `go.mod` 的本地 `replace` 引用副本。升级核心或依赖版本时须以新版本源码重建副本并重新核对补丁，不能静默沿用。该处理用于统一测试中的核心/Android smoke 和独立 Release 构建，不改变核心标签、应用上游或 FlClash 基线。

[布局回归测试](https://github.com/giturass/sing-box/blob/b-box/.b-box/sing-tun/redirect_ingress_discard_value_linux_test.go) 在 Linux CI 中测试生产代码的布局校验、单/双接口归属和恢复条件，覆盖 4/8 字节、未知布局、其他接口、map 大小变化和 TUN 更换。它不操作系统固定路径的 BPF map；一加设备上的实际启动、联网、停服恢复及与其他 VPN 的交互仍需 Root 实机验证。

## 保留与已撤销的差异

2026-10-25 已回退历史 MOD-013 核心裁剪，恢复上游 NaiveProxy、Tailscale、OpenVPN、Snell、OpenConnect、USBIP、Tor、Tailscale/Taildrop 客户端绑定及原生 Shell/PTY。`libbox-trim.patch` 和裁剪专用校验器已删除，不能恢复旧裁剪标签或继续使用当时生成的裁剪 AAR。

当前 legacy 补丁只排除 Android API 21 产物，不裁剪标准核心协议、上游构建标签或已有导出绑定。`ui_*.go` 是对标准核心的新增适配，不能将整个 B-box 核心描述为“与上游完全无差异”。

HTTP 调试的 MITM 域名判断由 [mitm_hosts.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/mitm_hosts.go) 的 Host List 匹配器处理，记录设置只按应用、原始端口和协议筛选。无法检查 ClientHello 时，[mitm.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/mitm.go) 的 `SelectTLS` 直接更新 `skipped` 计数并记录原因。内部无调用辅助函数的清理不改变这些路径、配置字段或 `ui_*` 导出绑定。

## 构建、同步和验证

本节维护核心的构建入口、工作流配置的回归范围和升级步骤。回归文件的存在和下列描述不是通过声明；实际运行的源码 SHA、Actions 结果和未覆盖范围统一维护在 [app.md](app.md#验证与历史记录)。本机构建限制见 [AGENTS.md](AGENTS.md)。

### 构建与工作流

- [Release 工作流](.github/workflows/build-release.yml) 仅手动构建、不运行测试；通过共享构建 Action 使用 JDK 17、版本文件指定的 Go 和 NDK 28.0.13004108，执行上游 `make lib_install` 与 `build_libbox -target android -platform android/arm64`，与 Flutter Release AAR 并行准备。
- [统一测试工作流](.github/workflows/newui.yml) 的 Android job 使用同一构建 Action，核心目标为 `android/amd64`，用于 JVM 及 [Android 模拟器矩阵](app.md#模拟器-smoke-矩阵) 的回归。两种架构的构建均要求不存在 `libbox-legacy.aar`，再将标准产物放到 `app/libs/libbox.aar`。
- 同一工作流的 core job 使用共享准备 Action 检出并核对核心子模块，不构建核心 AAR。所有生产扩展均参与编译，测试按名称前缀或目录自动纳入，不维护具体扩展名的筛选清单。该 job 另以 `go test -race -ldflags=-checklinkname=0 ./dns/transport ./option -count=1 -timeout=3m` 运行上游 DNS 连接复用与配置解码回归，核对坏复用连接重试、未知路由字段拒绝和 `fallback_delay` 兼容/弃用。B-box 回归依次运行：
  1. `go test -ldflags=-checklinkname=0 github.com/sagernet/sing-tun -run '^TestAndroidIngressDiscard' -count=1`：Android ingress-discard map 布局兼容。
  2. `go test -tags=with_xhttp -ldflags=-checklinkname=0 ./experimental/libbox -run '^TestUI' -count=1`：全部 `TestUI` 扩展回归；随后以 `-tags=with_xhttp,with_quic,with_wireguard,with_utls,with_clash_api` 单独运行 `^TestUINode`，核对随发布核心包含的节点协议。
  3. `go test -race -ldflags=-checklinkname=0 ./transport/masque -run '^TestWARP' -count=1 -timeout=3m`，再以 `-tags=with_quic` 运行同一命令；随后执行 `go test -tags=with_xhttp,with_quic -ldflags=-checklinkname=0 ./experimental/libbox -run '^TestUIMASQUE' -count=1` 及 `go test -race -tags=with_xhttp,with_quic,with_wireguard -ldflags=-checklinkname=0 ./experimental/libbox -run '^TestUIWARP' -count=1 -timeout=3m`：WARP MASQUE/WireGuard 注册与配置、认证及 HTTP/2、HTTP/3 隧道。HTTP/3 用例只在 `with_quic` 构建中编译。
  4. `go test -race -tags=with_xhttp -ldflags=-checklinkname=0 ./experimental/libbox -run '^TestUI(Egress|Route|HTTP|Profile|Processing|RuleSet|CaptureBody|CaptureReplay)' -count=1`：路由、出口探测、HTTP 任务、订阅、脚本处理、规则集更新、正文读取及重放任务生命周期的数据竞争；随后运行 `go test -race -ldflags=-checklinkname=0 ./route/rule -run '^TestBboxRuleSet' -count=1`，检查规则集下载串行和缓存失败。
  5. `go test -json -race ./experimental/httpdebug -count=1 -timeout=5m` 与 `go test -json -race -ldflags=-checklinkname=0 ./route -run '^TestBboxHTTPDebug' -count=1 -timeout=5m`，再以 `-tags=with_quic -ldflags=-checklinkname=0` 运行相同两个包：HTTP/TCP/WebSocket 抓取、消息脚本、存储及路由回归；QUIC 构建额外验证真实 HTTP/3 多流、正文、证书校验、离线 Mock、取消与未命中数据报回放。四条命令分为独立步骤并保留 JSON 用例结果；首条实际运行后，其余步骤在前一测试失败时仍执行，前置准备失败或工作流取消时跳过，任何失败继续使核心作业失败。
- 获准本机测试时可使用 [verify_httpdebug.py](tools/verify_httpdebug.py) 以受限并发运行独立的抓取引擎测试，它不构建 Android 绑定。

### 回归文件覆盖

- [ui_rule_set_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_rule_set_test.go) 覆盖真实服务的规则更新、ETag、304、非法内容保留旧规则、非远程条目拒绝、任务单次使用及取消/退出等待；[rule_set_manual_update_test.go](https://github.com/giturass/sing-box/blob/b-box/route/rule/rule_set_manual_update_test.go) 覆盖手动与自动更新串行、排队取消，以及缓存失败保留运行规则、ETag、更新时间和回调。统一工作流以 race 运行两组，实际结果见 [应用验证记录](app.md#当前验证记录)。

下列文件按 core job 的入口分组，描述各文件断言的行为。Linux 上的回归不能代替 Android 系统 CA 模块、Keystore/gomobile 签名或目标应用的实机验收，后者的仪器测试范围见 [app.md](app.md#android-仪器测试)；大样本越过旧阈值只证明不再因该阈值拒绝，不代表 Android 容量测量。

**核心扩展（`./experimental/libbox`，步骤 2；路由、出口、HTTP、订阅、配置处理、规则集及正文读取另由步骤 4 以 race 运行）**

- [ui_http_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_http_test.go)：WebDAV 状态/内容/重定向及超过旧大小上限的传输，HTTP 任务关闭时取消等待中的响应头与正文，Release 元数据的重定向、大响应、重定向循环和共享期限。
- [ui_profile_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_profile_test.go)：订阅请求头保留、超过旧容量的正文、覆盖响应头与正文的期限、错误状态不读正文、重定向循环和非法地址。
- [ui_nodes_profile_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_nodes_profile_test.go) 与 [ui_nodes_config_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_nodes_config_test.go)：直接追加、重名及重复导入、端点分类、单节点编辑/删除、默认配置、远端刷新只保留本地节点、冲突节点链改名、消失的上游引用拒绝、标记在标准格式化/平台编辑/删除后保留或清除，以及无本地节点时保持超过 16 MiB 的订阅原文。[ui_nodes_default_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_nodes_default_test.go) 补充默认 auto 的混合 direct 成员、重复导入、订阅新增及刷新清理，按实际类型区分直连成员与节点名称，以及空组兜底和删除最后节点的恢复。[ui_nodes_headers_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_nodes_headers_test.go) 验证普通配置及远端声明的 direct 成员保留，节点追加、合并和改名不会改写自由 HTTP 头内容或把头键误判为出站引用。[ui_nodes_parse_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_nodes_parse_test.go)、[ui_nodes_document_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_nodes_document_test.go)、[ui_nodes_link_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_nodes_link_test.go) 与 [ui_nodes_wireguard_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_nodes_wireguard_test.go) 保留 URI、订阅文档和 WireGuard 协议解析覆盖。上述文件描述当前断言范围，实际运行结果以 [应用验证记录](app.md#当前验证记录) 为准。
- [ui_egress_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_egress_test.go)：来源解析、公网 IP 校验、竞速并发与取消、失败或解析失败后继续竞速、服务替换、期限和关闭取消路由拨号、停服等待路由退出、不回退直连，以及 IP 胜出后保持质量查询会话。
- [ui_route_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_route_test.go)：停服等待路由和指定出站的拨号退出，以及准入与关闭的竞争。
- [ui_route_match_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_route_match_test.go)：覆盖运行中本地实例的域名、URL、IP-CIDR、协议、包名与默认兜底路由匹配、中间规则步骤记录、出站组链路解析，以及停服和非法参数拒绝。
- [ui_dns_lookup_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_dns_lookup_test.go)：覆盖运行中本地实例的 DNS 传输列表、预定义 DNS 规则命中、本地模拟 UDP DNS 服务器的 A/TXT/PTR（含 IPv4 自动反向）查询、缓存命中与 `disableCache` 绕过、清空缓存生效及异常校验。
- [ui_endpoint_probe_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_endpoint_probe_test.go)：覆盖运行中本地实例经指定出站或路由规则的 TCP/HTTP/严格与不安全 TLS/HTTPS 探测、证书详情与 SHA-256 指纹、路由拒绝阶段及停服/非法参数校验。
- [ui_lan_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_lan_test.go)：监听地址、开关保留原生配置、创建/停用 mixed 入站、新监听冲突与校验。
- [ui_masque_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_masque_test.go)：WARP 配置校验/格式化、非法账号拒绝、VPN 示例，以及真实 IP 栈经 HTTP/2 出站传输 UDP 和网络重置；步骤 3 另在 `with_quic` 构建中运行。
- [ui_warp_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_warp_test.go)：MASQUE POST/PATCH 与 WireGuard 单 POST、P-256 DER/Curve25519 私钥和分配地址、peer 地址选择及 client_id reserved 数值、原生端点追加/代理组/本地标记/重复保存、完整配置校验、非法响应和错误状态、响应上限、拒绝重定向、任务单次调用及关闭/完成边界取消；步骤 3 另以 `with_quic,with_wireguard` 和 race 运行。无 `with_wireguard` 的基础检查仍验证注册请求及端点选项解码，追加/完整配置子测试在包含 WireGuard 的核心中运行。
- [ui_capture_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_capture_test.go) 与 [ui_capture_signer_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_capture_signer_test.go)：本地抓包设置、schema 和退役字段迁移；平台签名接口的摘要、算法及返回签名校验。[ui_capture_inject.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_capture_inject.go) 增加绑定到当前处理引擎的单次注入任务，实际 Android 绑定与取消覆盖由 [应用仪器测试](app.md#android-仪器测试) 维护。
- [replay_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/replay_test.go) 与 [ui_capture_replay_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_capture_replay_test.go)：重放与独立请求构造（`Store.Compose` / `UICaptureReplayTask.Compose`）按记录或自定义字段发送并生成带 `Replay`/`Composer` 来源备注的新记录、改 URL 自动更新旧 Host、清理自定义 `Connection` 逐跳头与旧正文校验头、继承 MITM 证书校验策略、失败发送保留记录、拒绝无法复现或非法请求；任务单次使用、关闭取消，以及停服等待在途路由退出。[breakpoint_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/breakpoint_test.go)：设置校验（含正则与响应状态码过滤）、请求与响应的暂停及修改（含显式 `Host` 改写）、请求本地模拟响应（`respond`）、全部放行（`ReleaseBreakpoints`）、中止、关闭断点时放行、引擎结束及录制启停切换终止等待、超限/206/SSE 流式正文原样转发、慢响应正文无死锁立即消费已缓冲字节，以及来源丢失通知。[throttle_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/throttle_test.go) 与 [ui_capture_throttle_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_capture_throttle_test.go)：弱网模拟配置校验/主机通配过滤、`Upstream()` 解包、方向切换延迟与下行令牌桶限速、停用立即唤醒在途休眠以及状态 JSON 字段。
- [ui_processing_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_processing_test.go)：改写 schema 校验与格式化、退役选项不激活新规则、一元 gRPC 与 reject 动作往返、迁移保留范围和端口缺省、脚本能力 schema，以及 Surge 字段格式化时不加载资源。[ui_processing_match_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_processing_match_test.go) 检查复合条件的完整配置校验、格式化往返、递归 schema 与非法节点/阶段拒绝。
- [ui_processing_tasks_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_processing_tasks_test.go)：事件/Generic 的完整校验、格式化与 schema，禁用任务和原数组下标保留，真实服务下脚本/出口探测/记录并行准入及记录串行化，排队或持有重载/停服写锁时立即拒绝、旧处理和下标隔离，手动结果/日志与取消等待，以及默认接口回调的缺网、恢复、DNS 更新、显式绑定接口选择/状态变化、无关接口隔离、取消与监听器移除及旧生命周期隔离。

**WARP MASQUE 传输（`./transport/masque`，步骤 3）**

- [warp_test.go](https://github.com/giturass/sing-box/blob/b-box/transport/masque/b_box_warp_test.go)：HTTP/2 握手、数据报与重连，调用方取消和网络重置下的停滞握手，错误对端公钥与 HTTP 失败，私钥/公钥格式校验，静态账号地址与客户端生命周期，网络重置后撤销就绪并等待替换隧道，以及标准 MASQUE 地址协商不受 WARP 方言影响。
- [warp_http3_test.go](https://github.com/giturass/sing-box/blob/b-box/transport/masque/b_box_warp_http3_test.go)：未声明 Extended CONNECT 设置的 HTTP/3 握手、停滞握手取消和不可用对端拒绝。

**sing-tun 与路由接入（步骤 1 和步骤 5）**

- [redirect_ingress_discard_linux_test.go](https://github.com/giturass/sing-box/blob/b-box/.b-box/sing-tun/redirect_ingress_discard_value_linux_test.go)：map 布局校验、单/双接口归属和恢复条件，范围说明见 [Android 自动重定向兼容](#android-自动重定向兼容)。
- [route/httpdebug_test.go](https://github.com/giturass/sing-box/blob/b-box/route/b_box_httpdebug_test.go)：嗅探缓冲随大请求头增长并完整回放；通过真实 TLS 握手核对原选定出站、SNI 与 DNS 映射隔离、端口覆写、CONNECT 确认顺序、证书库及未匹配流的字节回放；从真实流量跟踪器取得连接 UUID、穿过嗅探缓存、清空连接历史后重新打开请求存储，以及无跟踪器的 HTTP。
- [route/httpdebug_stream_test.go](https://github.com/giturass/sing-box/blob/b-box/route/b_box_httpdebug_stream_test.go)：真实 TCP 客户端经 tracker、嗅探缓存及原选定出站的 sing 双向复制，在请求 EOF 后接收完整二进制响应；检查原路由元数据、连接 UUID、正文完整状态，以及等待响应时停服取消。

**HTTP 调试引擎（`./experimental/httpdebug`，步骤 5，全部以 race 运行）**

抓取、存储与导出：

- [httpdebug_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/httpdebug_test.go)：域名选择、HTTP 流式正文与原路由、SSE/WebSocket、存储保留/持久化/清空、HAR 与 cURL 导出，以及缺失正文不导出为完整请求。
- [stream_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/stream_test.go)：普通 TCP 的双向二进制、服务器先发与半关闭、独立数据块和 HAR/cURL 排除，消息改写、反向注入、防递归、消息 ID、drop/abort、脚本取消、过期流及阻塞写取消后的期限恢复。
- [websocket_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/websocket_test.go)：真实 Upgrade 与握手快照、掩码和分片、文本/二进制、控制帧、压缩上下文、改写/丢弃/注入、前序规则缩小正文后的逐条限额、超限和错误保留、启停记录与关闭/取消。HTTP/2/3 extended CONNECT 不在该文件覆盖范围。
- [http3_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/http3_test.go)、[httpdebug_quic_test.go](https://github.com/giturass/sing-box/blob/b-box/route/b_box_httpdebug_quic_test.go) 与 [httpdebug_rawtcp_test.go](https://github.com/giturass/sing-box/blob/b-box/route/b_box_httpdebug_rawtcp_test.go)：固定核心的 HTTP/3 多流、改写/脚本/HAR、证书校验、离线 Mock 和 SSE/停服双端通知，拒绝 deadline 的阻塞写入兜底、取消中的迟到 UDP 拨号、原 UDP 出站停滞管道的退出等待、QUIC v1/v2 Initial 回放及非 HTTP QUIC 透传，以及普通 TCP 原出站和嗅探字节保留。HTTP/3 用例仅在 `with_quic` 下编译。
- [httpdebug_cache_test.go](https://github.com/giturass/sing-box/blob/b-box/route/b_box_httpdebug_cache_test.go)：已嗅探 TCP 读缓存时停服、阻塞网络读写时关闭、转交缓存的生命周期、`WriteTo` 阻塞及短写/错误后的未传字节保留，以及捕获/未命中流的原路由、跟踪器计数和 TCP EOF 后回复；有/无 `with_quic` 的路由步骤均启用 race。
- [http3_selection_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/http3_selection_test.go)：实际 QUIC TLS ClientHello 的 SNI/ALPN、超过 16 KiB 的握手、应用/端口范围、无 SNI 的已知 IP、关闭选项及截断 ClientHello 不接管。
- [store_concurrency_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/store_concurrency_test.go)：正文句柄复用和关闭边界、前缀/转发总量、并发双向写入与详情快照，以及模拟慢写时其他记录和清空继续工作、完成状态等待计数提交，以及元数据在索引锁外保存、流消息记录只写入一次。
- [store_activity_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/store_activity_test.go)：摘要关联的持久化、独立正文计数、改写前 URL、旧记录缺省，以及 HAR 选择的去重、顺序、空选择、非法输入、非 HTTP 排除和淘汰后不扩大导出范围；真实 HTTP/1.1 复用连接的用例同时检查摘要与详情的关联一致。
- [store_query_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/store_query_test.go)：超过 300 条历史的分页与搜索、当前连接和请求字段组合匹配、未加载父连接去重、状态和排序（含 `Oldest` 正序）、按 `parentId`/`direction`/`opcode` 筛选流消息时间线、摘要增量、全历史 HAR 选择、清空后不扩大导出、非法范围与选项，以及查询与录制/清空竞争。
- [tls_metadata_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/tls_metadata_test.go)：覆盖 `TLSMetadata` 双方加密套件与上游叶证书元信息（主题、颁发者、序列号、有效期、SAN、算法、链长与 SHA-256 指纹）提取及存储往返。
- [store_migration_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/store_migration_test.go)：旧文件清理、请求保留、符号链接隔离，以及旧记录不将 `captureId` 误认为连接 ID、未知上游 ALPN 保持区分。
- [body_inspection_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/body_inspection_test.go)：无状态正文分页不拆分 UTF-8 字符、不丢失或重复字节，首个预览不完整读取或解码整份保存正文，流式 HAR 和 cURL 保留完整的已存正文及原始压缩数据，快照在追加和清空后保持已固定的前缀。
- [body_reader_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/body_reader_test.go)：二进制混合页的 UTF-8 边界、字符集与 BOM/HTTP/markup 优先级、跨页中文和 emoji、原字节及偏移保留、ASCII/Latin-1 的声明语义、非 UTF-8 的 ASCII 页面仍返回 `displayText`；压缩前缀的前后翻页复用、增长时失效、元数据刷新、空解码正文与编码回退区分、绑定来源及非法偏移、排队和在途取消、清空/关闭释放临时文件，以及严格字符转换的错误与取消。
- [body_view_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/body_view_test.go)：超过首个正文页及旧格式化窗口的大 JSON、字符集转换后格式化、数字/重复键/转义保留、protobuf 的跨页 uint64/长文本及大量重复字段、完整大图片、HTTP 多层编码与帧内压缩的 gRPC/JSON/protobuf、grpc-web-text 独立填充及两类 trailers、JSON 声明与 protobuf 字节推断冲突、完整派生文本分页；畸形/损坏/未完成/截断拒绝，底层读取和最后一次输出取消、输出时清空记录、视图保留检查及临时文件清理。
- [recording_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/recording_test.go)：在同一 HTTP/1.1、HTTP/2 连接反复启停记录时处理不中断、连接 ID 不变，停止记录冻结 SSE 记录但不断开连接。
- [diagnostics_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/diagnostics_test.go)：无 HTTP 请求的 TLS 结束提示、处理失败指向既有服务日志，以及停止后的迟到更新隔离。

MITM 与 TLS：

- [mitm_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/mitm_test.go)：TLS 1.2/1.3、HTTP/1.1/2、同连接请求的独立 ID 与连接关联、上游连接复用、独立信任链、过期/错误名称/不受信任上游、客户端 pinning、未匹配域名和非 HTTP hello 回放、重复 Cookie、请求/响应 trailers、大正文、并发流、SSE 取消、跨 authority 拒绝、QUIC 筛选及停止/拨号超时。
- [authority_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/authority_test.go)：独立根身份、SAN/IP、叶证书缓存和密钥错配。
- [tls_selection_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/tls_selection_test.go)：已有 48 条连接时执行真实 ClientHello 探测、TLS 握手及 HTTP Mock 仍接管请求，并验证探测取消、未交接关闭及正式接管后的服务回收。
- [mitm_tcp_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/mitm_tcp_test.go)：TLS/TCP 二进制、混合 ALPN、服务器先发、半关闭、连接关联及记录/导出边界。
- [mitm_compat_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/mitm_compat_test.go)：默认配置不降级仅支持 HTTP/2 的 gRPC 客户端，无 ALPN 的 HTTP 仍经过改写、脚本和导出，客户端先发的原始 TLS 字节回放与半关闭，HTTP/2 选项区分客户端和源站版本，上游证书校验默认开启及显式关闭，停服取消无 ALPN 的协议探测。
- [mitm_config_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/mitm_config_test.go)：Host List 的顺序、通配符、排除和端口匹配，默认值及显式关闭的协议选项在格式化后保留。

正文处理与传输：

- [body_processing_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/body_processing_test.go)：各编码、多层和重复头在改写、预览与 HAR 中一致；不符合条件的正文不被读取并继续流式转发；正文预留按实际字节登记并在输出后释放，不再有全局配额；显式解码上限和截断上传保持完整性；只读头部的脚本不为原始流保留正文预留。
- [streaming_processing_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/streaming_processing_test.go)：HTTP/2 gRPC 在上传结束前响应并保留 trailers、`Expect: 100-continue` 上传改写不死锁，以及慢上传取消后释放预留。
- [grpc_body_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/grpc_body_test.go)：通过真实 HTTP/2 MITM 检查一元 RPC 双向压缩消息改写、长度更新及请求/响应 trailers；gRPC-Web 二进制/Base64 填充、损坏及多消息跳过、无操作原字节保留、输出校验和取消释放。
- [upload_rejection_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/upload_rejection_test.go)：使用真实 TCP 连接，固定长度/chunked 上传超过显式上限且停止发送时，HTTP/1 及时返回完整 413、关闭连接并完成记录及预留释放；未读取正文就发生的脚本错误返回 502；HTTP/2 返回 413 后同一连接仍可处理新请求，并核对错误响应状态、保存正文及完整标志。
- [error_response_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/error_response_test.go)：真实 HTTP/1.1/2 的请求处理 413/502、上游和响应处理 502、HEAD 与正文保留上限，核对客户端收到的响应及记录；短写/写入失败只保存已接受字节，取消和脚本 abort 不录制未发送响应，400/421/501 的录制及服务关闭后 503 不重建记录。
- [transport_limits_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/transport_limits_test.go)：慢上传越过旧正文期限后不中止，仍完成改写。
- [processing_limits_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/processing_limits_test.go)：大规模配置、MITM 范围、改写与脚本数量不受旧数量或大小上限限制，长正则与大量分组可用，jq 无输出数量/嵌套上限并响应调用方取消，记录保留大正文和全部历史直至显式清空。

处理配置沿用核心 JSONC 解码，MITM、改写/脚本及嵌套规则接受注释和尾逗号，同时保留未知字段和原生语义校验；模块正文继续要求严格 JSON。

本轮审计回归：

- [mitm_regression_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/mitm_regression_test.go)：HTTP/1 ALPN、上游连接取消边界、无 ALPN 离线 Mock 和透传连接能力；[b_box_httpdebug_association_test.go](https://github.com/giturass/sing-box/blob/b-box/route/b_box_httpdebug_association_test.go) 检查多目标 UDP 分流。
- [rewrite_regression_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/rewrite_regression_test.go)：计算期限、响应膨胀回退、压缩前后独立限额、脚本链、WebSocket 地址及本地响应；[ui_modules_regression_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/libbox/ui_modules_regression_test.go) 检查大小写隔离、路由前置步骤、附件名及模块存储隔离。
- [script_audit_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/script_audit_test.go)：空闲执行退出、空正文、`$done` 重试、宿主 JSON、限额/租约释放、网络快照、通知、存储迁移及时间回拨。

改写、资源与 Surge 兼容：

- [rewrite_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/rewrite_test.go)：配置校验、改写管线与记录内容、HTTPS 离线 Mock 及停止记录后继续处理、映射地址拨号与 TLS 校验、超限和流式响应保持原样、脚本隔离/二进制/错误、正文上限与 HTTP 分帧、Upgrade 保留协议并跳过正文、替换与分组，以及跨目标改写保留原始连接 ID。
- [rewrite_match_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/rewrite_match_test.go)：嵌套 all/any、方法/状态/重复及空头/Host 条件、同 URL 候选及顶层捕获、所有改写和 HTTP 脚本的原报文快照、未命中不读正文、短路/取消/并发隔离、HTTP/1 与 HTTP/2 离线 Mock，以及非法条件与请求阶段响应条件拒绝。
- [surge_line_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/surge_line_test.go)：四类 Surge 行的解析与原样保存、对象与行混用、畸形行拒绝，以及多组正文替换的执行顺序。
- [surge_rewrite_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/surge_rewrite_test.go)：四种前后查找、数字/命名反向引用及 Unicode 替换位置，原生正则的取消与并发使用，URL 候选、WebSocket、网关重定向和非法目标，jq 正文规则及失败时保留原报文，jq 先于脚本执行，正文大小缺省值与非标准 Mock 状态码。
- [surge_compatibility_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/surge_compatibility_test.go)：空正文与参数缺省、会话信息、`$utils.ungzip` 的子视图/失败/预留释放、调试备注、空响应快捷动作，以及 HTTP/1 和 HTTP/2 的脚本 abort；HTTP/2 中核对后续请求仍复用连接。
- [surge_resources_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/surge_resources_test.go)：内嵌资源的内容类型，配置校验不加载文件或下载资源，Map Local 读取配置目录内文件并拒绝目录逃逸、FIFO 等非普通文件，URL 资源缓存、并发去重和离线重载，远程脚本自动刷新并保留上次可用版本，本地脚本的 `debug` 重载及加载失败时透传上游，刷新随服务停止。
- [resource_eviction_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/resource_eviction_test.go)：缓存清理只回收未引用且由缓存拥有的文件，写入超过旧磁盘配额仍可提交，一个来源停滞时其他资源继续刷新并在关闭时取消。

脚本：

- [script_api_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/script_api_test.go)：能力校验不执行脚本、两阶段 HTTP 客户端的路由注入、未配置目标与 Host 覆写拒绝、重定向/正文/请求次数的显式限制、不回退并校验 TLS、取消后释放解释器与正文预留，以及只读头部的脚本 HTTP 不受旧全局正文配额影响。
- [script_http_lifecycle_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/script_http_lifecycle_test.go)：单次 HTTP 请求期限取消实际路由，脚本等待路由退出和迟到连接的关闭；等待期间其他脚本仍可完成 HTTP 调用，结束后释放正文登记。
- [script_tasks_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/script_tasks_test.go)：事件/Generic 校验不读取或执行源码，各类手动任务的上下文、JSON 结果与错误前日志，重复/未命名任务的原下标、自动与手动共用互斥、不同任务并行，启动/重载与旧回调隔离，以及停服等待路由退出、文件刷新、HTTP、定时器和共享存储。
- [script_admission_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/script_admission_test.go)：HTTP 准入先于正文读取和序列化、复制到宿主前检查 UTF-8 与视图长度、原生正则取消按 VM 隔离，以及 HTTP 脚本无固定 VM 栈或日志配额。
- [script_storage_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/script_storage_test.go)：持久化、命名空间隔离与删除、超过旧配额的写入、并发写入与取消的锁等待、原子失败和中断写入恢复、损坏与快照符号链接隔离且不丢数据、HTTP/Cron 共享且无调用次数配额，以及重载/清空记录后保留。
- [script_timers_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/script_timers_test.go)：顺序、参数、interval 清理与 `$done`，延迟校验和取消，以及 Cron 定时器使用同一调用期限。
- [script_source_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/script_source_test.go)：执行含 256 KiB 字符串的请求、响应及 Cron 脚本，覆盖内联、text/base64 资源、相对文件、URL、资源引用、压缩及多层下载和离线缓存；源码加载登记共享正文预留，加载失败后释放。
- [processing_resources_cache_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/processing_resources_cache_test.go)：使用实际磁盘、HTTP 下载和 Goja 编译结果，检查同 URL 并发加载、离线重载、按内容哈希复用编译结果、`debug` 绕过、刷新失败保留上次可用程序，以及取消源码限额后仍可加载既有版本写入的缓存。
- [script_http_encoding_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/script_http_encoding_test.go)：通过真实 HTTP 服务器及 Cron 路由客户端，覆盖显式/未提供 `Accept-Encoding` 时的所有支持编码、重复/多层编码、压缩前后及中间层的显式上限、损坏/截断/未知编码、UTF-8 校验、HEAD/204/304 元数据和容量释放。
- [surge_script_http_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/surge_script_http_test.go)：超过旧并发/排队上限的请求、重定向/Cookie/JSON/二进制/`policy`、连续 20 次以上调用、跳过证书校验与单次请求期限，以及脚本异常或 `$done` 后取消未完成的请求。
- [script_resources_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/script_resources_test.go)：多个 Cron HTTP 调用同时等待时互不阻塞，HTTP 脚本仍立即返回；取消使这些 Cron 调用失败并释放解释器与正文容量。

Cron：

- [script_cron_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/script_cron_test.go)：脚本独立校验且校验不执行 Cron，Cron 语法/时区/DST，HTTP 回调与证书校验，仅含 Cron 的配置不拦截 HTTP，记录开关不重建调度，停服取消在途请求。
- [script_cron_queue_test.go](https://github.com/giturass/sing-box/blob/b-box/experimental/httpdebug/script_cron_queue_test.go)：通过阻塞路由拨号控制脚本完成顺序，检查不同任务并行运行、同一任务未完成时的重复触发合并且不重叠、单次超时不影响其他任务和后续调度，以及关闭时取消并等待全部调用、不保留待运行任务。

XHTTP 与 VLESS Encryption 的独立传输、加密与 race 回归由同一 core job 分别在 `with_xhttp` 和 `with_xhttp,with_quic,with_utls` 下运行 `./transport/v2rayxhttp ./protocol/vless/encryption`。同一步骤以 `with_utls` 和 race 运行 sing-vmess 的 `^TestBboxVision`，检查标准/uTLS 缓冲及非法字段布局。核心分支对当前固定 SagerNet/sing-vmess 版本应用最小指针补丁，副本位于 `core/.b-box/sing-vmess` 并由本地 replace 引用；依赖来源及版本不变，保留 Go `checkptr` 检查。具体来源及哈希见 [SOURCE.md](https://github.com/giturass/sing-box/blob/b-box/.b-box/xhttp/SOURCE.md)；传输范围见 [XHTTP 与 VLESS Encryption](#xhttp-与-vless-encryption)。

### 升级核心

升级核心时在 fork 中将 `b-box` 分支在上游标签之后的提交变基到新标签，并同步更新 [version.properties](version.properties) 的 `CORE_VERSION_NAME`；setup-core 要求子模块提交以该标签为祖先。变基会改写提交：强制推送前先在 fork 以分支（如 `b-box-<旧核心版本>`）保留旧分支头，使已有 B-box 提交记录的子模块 SHA 仍可取得。

变基时检查构建改动是否仍准确排除 legacy 分支，核对 HTTP 调试的路由/服务生命周期改动，再逐项核对扩展所依赖的路由、配置解析、HTTP 客户端和生成绑定。固定依赖的版本变化时，以新版本模块源码重建 `.b-box/` 中的副本、重新应用对应补丁，并更新 `verify.py` 中的版本和哈希；副本须用 `git add -f` 加入，因为 sing-tun 和 regexp2 自带的 `.gitignore` 会忽略它们自己发布的文件。Go 导出名与 gomobile 生成的 Java 方法名不能凭拼写推断，例如 `UIHTTPGet` 当前由 Kotlin 调用为 `Libbox.uihttpGet`。扩展增删后核对统一测试与 Release 两条工作流的调用，并核对本文档中指向 fork 当前源码的链接。


### Claude 完整报告跟进回归

2026-12-05 第二次按后台完整报告补查，新增 `rewrite_interval_test.go` 对所有 Map Local 来源及禁用项检查负数/溢出间隔；`ui_mitm_inspect_test.go` 对实际模块展开后的有序域名、端口和应用范围检查。`CheckUIMITMTarget(config, url, packagesJSON)` 是只读绑定：不加载 CA、不访问网络，不给包名时只判断域名/端口，并返回 `packageRestricted` 和真实配置包名，避免把未知应用归属当作匹配。

`script_gaps_test.go` 与 `ui_script_platform_test.go` 增加回调保留数组直到整个调用结束的记账及 done/error/cancel/丢弃队列释放、溢出数字的注释稳定存储键、前后网络快照、环境/蜂窝/通知选项、路由媒体及限额/取消/来源限制、资源重定向、实际 WebSocket drop/非法 UTF-8 与停服存储绑定回归。正文记账保守保留回调交给 JS 的数据至调用结束，不代表 Goja 堆或进程 RSS 的全局 OOM 防护。

实际执行结果和源码 SHA 由 [应用验证记录](app.md#当前验证记录) 维护；存在测试源码本身不构成运行通过证明。
