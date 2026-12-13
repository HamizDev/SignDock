import Foundation

/// Display-only metadata. Never use these summaries to authorize signing.
struct CertificateCapability: Identifiable, Sendable {
    let id: String
    let title: String
    let detail: String
    let value: String
    let flag: Bool?

    init(key: String, raw: Any) {
        id = key
        (title, detail) = Self.describe(key)
        if let number = raw as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
            flag = number.boolValue
            value = number.boolValue ? "true" : "false"
        } else {
            flag = nil
            value = Self.render(raw)
        }
    }

    static func entries(_ metadata: ProfileMetadata) -> [Self] {
        // Show application services first, while keeping identity and other keys.
        let identifiers = ["application-identifier", "com.apple.developer.team-identifier"]
        return metadata.entitlements.map { Self(key: $0.key, raw: $0.value) }.sorted {
            let a = identifiers.contains($0.id), b = identifiers.contains($1.id)
            return a == b ? $0.id < $1.id : !a
        }
    }

    func matches(_ text: String) -> Bool {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty || [title, detail, id, value].contains { $0.localizedCaseInsensitiveContains(query) }
    }

    private static func render(_ raw: Any) -> String {
        if let string = raw as? String { return string.isEmpty ? "\"\"" : string }
        if let number = raw as? NSNumber { return number.stringValue }
        if let date = raw as? Date { return ISO8601DateFormatter().string(from: date) }
        if let bytes = raw as? Data { return "Base64 · " + bytes.base64EncodedString() }
        if JSONSerialization.isValidJSONObject(raw),
           let json = try? JSONSerialization.data(withJSONObject: raw, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
            return String(decoding: json, as: UTF8.self)
        }
        // Nested dates and data have no lossless JSON representation.
        if let xml = try? PropertyListSerialization.data(fromPropertyList: raw, format: .xml, options: 0) {
            return String(decoding: xml, as: UTF8.self)
        }
        return String(describing: raw)
    }

    private static func describe(_ key: String) -> (String, String) {
        func copy(_ zh: String, _ en: String, _ hint: String, _ explanation: String) -> (String, String) {
            (certificateText(zh, en), certificateText(hint, explanation))
        }
        switch key {
        case "aps-environment", "com.apple.developer.aps-environment":
            return copy("推送通知", "Push Notifications", "development 为开发环境，production 为生产环境。", "Selects the development or production APNs environment.")
        case "com.apple.security.application-groups":
            return copy("应用群组", "App Groups", "主应用和扩展可以通过列出的群组共享数据。", "Shared containers for the app and its extensions.")
        case "keychain-access-groups":
            return copy("钥匙串共享", "Keychain Sharing", "限制应用可访问的钥匙串群组。", "Limits the keychain access groups the app can use.")
        case "com.apple.developer.associated-domains":
            return copy("关联域名", "Associated Domains", "用于通用链接、共享网站凭据等服务。", "Used for Universal Links and shared web credentials.")
        case "com.apple.developer.applesignin":
            return copy("通过 Apple 登录", "Sign in with Apple", "允许应用请求 Apple 账号登录。", "Enables Apple Account sign-in.")
        case "com.apple.developer.icloud-services":
            return copy("iCloud 服务", "iCloud Services", "列出 CloudKit 或 iCloud 文稿等服务。", "Lists supported services such as CloudKit or iCloud Documents.")
        case "com.apple.developer.icloud-container-identifiers", "com.apple.developer.ubiquity-container-identifiers":
            return copy("iCloud 容器", "iCloud Containers", "限制应用可使用的 iCloud 容器。", "Limits the iCloud containers the app can use.")
        case "com.apple.developer.icloud-container-environment":
            return copy("iCloud 容器环境", "iCloud Container Environment", "指定 CloudKit 使用的开发或生产环境。", "Selects the development or production CloudKit environment.")
        case "com.apple.developer.ubiquity-kvstore-identifier":
            return copy("iCloud 键值存储", "iCloud Key-Value Storage", "用于在设备间同步少量应用数据。", "Syncs small amounts of app data across devices.")
        case "com.apple.developer.networking.networkextension":
            return copy("网络扩展", "Network Extensions", "列出允许使用的网络扩展类型。", "Lists permitted Network Extension types.")
        case "com.apple.developer.networking.vpn.api":
            return copy("个人 VPN", "Personal VPN", "用于配置和管理个人 VPN 连接。", "Configures and manages personal VPN connections.")
        case "com.apple.developer.networking.wifi-info":
            return copy("无线局域网信息", "Wi-Fi Information", "读取当前网络信息仍需满足系统条件。", "Access to network information is subject to system requirements.")
        case "com.apple.developer.in-app-payments":
            return copy("Apple Pay", "Apple Pay", "列出可用于收款的商户标识。", "Lists permitted payment merchant identifiers.")
        case "com.apple.developer.pass-type-identifiers":
            return copy("钱包凭证", "Wallet Passes", "限制可访问的钱包凭证类型。", "Limits which types of Wallet passes can be accessed.")
        case "com.apple.developer.healthkit", "com.apple.developer.healthkit.access":
            return copy("健康数据", "HealthKit", "使用健康数据还需要用户单独授权。", "Health data also requires user permission.")
        case "com.apple.developer.game-center":
            return copy("游戏中心", "Game Center", "用于排行榜、成就等游戏服务。", "Used for leaderboards, achievements and other game services.")
        case "com.apple.developer.siri":
            return copy("Siri", "Siri", "用于 SiriKit 交互。", "Used for SiriKit interactions.")
        case "com.apple.developer.usernotifications.communication":
            return copy("通信通知", "Communication Notifications", "支持显示发件人等通信信息。", "Enables communication notifications with sender information.")
        case "com.apple.developer.usernotifications.time-sensitive":
            return copy("时效性通知", "Time Sensitive Notifications", "时效性通知仍受用户通知设置控制。", "Delivery also depends on the user's notification settings.")
        case "com.apple.developer.usernotifications.critical-alerts":
            return copy("重要警告", "Critical Alerts", "发送重要警告仍需用户授权。", "Critical alerts also require user authorization.")
        case "com.apple.developer.nfc.readersession.formats":
            return copy("NFC 标签读取", "NFC Tag Reading", "列出可以读取的 NFC 标签格式。", "Lists supported NFC tag formats.")
        case "com.apple.developer.devicecheck.appattest-environment":
            return copy("App Attest", "App Attest", "指定 App Attest 验证环境。", "Selects the App Attest environment.")
        case "com.apple.developer.family-controls":
            return copy("家庭控制", "Family Controls", "用于屏幕使用时间相关功能。", "Used for Screen Time features.")
        case "get-task-allow":
            return copy("调试权限", "Debugging", "控制调试器能否附加到应用。", "Controls whether a debugger can attach to the app.")
        case "beta-reports-active":
            return copy("测试版报告", "Beta Reports", "用于 TestFlight 测试版反馈。", "Used for TestFlight beta reporting.")
        case "application-identifier":
            return copy("应用标识", "Application Identifier", "限定可签名的应用标识范围。", "Restricts the permitted application identifiers.")
        case "com.apple.developer.team-identifier":
            return copy("开发团队", "Development Team", "限定应用所属的开发团队。", "Identifies the app's development team.")
        default: return (certificateText("其他授权项", "Other Entitlement"), "")
        }
    }
}

extension StoredCertificate {
    var importedChain: [Data] {
        var seen = Set<Data>()
        return ([certificateDER] + chainDER).filter { seen.insert($0).inserted }
    }

    // A team can hold several certificates with different authorizations.
    // Keep each matching profile separate, even if the App ID is the same.
    func linkedProfiles(in profiles: [StoredProfile]) -> [StoredProfile] {
        profiles.filter { (try? ProfileMetadata($0.data))?.certificates.contains(certificateDER) == true }
            .sorted { $0.expiry > $1.expiry }
    }
}
