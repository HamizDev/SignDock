# SignDock

本地 IPA 编辑、签名与管理工具。iPhone / iPad，iOS 17+。

- App：**SignDock**
- Bundle ID：`com.hamizdev.signdock`
- 版本：**0.0.1**，构建号独立递增
- 原生 SwiftUI；P12 / API 私钥保存在设备钥匙串；IPA 签名在本机执行

主导航依次为**工作区、文件、证书、设置**。在 iOS 27 的 iPhone 上，最右侧的独立按钮直接打开**软件源**，可添加或浏览已订阅的源。文件搜索和单个软件源内的应用搜索各自独立。iPad 使用系统自适应导航。

## Build 10 插件包

打开 IPA 项目，在**工作区 → 插件与动态库**点**导入插件**。也可以在**文件 → 文件工具**长按已有文件，选**添加插件到当前项目**。

- 可导入单个动态库、iOS 动态 Framework、资源 Bundle，或从 ZIP、DEB 中识别多个插件。DEB 支持未压缩 TAR、gzip、XZ 和 Zstandard 载荷。
- 每项保留来源、目标 App 或扩展及启用状态。动态库和 Framework 可以选弱链接，资源 Bundle 会放入对应组件。签名时会核对插件内容、可执行文件签名和资源封印。
- 需要越狱环境或额外运行时依赖的插件，是否可用取决于目标 App 和设备。DEB 导入只读取数据载荷。包内链接、无效路径、损坏条目等会显示失败原因。

## Build 9 自动配签

1. 导入 IPA 后，工作区分别读取主 App 和扩展的原始 Bundle ID 与签名权限。可在组件的**查看原始权限**里查看权能键和值。
2. 工作区核对描述文件的证书、App ID、权限值、有效期和已指定设备。普通 App 优先使用匹配的通配符描述文件。手动指定的描述文件也必须满足检查。
3. 已经有可用描述文件时，使用当前 P12 签名。缺少描述文件时，**自动配签并签名**会先读取 Apple 团队资源，展示目标设备、要复用或注册的 App ID、准备开启的能力和拟申请的描述文件。确认后执行并继续签名。普通 App 缺少通配符时，预览显示该 Bundle ID 命名空间的通配符。需要专属能力的 App 使用明确的 App ID。
4. 目前可配置推送、关联域名、Game Center、基础 HealthKit 和 HomeKit、Wi-Fi 信息、凭证自动填充及 Multipath。需要额外 Apple 资源或审批的权限会显示原始键和失败原因。App Groups、iCloud、Apple 登录等可用已经匹配的描述文件。签名时会按新描述文件更新系统管理的团队、App ID、环境及调试参数，校验其余选定权限。

## Build 8

- 在**证书 → 开发者管理**申请 Apple Development 证书，登记设备，注册显式 App ID 并生成描述文件。使用 App Store Connect 团队密钥。私钥在设备上生成并保存在钥匙串中。证书详情可以导出用新密码加密的 P12，以及包含匹配描述文件的 ZIP。
- **工作区**分别保存项目的编辑、图标和动态库设置。可从 IPA、TIPA、解包的 .app 或 HTTPS 链接导入项目。使用同 Bundle ID 的安装包更新项目时，保留原来的编辑和组件选择。
- **软件源**接受 AltStore JSON 和公开 GitHub Releases，可跨源搜索。下载后可以进入工作区或签装预览。已签名 IPA 可在文件详情直接进入安装。
- **文件 → 文件工具**提供目录操作、搜索、ZIP、Quick Look、文本编辑、十六进制和 Mach-O 依赖查看。**设置 → 外观**可分别更换强调色和桌面图标。

逐项功能范围见 [LCSign 功能对照](docs/LCSIGN_PARITY.md)，实际测试见 [验证记录](docs/QA.md)。

## Build 6 证书导入与签名能力

