import Foundation

struct AutomaticProvisioningPlan: Sendable {
    struct Registration: Sendable {
        let identifier: String
        let existingID: String?
        let enable: [AppleAppCapability]
    }

    struct Component: Identifiable, Sendable {
        let target: AppSigningTarget
        let existingData: Data?
        let profileName: String?
        let registration: Registration?
        let issue: String?
        var id: String { target.report.component.path }
    }

    let components: [Component]
    let certificate: Resource
    let device: Resource
    let kind: ProvisionKind
    var canProceed: Bool { !components.isEmpty && components.allSatisfy { $0.issue == nil } }
}

struct AutomaticProvisioning {
    let api: AppleAPI

    func preview(targets: [AppSigningTarget], local: [AssessedProfiles.Candidate],
                 identity: StoredCertificate, device: Resource, overrides: [String: String]) async throws -> AutomaticProvisioningPlan {
        guard device.isEnabledIOSDevice, let udid = device.attributes.udid,
              !targets.isEmpty, targets.allSatisfy({ IPAEditor.validBundle($0.bundle) }),
              Set(targets.map(\.bundle)).count == targets.count else {
            throw DockError.invalid("检查目标组件的 Bundle ID，并选择已登记的设备。")
        }
        let matching = try await api.certificates().filter {
            $0.certificate == identity.certificateDER && $0.attributes.activated != false && ($0.expiry ?? .distantPast) > Date()
        }
        guard matching.count == 1, let certificate = matching.first else {
            throw DockError.invalid("团队中找不到和这张 P12 完全匹配的有效证书。")
        }
        let kind = try ProvisionKind.from(certificate: certificate)
        let bundles = try await api.bundleIdentifiers()
        let alreadyLocal = AssessedProfiles.select(targets: targets, local: local,
            certificate: identity.certificateDER, udid: udid, overrides: overrides)
        var components: [AutomaticProvisioningPlan.Component] = []
        var proposedWildcards: [String] = []
        var loadedProfiles: [String: [ProfileDownload]] = [:]
        for target in targets {
            try Task.checkCancellation()
            if let data = alreadyLocal.accepted[target.bundle] {
                components.append(.init(target: target, existingData: data, profileName: alreadyLocal.profileNames[target.bundle],
                                        registration: nil, issue: nil))
                continue
            }
            if target.report.issue != nil || (overrides[target.bundle].map { !$0.isEmpty } ?? false) {
                components.append(.init(target: target, existingData: nil, profileName: nil, registration: nil,
                                        issue: alreadyLocal.explanation[target.bundle]))
                continue
            }
            let registered = bundles.filter { bundle in
                guard let identifier = bundle.attributes.identifier else { return false }
                return identifier == target.bundle || target.ordinary && AppSigningTarget.match(pattern: identifier, bundle: target.bundle)
            }.sorted { lhs, rhs in
                let a = lhs.attributes.identifier ?? "", b = rhs.attributes.identifier ?? ""
                if a.contains("*") != b.contains("*") { return a.contains("*") }
                return a.count > b.count
            }
            var reusable: ProfileDownload?
            for appID in registered {
                let profiles: [ProfileDownload]
                if let cached = loadedProfiles[appID.id] { profiles = cached }
                else {
                    profiles = try await loadProfiles(appID: appID, kind: kind)
                    loadedProfiles[appID.id] = profiles
                }
                reusable = profiles.first { profile in
                    (try? target.validate(profile.data, certificate: identity.certificateDER, udid: udid)) != nil
                }
                if reusable != nil { break }
            }
            if let reusable {
                components.append(.init(target: target, existingData: reusable.data, profileName: reusable.name,
                                        registration: nil, issue: nil))
                continue
            }
            if !target.manualKeys.isEmpty {
                let keys = target.manualKeys.joined(separator: "、")
                components.append(.init(target: target, existingData: nil, profileName: nil, registration: nil,
                    issue: "需要包含以下权限的描述文件，或先在 Apple Developer 配置对应资源和授权：\(keys)"))
                continue
            }
            let existing: Resource?
            let identifier: String
            if target.ordinary {
                existing = registered.first { $0.attributes.identifier?.contains("*") == true }
                if let wildcard = existing?.attributes.identifier {
                    identifier = wildcard
                } else if let prepared = proposedWildcards.first(where: { AppSigningTarget.match(pattern: $0, bundle: target.bundle) }) {
                    identifier = prepared
                } else {
                    identifier = AppSigningTarget.wildcardNamespace(for: target.bundle) ?? target.bundle
                    proposedWildcards.append(identifier)
                }
            } else {
                existing = registered.first { $0.attributes.identifier == target.bundle }
                identifier = target.bundle
            }
            var capabilities = target.capabilities
            if let existing, !capabilities.isEmpty {
                let enabled = try await api.capabilities(bundleID: existing.id)
                capabilities.removeAll { enabled.contains($0.rawValue) }
            }
            components.append(.init(target: target, existingData: nil, profileName: nil,
                registration: .init(identifier: identifier, existingID: existing?.id, enable: capabilities), issue: nil))
        }
        return AutomaticProvisioningPlan(components: components, certificate: certificate, device: device, kind: kind)
    }

