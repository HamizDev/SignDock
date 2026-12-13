# SignDock 0.0.1 验证记录

## Build 10 插件包导入和签名

- [构建源码 feeb30c](https://github.com/HamizDev/SignDock/commit/feeb30c4432d2fd0f8eb2f6266870137457ce660)。从当前项目的插件页或文件工具导入动态库、Framework、资源 Bundle、ZIP 和 DEB。插件保存在各自项目中，支持启停、选择 App 或扩展，以及对可执行代码选择弱链接。
- [本轮构建与测试](https://github.com/HamizDev/SignDock/actions/runs/49089310036)的 22 项签名集成测试和 6 项安装服务测试通过。新增测试验证 gzip、XZ 和 Zstandard 的 DEB 数据载荷、拒绝无效归档路径，以及从 ZIP 导入 Framework 和资源并完成签名与封印校验。Framework 链接仅写入选定的扩展。原来的单动态库签名测试仍通过。
- 54 项 iOS 应用测试通过，包含 Build 9 的动态库项目记录向后兼容。
- 已实测从文件工具导入 ZIP，并检查插件、来源和目标组件的截图。覆盖 iPhone 18 Pro [浅色](https://github.com/HamizDev/SignDock/actions/runs/49089310036/artifacts/16666612079)、[深色](https://github.com/HamizDev/SignDock/actions/runs/49089310036/artifacts/16667390005)及 [iPad](https://github.com/HamizDev/SignDock/actions/runs/49089310036/artifacts/16667496237)。首轮开关用例在整行中央产生点击，失败前的事件坐标与截图已核对。单独的复测提交将点击移到右侧开关。
- [深色复测](https://github.com/HamizDev/SignDock/actions/runs/49091966672/artifacts/16668340735)三项界面用例通过。实测导入 ZIP 后点按开关，读回关闭状态，已核对关闭后的截图。复测提交只修改 XCTest 点击位置。
- [辅助功能复测](https://github.com/HamizDev/SignDock/actions/runs/49091966672/artifacts/16668256512)在最大辅助功能字号和增强对比度下成功导入、关闭插件，已核对截图。系统设置的“显示与文字大小”导航用例仍失败，降低透明度和实际 iPhone 安装后的插件加载待验证。
- [未签名 IPA](https://github.com/HamizDev/SignDock/actions/runs/49089310036/artifacts/16665268908)共 10,256,033 字节。已解包核对主应用和扩展的 Bundle ID、0.0.1 (10)、arm64、最低 iOS 17.0 和 iOS 27.2 SDK。SHA-256 为 `e6939895319601c3fec0c1a27c72394f58e76a5eb40e48717c64e512fe60b3be`。

## Build 9 自动配签

- [构建源码 a10b617](https://github.com/HamizDev/SignDock/commit/a10b617cde107275f1b7aaad8426c2ad327d36c6)。导入 IPA 时提取每个组件的 Bundle ID、XML/DER 权限和可读错误。描述文件匹配检查签发内容、证书、权限值、团队、有效期、设备及相关组件。
- 普通组件优先复用合格的通配符描述文件。没有适用描述文件时，预览明确或通配符 App ID、将启用的能力及设备。确认后通过 Apple API 申请、下载并校验开发或 Ad Hoc 描述文件，再使用现有 P12 签名。
- 仓库只自动提交 Apple API 支持且当前已映射的能力。App Groups、iCloud、Apple 登录和其他需额外配置的权限可以由已签发且匹配的描述文件授权。发现不匹配时显示原始权限键。变更已有 App ID 的能力后，Apple 可能使旧描述文件失效，需要重新生成。
- [本轮构建与测试](https://github.com/HamizDev/SignDock/actions/runs/49077594626)使用 Xcode 27.2。19 项核心签名集成、53 项 iOS 应用测试和 6 项安装服务测试通过。测试覆盖原始权限读取、通配符优先、手动覆盖、按权限值拒绝、无写入的预览、Apple API 请求格式、临时证书和动态库签名。签名空间不足时不发布半成品。
- [未签名 IPA](https://github.com/HamizDev/SignDock/actions/runs/49077594626/artifacts/16661634000)共 10,016,031 字节。已解包核对两个 Bundle ID、arm64、iOS 17.0 最低版本、iOS 27.2 SDK、三个 App Intent、三项快捷指令、三套替代图标和新增功能入口。SHA-256 为 `97509cb4993791c06cf089ee10ad55ec277af09efd425f3d65eb1bce1a11cb7f`。主应用与扩展均为 0.0.1 (9)。

Apple 请求使用模拟响应作回归，证书签名流程使用临时合成材料。真实团队角色、设备登记和远程能力签发还需在用户的开发者团队验证。

- [浅色](https://github.com/HamizDev/SignDock/actions/runs/49077594626/artifacts/16661533693)与[深色](https://github.com/HamizDev/SignDock/actions/runs/49077594626/artifacts/16661368970)各通过两项界面测试，包含签名身份与描述文件导入、能力页和开发者管理入口。已检查原始截图。
- [iPad](https://github.com/HamizDev/SignDock/actions/runs/49077594626/artifacts/16661798250)导航通过。已检查自适应证书页与工作区布局。
- [辅助功能](https://github.com/HamizDev/SignDock/actions/runs/49077594626/artifacts/16661942213)已记录最大字号和增强对比度截图。系统“显示与文字大小”的定位步骤仍失败，降低透明度未完成切换验证。

本轮共 **83 项通过、1 项失败**。

## Build 6 证书导入和签名能力

- 针对系统选择器中 P12 和描述文件置灰的反馈，使用独立的文件选择器并允许具体类型和通用项目。选择后再按扩展名判断类型并校验内容。缺少文件大小时按实际读取量执行上限检查。文件夹模式只列出当前目录的候选文件，点击某份文件后才读取内容。
- 证书详情按叶证书 DER 与描述文件的 `DeveloperCertificates` 对应。各份授权单独展示，过期文件保留提示。描述文件详情可独立查看 `Entitlements`，支持查找原始键、值和可读说明。页面用于查看元数据，签名时的 CMS、组件和授权校验仍由签名引擎执行。
- [构建与验证](https://github.com/HamizDev/SignDock/actions/runs/49019055141)使用 Xcode 27.2。macOS 上 14 项签名测试和安装服务的 6 项测试通过。
- [未签名 IPA](https://github.com/HamizDev/SignDock/actions/runs/49019055141/artifacts/16635452603)由 [01a6e2d](https://github.com/HamizDev/SignDock/commit/01a6e2d83c17489a0ab90e391154f84daa3798b0) 构建，共 6,790,705 字节。主应用和进度扩展均为 0.0.1 (6)，需要各自的签名配置。SHA-256 为 `d0f04e7490405d2f1ca9e4a94fb6604c619652f73b691a9170f1b1f3e8f8593e`。已核对 ZIP 完整性、两个 Bundle ID、arm64、iOS 17.0 最低版本、iOS 27.2 SDK 及 3 个 App Intent 和 3 个 App Shortcut 元数据。安装包中没有测试身份和描述文件。
- [iPhone 18 Pro 单元测试](https://github.com/HamizDev/SignDock/actions/runs/49019055141/artifacts/16636418310)共 42 项通过。新增 6 项覆盖两种文件入口的类型声明、扩展名、非递归目录读取、大小上限和临时副本清理、精确关联及权限值和搜索。
- iOS 27.2 模拟器[浅色](https://github.com/HamizDev/SignDock/actions/runs/49019055141/artifacts/16636298162)和[深色](https://github.com/HamizDev/SignDock/actions/runs/49019055141/artifacts/16636493611)各通过 2 项界面测试。每轮在模拟器本机的 SignDock 文件夹放入一对临时生成的自签名 P12 和配套的测试描述文件。实测打开“从文件夹导入”，选择 P12，确认导入，再选描述文件。通过描述文件详情与证书详情分别查看“签名能力”，均核对了 `aps-environment` 的 `development` 值。已检查两个配色下的文件列表、证书详情及能力页截图。
- [辅助功能](https://github.com/HamizDev/SignDock/actions/runs/49019055141/artifacts/16636207743)的系统脚本仍未进入“显示与文字大小”，该项计入失败。已查看最大系统字号与增强对比度下的工作区、证书页、软件源截图，三个证书导入入口均可辨认。降低透明度与恢复原设置仍未验证。
- [iPad Pro 11 英寸（M5）](https://github.com/HamizDev/SignDock/actions/runs/49019055141/artifacts/16636898858)在 iPadOS 27.2 模拟器的导航用例通过。已检查工作区、证书与软件源的自适应布局截图。

本轮共 **67 项通过、1 项失败**。测试文件只用于展示和匹配元数据，未获 Apple 签发。还需在真机检验用户原始位置的单文件置灰问题、外部文件夹授权、iCloud 和第三方文件提供方的下载行为，以及真实证书、主程序和扩展的安装授权。

## Build 5 软件源独立入口

- [应用提交 8b985af](https://github.com/HamizDev/SignDock/commit/8b985af85f98f25a0f090a8e7c41832832578d75)将导航选择从数字改为标签名称，避免标签重排影响导入和快捷指令的工作区跳转。iPhone 左侧依次为工作区、文件、证书、设置。iOS 27 使用原生 `.prominent` 将软件源单独放在右侧。iOS 26 的 iPhone 使用 `.search` 位置，早期系统保留相同顺序。
- [iPhone 18 Pro 浅色](https://github.com/HamizDev/SignDock/actions/runs/49008680857/artifacts/16631937647)与[深色](https://github.com/HamizDev/SignDock/actions/runs/49008680857/artifacts/16632570665)在 iOS 27.2 上通过。已核对原始截图，四项共用一个胶囊，软件源为独立的叠层图标。点击后直接显示软件源页面，未唤起键盘。检查了添加、取消、重新打开、回到工作区和安装设置返回。
- [iPad Pro 11 英寸（M5）](https://github.com/HamizDev/SignDock/actions/runs/49008680857/artifacts/16632561185)在 iPadOS 27.2 模拟器上使用自适应顶部标签栏。工作区、设置、软件源、添加与取消、切回工作区均通过。已检查工作区和软件源截图。
- [首次运行](https://github.com/HamizDev/SignDock/actions/runs/49008680857)共 59 项通过、1 项失败。14 项签名、6 项安装服务、36 项应用、3 项界面测试通过。最大字号时系统设置的文字已经显示，但行边缘在导航栏下，原测试在进入子页前反复滚动。[后续提交 d0e97d8](https://github.com/HamizDev/SignDock/commit/d0e97d867e80cc81afc5d633f309f70a0be66047)仅修改 UI 测试，按可见文字定位，保留状态读回和恢复检查。
- [中间复测](https://github.com/HamizDev/SignDock/actions/runs/49011195420)中，系统设置仍停在页面顶部。UI 日志显示，按钮尚未可点时脚本已根据其位置连续向下滑动。新的测试提交触发后，该轮剩余的 iPad 任务被工作流取消。
- [最新复测](https://github.com/HamizDev/SignDock/actions/runs/49013706097)对应 `e28dae7`，与安装包相比只修改了 UI 测试。**59 项通过、1 项失败**。iPhone 浅色、深色与 iPad 导航全部通过。已检查[辅助功能截图与结果](https://github.com/HamizDev/SignDock/actions/runs/49013706097/artifacts/16634223324)，确认最大字号和增强对比度下可以从工作区切换至独立的软件源入口。随后脚本点按系统设置的按钮及所在行，仍未进入“显示与文字大小”。降低透明度的切换和恢复均未得到验证，该用例仍计为失败。

### Build 5 交付包

[未签名 IPA](https://github.com/HamizDev/SignDock/actions/runs/49008680857/artifacts/16631755635)来自提交 `8b985af`，共 6,676,785 字节。已解包核对主 App 和进度扩展的 Bundle ID、0.0.1 (5)、arm64、iOS 17.0 最低版本和 iOS 27.2 SDK。主 App 包含 3 个 App Intent 和 3 个 App Shortcut 的元数据。安装前需要分别匹配主 App 及扩展的签名配置。

SHA-256 为 `e1862fc10f98301c8c331e79ee5e8955750eec28ad54bbd3f68d079ae65d08f9`。

## Build 4：原生 Liquid Glass

- 构建版本：**0.0.1 (4)**，源码提交 `5ffa496fcdc9ee49e21462db26ceb0a3334f3f1a`。
- [本轮 GitHub Actions](https://github.com/HamizDev/SignDock/actions/runs/48994765665)。工具链 **Xcode 27.2 (27B52)** / iOS 27.2 SDK，最低系统保持 iOS 17.0。
- 原生标签栏、导航栏、工具栏、菜单和 sheet；主要操作共用 glass/glassProminent，旧系统、降低透明度和增强对比度使用可读的系统按钮样式。
- 修复主按钮图标对比度和安装设置页重复的返回/关闭入口。将后续 UI 默认采用原生 Liquid Glass 的要求写入 `AGENTS.md`。

### Build 4 自动验证

- macOS 签名集成：**14 项通过**。临时 P12、CMS profile 与 Mach-O 主 App/扩展/Framework，由 OpenSSL 交叉验证 CMS；覆盖旧 App ID Prefix、目录别名、错密码、篡改、缺少扩展 profile、设备不匹配和取消。
- Python 安装服务：**6 项通过**。验证授权、hash、IPA 元数据、路径、限时下载、Range 和删除。
- iPhone arm64 Release 构建与 IPA 归档检查：**通过**。
- iOS 27.2 / iPhone 18 Pro 模拟器：**36 项应用测试通过**，包含真实 Vault 往返。浅色、深色两项完整导航与表单交互均通过；辅助功能自动化失败于进入系统设置，详见下方记录。
- 测试修正提交 `1fe0976fb47fc278b900367c1003408636739ac8` 的[最终回归](https://github.com/HamizDev/SignDock/actions/runs/49000576276)：**58 项通过、1 项失败**。辅助功能自动化仍未通过，不能将整条 workflow 标为通过。它相对发布包源码只修改 `UITests/SignDockUITests.swift` 与构建 workflow，应用代码、资源、工程及版本没有变化。

### Build 4 原生界面验证方法

- 使用公共 `simctl ui` 设置真实模拟器的浅色/深色与字号；每个场景独立启动 XCTest，测试前后都记录 CLI 读回。
- UI 测试不使用生产调试开关或强制配色。覆盖五个标签页、证书导入按钮可用性、添加软件源的空表单和取消、安装服务输入框与系统返回。
- 辅助功能场景使用最大系统字号，实际操作系统“设置”的降低透明度开关，并读取 UIKit 状态。状态读回来自 test runner；目标 App 的实际渲染另以原始截图检查。
- 每个场景要求 xcresult 中实际执行并通过一项测试；空测试选择不算成功。图像保存在独立 xcresult / artifact 中。
- 已检查[第三轮原始截图](https://github.com/HamizDev/SignDock/actions/runs/48994765665/artifacts/16626138072)：实际深色工作区、文件、证书和软件源弹窗正常；最大辅助功能字号及降低透明度下，文件筛选改为菜单、空间信息纵排、导入按钮换行、源弹窗使用 large detent，没有发现横向溢出。截图目视验收与整条 UI 自动化的通过状态分别记录。

### Build 4 构建产物

- [SignDock-0.0.1-build4-unsigned-ipa](https://github.com/HamizDev/SignDock/actions/runs/48994765665/artifacts/16624943911)，**6,670,721 字节**；未使用 Apple 开发者身份签名。
- SHA-256：`94983f14ff9f84886d0ca08cb4517c9dab303b4b76726012bcd2061cca5292fe`。
- 实际 IPA 主 App 为 `com.hamizdev.signdock`，进度扩展为 `com.hamizdev.signdock.progress`；两者均为 0.0.1 (4)、最低 iOS 17.0、SDK iphoneos27.2。
- 已核对实际 `Metadata.appintents/extract.actionsdata`：**3 个 App Intent、3 个 App Shortcut**。元数据存在不代表系统文件交接与语音触发已经通过真机验收。
- 真机包未夹带模拟器专用 entitlement 文件或开发者 profile；主 App 与扩展仍需分别匹配用户自己的合法签名配置。

### 构建与依赖

- RorkSign 0.6.6 的 37 个 Swift 源文件与上游 LICENSE 按 SHA-256 验证为未修改；只维护本地 native 构建清单，固定 Apple Swift Crypto 4.5.2，避免新工具链自动选择较旧的 WASI 分支。
- SwiftPM 与 Xcode 解析后均检查锁文件身份、来源、版本和 revision，构建使用已解析的版本。
- Debug 模拟器使用 Xcode 原生 ad-hoc 签名及应用自身 Keychain 命名空间；实际 Vault 往返测试使用随机 account 和生成的 Data，不读取用户凭据。真机 Release 的签名流程独立于该模拟器配置。

### 先前验证记录

- [Build 3 完整 CI](https://github.com/HamizDev/SignDock/actions/runs/48985238977)：Xcode 16.4 / iOS 18.5，55 项测试通过；用户随后确认已在手机安装。这条反馈不等于本轮 Build 4 真机验收。
- [首次玻璃适配运行](https://github.com/HamizDev/SignDock/actions/runs/48989800601)：全部任务通过，但人工检查发现所谓深色截图仍为浅色，因此未将它计为深色视觉验收。
- [第二轮运行](https://github.com/HamizDev/SignDock/actions/runs/48992447727)：36 项应用测试通过（含真实 Vault），两项 UI 测试失败。已根据附件修正 Settings 开关命中、弹窗关闭查询，并将系统外观改为独立场景设置与验证；没有靠跳过或删除功能断言获得通过。
- [第三轮运行](https://github.com/HamizDev/SignDock/actions/runs/48994765665)：36 项应用测试、浅色 UI 通过；深色在已关闭弹窗后的广域按钮 `isHittable` 查询失败，完整解码录屏确认弹窗已关闭且按钮可见。现改为导航栏内定位并实际重新打开/取消来验证交互。辅助功能已成功启用且生成四张 App 截图，失败位于恢复 Settings 时点到了外层 Cell；该失败保留记录，不以截图验收代替完整流程通过。
- [第四轮运行](https://github.com/HamizDev/SignDock/actions/runs/48998268283)：14 项签名核心、6 项安装服务、36 项应用测试、浅色及深色 UI 均通过，合计 58 项；设备 Release 构建通过。辅助功能测试在启动 SignDock 前，未能从系统“辅助功能”页面进入“显示与文字大小”。最大字号下的原始截图和 UI 层级确认该入口仍可见，最终修正按可见 Cell 的右侧箭头定位，并继续保留进入页面、状态读回和恢复设置的检查。
- [最终运行](https://github.com/HamizDev/SignDock/actions/runs/49000576276)：辅助功能场景的最大字号前置检查通过，但按可见 Cell 的右侧箭头点击后，目标 Settings 导航栏仍未出现。失败位置为 `openDisplayTextSettings`，发生在第一次进入系统设置、修改降低透明度之前；SignDock 未启动，因此该结果没有覆盖目标 App 的辅助功能流程。保留失败及[原始附件](https://github.com/HamizDev/SignDock/actions/runs/49000576276/artifacts/16628414306)，不跳过测试、不将目视检查替代为自动化通过。本轮停止重复尝试，后续单独修复系统 Settings 自动化。

## 必须用真实设备/账号验收

| 场景 | 验收点 | 本环境状态 |
| --- | --- | --- |
| P12 导入 | 正确与错误密码、临时身份、保存后重启、锁定设备 | 无真实用户凭据，未执行 |
| Apple API | 官方团队 key 权限、选中证书精确匹配、设备、生成/复用每组件 profile | 无账号 API key，未执行 |
| 真正 Apple profile | CMS 完整性、证书授权、旧 App ID Prefix、扩展能力 | 只有合成测试材料 |
| 吊销检测 | 网络正常/断网/明确吊销响应/Apple 链获取 | API已接；未以真实吊销证书执行 |
| 签名 IPA 安装 | Ad Hoc/开发签名、目标 UDID、主 App+小组件实际启动 | 用户已确认 Build 3 在手机安装；Build 5 与实际签名结果仍待设备反馈 |
| 灵动岛 | 开始、进度、取消、失败、系统关闭 Live Activities | 编译目标及状态代码；待真机 |
| 后台 | 锁屏、切后台、系统终止、取消清理 | 待真机；不宣称无限后台 |
| 快捷指令 | 文件输入、默认身份、返回 IPA、同时调用防串包 | App Intents 已接入；系统交接待真机 |
| 安装服务 | 自有域名 TLS、上传、系统安装提示、到期与删除 | 服务逻辑自动测试；未部署公网/真机 |
| 软件源 | 实际源刷新、取消大文件、空间不足 | 合成源与文件测试；真实源选择由用户 |
| 其他设备布局 | iOS 17、18、26 和 27.3 的设备及 iPad 多窗口 | 已检查 27.2 模拟器的 iPhone 和 11 英寸 iPad 竖屏，其他组合待验证 |

## 重要区分

- Profile 预览只读元数据；签名前另做 CMS 摘要/签名完整性检查。该检查没有把自行签出的 CMS 当作 Apple 授权。
- RorkSign 输出还需要 SignDock 检查代码页、CMS 签名证书、Info.plist/CodeResources 特殊哈希槽，以及每组件实际嵌入的 profile/entitlements。
- 证书在团队列表中找不到、无法联网或正响应缺失，一律不能显示“已吊销”。
- 收到 itms-services 的 open 成功回调只能表示系统接受交接，不是安装成功回执。