在**证书**页选择 `.p12` 或 `.pfx` 并输入密码。描述文件支持 `.mobileprovision` 和 `.provisionprofile` 扩展名，内容仍需满足现有的 iOS 描述文件格式要求。文件名的大小写不影响识别。

文件置灰时，点**从文件夹导入 → 选择文件夹**，选中文件所在目录，再逐个点选需要导入的文件。也可以将文件存到“我的 iPhone → SignDock”，在**从文件夹导入**里直接选取。只列出当前层级的候选文件，原件会保留在原位置。P12 密码只需在设备上输入。

在**证书 → 证书详情 → 签名能力**下点选关联的描述文件，或直接打开**描述文件详情 → 签名能力**。可搜索权限名称、原始键与值。证书按实际证书内容匹配，各个 App ID 的授权分开展示。过期文件可供检查。授权清单表示描述文件中的范围，应用最终声明的权限以其签名为准。证书链仅列出导入时取得的证书，撤销状态需要单独检测。

## 0.0.1 的功能

| 功能 | 实现范围 |
| --- | --- |
| IPA 编辑 | 名称、Bundle ID、版本和构建号；独立组件 ID；Watch 关联 ID 同步；保留原文件 |
| 本地签名 | RorkSign 0.6.6；Mach-O、CMS、资源封印；签后完整性验证；失败或取消不发布半成品 |
| 扩展签名 | 主 App 和每个内嵌 App / appex 分别匹配描述文件；检查证书、团队、能力及可选 UDID |
| 多证书 | 导入 P12、选择默认身份、重命名、删除、会话临时使用或选择保存私钥 |
| 多描述文件 | 导入、展示、自动匹配、每个组件单独选择；支持通配与精确 App ID |
| 证书状态 | 有效期、Security 撤销检查、ASC 账号匹配；网络失败或账号列表缺失显示无法确认 |
| 账号自动化 | 官方团队 P8 API；复用已有证书；预览后注册 App ID / 生成或复用 profile |
| IPA 软件源 | AltStore 风格 JSON；添加、刷新、删除、版本选择；HTTPS 下载并核对声明的元数据/哈希 |
| 文件管理 | 原包/编辑/签名分类、持久保存、搜索、排序、重命名、分享、删除、占用统计 |
| 手机安装 | 上传已签名 IPA 到用户配置的 HTTPS 服务，生成限时 manifest，调用 iOS 安装入口 |
| 灵动岛 / 锁屏 | ActivityKit 显示实际阶段与进度，完成/取消/失败状态，独立 Widget Extension |
| 快捷指令 | 打开工作区、导入 IPA、使用默认身份签名并返回 IPA 文件 |

“已签名”表示本地密码学与资源完整性检查通过，不等于 iOS 已允许或完成安装。Apple 信任、撤销、设备资格及系统版本行为最终仍由设备决定。

## 开始使用

1. 用 Xcode 27.2 打开 `SignDock.xcodeproj`。选择自己的开发团队；主 App 与进度扩展各需要匹配的签名配置。新 SDK 用于启用原生 Liquid Glass，最低系统仍为 iOS 17。
2. 在**证书**页导入 P12 和描述文件，输入密码。可以仅在当前会话使用，或主动选择保存到本机钥匙串。
3. 在**工作区**导入 IPA，填写元数据，为每个组件匹配 profile。需要自动申请时，先在设置中导入自己的团队 P8 API key 并选择设备。
4. 点**签名并校验 IPA**。结果保存在**文件**页，可分享给其他安装工具。
5. 需要直接发起手机安装时，按 [安装服务说明](server/README.md) 配置自己的 HTTPS 服务，再在签名结果点安装。没有配置时仍能本地签名和导出。

P12 和 mobileprovision 足够进行匹配范围内的手动签名；它们本身不授予调用 Apple 账号管理 API 的权限。App Groups、iCloud、推送等能力仍必须由相应团队的描述文件授权。

