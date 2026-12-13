# SignDock 功能对照

参考 LCSign 官网和 v1.5-2 发布记录。SignDock 使用自己的界面、图标和项目格式。下表按可完成的操作核对功能。

| 功能 | SignDock Build 10 | 后续 |
| --- | --- | --- |
| 工作区 | IPA、TIPA 和解包后的 iOS .app，HTTPS 下载，保存独立项目，同 Bundle ID 更新项目，保留自定义名称、标识和图标 | 可移植的项目备份、恢复和变更历史 |
| 打包与签装 | 输出新 IPA，主应用和扩展独立匹配描述文件，签名和校验，配置 HTTPS 服务后上传并交给 iOS 安装 | 多任务队列和持久恢复，安装阶段的状态与通知 |
| 插件及动态库 | 从工作区或文件工具导入本地 .dylib、iOS 动态 Framework、资源 Bundle 及 DEB/ZIP 包。按主应用或扩展配置目标、启停和弱链接，随 IPA 签名并检查链接、可执行文件签名及资源封印 | 配置导出、运行时插件设置及崩溃恢复 |
| 描述文件和证书 | 多证书，P12/PFX，文件夹或证书 ZIP，导出加密 P12 及关联描述文件，证书链、有效期、吊销查询和分描述文件 Entitlements | 多 P12 证书批量导入、可选备份同步和存取码 |
| Apple 开发者管理 | 本机生成 CSR，通过团队 API 申请 Apple Development 证书，保存私钥和证书，恢复待完成申请，登记或复用设备，注册 App ID 并生成开发或 Ad Hoc 描述文件。Build 9 从 IPA 自动解析权限、检查描述文件并支持经确认的自动配置 | 真机验证 Apple 签发、团队权限、设备和能力配置 |
| 软件源 | AltStore JSON、公开 GitHub Releases、跨源搜索、下拉刷新、下载后进入签装预览 | 私有源身份验证、分组排序和更新提醒 |
| 文件工具 | 子目录、递归搜索、复制/移动、系统预览、文本和 Plist 编辑、查找替换、十六进制查看与小文件编辑、ZIP 压缩解压、Mach-O 依赖查看 | 多选批处理、加密 ZIP 与其他归档格式、目标包内通用依赖编辑、Assets.car、局域网传输 |
| 外观与系统 | 原生 Liquid Glass、四个强调色、四个桌面图标、IPA 分享、快捷指令和签名实时活动 | 更多语言、本地通知、应用内更新和安装实时活动 |

在“证书”右上角进入“开发者管理”，配置团队 P8、Key ID 和 Issuer ID。申请的私钥写入本机钥匙串。使用证书和选定设备预览 App ID 与描述文件操作，再提交给 Apple。每个 App ID 仍按其实际配置获得授权。

参考 [LCSign 官网](https://www.sign.lc/)、[v1.5-2 发布记录](https://t.me/huamidev/2980)和 [App Store Connect API](https://developer.apple.com/documentation/appstoreconnectapi/)。
