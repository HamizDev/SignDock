# SignDock 0.0.1 验证记录

## 自动验证

- 当前批次：**0.0.1 (3)**，代码提交 `9b59a2deeaae59932bfb7eeb33de6a63edd46c9d`。
- [GitHub Actions 验证记录](https://github.com/HamizDev/SignDock/actions/runs/48984248222)，工具链 Xcode 16.4 (16F6)。
- Python 安装服务测试：**6 项通过**，本地与当前 CI 均实际执行。验证授权、hash、IPA 元数据、路径、限时下载、Range 和删除。
- Swift 签名集成测试：**14 项通过**。生成临时 P12、CMS profile 与 Mach-O 主 App/扩展/Framework，由 OpenSSL 交叉验证生成的 CMS；覆盖旧 App ID Prefix、目录别名、错密码、篡改、缺少扩展 profile、设备不匹配和取消。
- iOS 18.5 / iPhone 16 Pro 模拟器：**35 项通过**，覆盖证书事务/状态、描述文件匹配、IPA 映射、安装链接、软件源与文件库存储。
- iPhone arm64 Release 构建及 IPA 归档检查：**通过**。主 App 和进度扩展的版本均为 0.0.1 (3)，最低 iOS 17.0。
- 合计 **55 项自动测试通过**。上述运行中的模拟器测试步骤成功，后续截图步骤因目标模拟器处于 Shutdown 状态失败；已补齐截图前的设备选择、启动及 App 安装步骤。
- 后续提交 `bb07602b8c7e0fcde072fb82ca8aacfdcee1b57c` 仅修改构建脚本和验证文档。[后续完整 CI](https://github.com/HamizDev/SignDock/actions/runs/48985238977) 的四项任务全部通过，包含再次执行 55 项测试、iPhone Release 构建、启动模拟器 App 和截图。已目视检查工作区截图：中文内容、导入入口和五个底部标签均正常显示。

## 当前构建产物

- `SignDock-0.0.1-build3-unsigned.ipa`，6,550,741 字节；尚未使用 Apple 开发者身份签名。
- SHA-256：`10fe3f7c2185c3613407d632c8c11ec196a3930d7651993c17953729ade5bc4e`。
- 包内主 App 为 `com.hamizdev.signdock`，进度扩展为 `com.hamizdev.signdock.progress`，需要分别匹配签名配置。
- 已从实际 IPA 解析 `Metadata.appintents/extract.actionsdata`，确认包含打开工作区、导入 IPA、签名 IPA 三个动作和三个 App Shortcut。
- Xcode 16.4 的 SSU 训练阶段仍输出非阻断的 `Unable to parse extract.actionsdata` 诊断；最终动作元数据和 NLU 资源均已生成。系统内动作发现、文件交接和语音触发仍列在真机验收中，不以元数据存在代替运行测试。

## 必须用真实设备/账号验收

| 场景 | 验收点 | 本环境状态 |
| --- | --- | --- |
| P12 导入 | 正确与错误密码、临时身份、保存后重启、锁定设备 | 无真实用户凭据，未执行 |
| Apple API | 官方团队 key 权限、选中证书精确匹配、设备、生成/复用每组件 profile | 无账号 API key，未执行 |
| 真正 Apple profile | CMS 完整性、证书授权、旧 App ID Prefix、扩展能力 | 只有合成测试材料 |
| 吊销检测 | 网络正常/断网/明确吊销响应/Apple 链获取 | API已接；未以真实吊销证书执行 |
| 签名 IPA 安装 | Ad Hoc/开发签名、目标 UDID、主 App+小组件实际启动 | 无连接的 iPhone，未执行 |
| 灵动岛 | 开始、进度、取消、失败、系统关闭 Live Activities | 编译目标及状态代码；待真机 |
| 后台 | 锁屏、切后台、系统终止、取消清理 | 待真机；不宣称无限后台 |
| 快捷指令 | 文件输入、默认身份、返回 IPA、同时调用防串包 | App Intents 已接入；系统交接待真机 |
| 安装服务 | 自有域名 TLS、上传、系统安装提示、到期与删除 | 服务逻辑自动测试；未部署公网/真机 |
| 软件源 | 实际源刷新、取消大文件、空间不足 | 合成源与文件测试；真实源选择由用户 |

## 重要区分

- Profile 预览只读元数据；签名前另做 CMS 摘要/签名完整性检查。该检查没有把自行签出的 CMS 当作 Apple 授权。
- RorkSign 输出还需要 SignDock 检查代码页、CMS 签名证书、Info.plist/CodeResources 特殊哈希槽，以及每组件实际嵌入的 profile/entitlements。
- 证书在团队列表中找不到、无法联网或正响应缺失，一律不能显示“已吊销”。
- 收到 itms-services 的 open 成功回调只能表示系统接受交接，不是安装成功回执。