## 构建与测试

```bash
# 文件或 target 增加后重新生成提交在仓库里的工程
python3 scripts/generate_project.py

# macOS：生成临时测试证书，执行真实签名链路与失败场景
swift test --filter SigningServiceTests

# Xcode：选择可用 iPhone 模拟器并执行应用单元测试
xcodebuild -project SignDock.xcodeproj -scheme SignDock -destination 'platform=iOS Simulator,name=iPhone 18 Pro,OS=27.2' -testLanguage zh-Hans -testRegion CN -only-testing:SignDockTests test

# Linux/macOS：可选安装服务
python3 -m unittest discover -s server -p 'test_*.py' -v
```

GitHub Actions 分别执行 macOS 签名测试、iOS 模拟器测试、安装服务测试和 iPhone Release 构建。构建产物为**未签名 IPA**，需要用自己的开发者身份为主 App 和 `com.hamizdev.signdock.progress` 扩展签名后安装。

Debug 模拟器构建使用 Xcode 原生 ad-hoc 签名及 `scripts/Simulator.entitlements` 中的应用钥匙串命名空间，便于测试证书导入与钥匙串读写。这些配置仅适用于 `iphonesimulator`，真机需单独签名。

执行 `build-for-testing` 后，将目标模拟器 UDID 设为 `SIGNDOCK_SIM_ID`。在 iPhone 模拟器上分别以 `light`、`dark` 和 `accessibility` 为参数运行 `bash scripts/run_ui_verification.sh`。iPad 使用 `tablet` 场景。脚本通过 `simctl ui` 设置并读回外观、字号和增强对比度。降低透明度需要在系统设置中切换，由 UIKit 读回。每个场景独立启动 XCTest，截图保存在对应的 xcresult 中。完整命令见[构建工作流](.github/workflows/build.yml)。

测试使用临时生成的自签材料，独立检查 CMS、资源封印、组件 profile 和错误输入；不会使用用户证书，不代表 Apple 安装授权。当前精确验证状态、未覆盖的真机项目见 [QA](docs/QA.md)。

## 数据与边界

- P12、密码、团队 P8、安装服务令牌使用 `WhenUnlockedThisDeviceOnly` Keychain，不同步到 iCloud。
- 证书页可明确保留私钥；临时身份在进程退出后需要重新导入。密码不写日志。
- IPA 文件放在 SignDock 自己的 Documents / IPAs，可在“文件”App 浏览；文件索引和软件源缓存在 Application Support。
- 软件源下载只发送普通 HTTPS 请求；服务端提供的 SHA-256 一致不代表发布者可信。
- 安装功能会在用户确认后上传签好的 IPA（包含公开签名证书/描述文件），不会上传独立 P12、密码或 API 私钥。
- 源 IPA 最大 2 GB；文件导入展开总量上限 8 GB，签名展开上限 4 GB，单个可执行文件上限 512 MB。含符号链接、损坏结构、加密可执行文件、仅有 DER 权限且不能保留原能力的包会明确拒绝。
- 工具链为 Xcode 27.2 / iOS 27.2 SDK。界面采用原生液态玻璃底栏、工具栏、菜单、按钮和 sheet。旧系统保留原生回退，大字号、降低透明度和增强对比度使用可读的系统样式。[验证记录](docs/QA.md)列出了已执行的测试，[后续安排](docs/ROADMAP.md)区分了真机验证和功能建议。
- 签名引擎的原始 0.6.6 库源码位于 `Vendor/rork-sign`；仅维护本地构建清单，固定 Apple Swift Crypto 4.5.2，避免新 Swift 工具链选择较旧的 WASI 加密分支。来源与文件 hash 见该目录的 `PROVENANCE.md`。

第三方代码与许可见 [THIRD_PARTY_NOTICES](docs/THIRD_PARTY_NOTICES.md)，应用包中也包含完整通知。