    func apply(_ plan: AutomaticProvisioningPlan) async throws -> [String: Data] {
        guard plan.canProceed, let certificate = plan.certificate.certificate, let udid = plan.device.attributes.udid else {
            throw DockError.invalid("请先解决预览中的权限问题。")
        }
        let devices = try await api.devices()
        guard let device = devices.first(where: { $0.id == plan.device.id && $0.isEnabledIOSDevice
            && $0.attributes.udid?.caseInsensitiveCompare(udid) == .orderedSame }) else {
            throw DockError.invalid("所选设备的登记状态已变化，请重新预览。")
        }
        guard let currentCertificate = try await api.certificates().first(where: {
            $0.id == plan.certificate.id && $0.attributes.activated != false && $0.certificate == certificate &&
                ($0.expiry ?? .distantPast) > Date()
        }), try ProvisionKind.from(certificate: currentCertificate) == plan.kind else {
            throw DockError.invalid("所选证书的状态已变化，请重新预览。")
        }
        var output: [String: Data] = [:]
        var shared: [String: Data] = [:]
        var materials: [String: SigningService.ProfileMaterial] = [:]
        for component in plan.components {
            try Task.checkCancellation()
            let target = component.target
            do {
                let data: Data
                if let reusable = component.existingData {
                    data = reusable
                } else if let action = component.registration {
                    if let existing = shared[action.identifier],
                       (try? target.validate(existing, certificate: certificate, udid: udid)) != nil {
                        data = existing
                    } else {
                        data = try await makeProfile(for: action, target: target, certificate: currentCertificate, device: device, kind: plan.kind)
                        shared[action.identifier] = data
                    }
                } else { throw DockError.invalid("描述文件计划缺少操作。") }
                materials[target.bundle] = try target.validate(data, certificate: certificate, udid: udid)
                output[target.bundle] = data
            } catch { throw DockError.invalid("\(target.bundle) · \(error.localizedDescription)") }
        }
        for component in plan.components {
            let target = component.target
            guard let bytes = output[target.bundle], let material = materials[target.bundle],
                  material.team == materials.values.first?.team else {
                throw DockError.invalid("各组件的描述文件需要属于同一个开发团队。")
            }
            let relatedPrefix = target.associatedBundle.flatMap { materials[$0]?.appIdentifierPrefix }
            _ = try target.validate(bytes, certificate: certificate, udid: udid, associatedPrefix: relatedPrefix)
        }
        return output
    }

    private func makeProfile(for action: AutomaticProvisioningPlan.Registration, target: AppSigningTarget,
                             certificate: Resource, device: Resource, kind: ProvisionKind) async throws -> Data {
        let appID: Resource
        if let existing = try await api.bundle(identifier: action.identifier) {
            if let expected = action.existingID, existing.id != expected { throw DockError.invalid("App ID 已变化，请重新预览。") }
            appID = existing
        } else {
            guard action.existingID == nil else { throw DockError.invalid("计划复用的 App ID 已不存在，请重新预览。") }
            appID = try await api.createBundle(identifier: action.identifier)
        }
        guard appID.attributes.identifier == action.identifier, appID.type == "bundleIds",
              let der = certificate.certificate, let udid = device.attributes.udid else {
            throw DockError.invalid("Apple 返回了不同的 App ID 或签名资源。")
        }
        if !target.capabilities.isEmpty {
            let enabled = try await api.capabilities(bundleID: appID.id)
            let missing = target.capabilities.filter { !enabled.contains($0.rawValue) }
            guard missing.allSatisfy(action.enable.contains) else {
                throw DockError.invalid("App ID 上的能力已变化，请重新预览。")
            }
            for capability in missing {
                do { try await api.enableCapability(capability, bundleID: appID.id) }
                catch { throw DockError.invalid("配置 \(capability.title) 失败 · \(error.localizedDescription)") }
            }
        }
        if let available = try await loadProfiles(appID: appID, kind: kind).first(where: {
            (try? target.validate($0.data, certificate: der, udid: udid)) != nil
        }) { return available.data }
        let receipt = try await api.createProfile(bundle: appID, certificate: certificate, device: device, kind: kind)
        let profile = try await api.profile(id: receipt.id)
        guard profile.attributes.profileType == kind.rawValue, profile.attributes.profileState == "ACTIVE",
              let data = profile.profile else { throw DockError.invalid("Apple 暂未返回有效描述文件。可刷新后重新预览。") }
        return data
    }

    private struct ProfileDownload {
        let name: String
        let data: Data
    }

    private func loadProfiles(appID: Resource, kind: ProvisionKind) async throws -> [ProfileDownload] {
        let records = try await api.profiles(bundleID: appID.id)
        var profiles: [ProfileDownload] = []
        for record in records where record.attributes.profileType == kind.rawValue && record.attributes.profileState == "ACTIVE" {
            try Task.checkCancellation()
            let profile = if record.profile != nil { record } else { try await api.profile(id: record.id) }
            if profile.attributes.profileType == kind.rawValue, profile.attributes.profileState == "ACTIVE",
               let data = profile.profile, data.count <= 1_000_000 {
                profiles.append(.init(name: profile.title, data: data))
            }
        }
        return profiles
    }
}
