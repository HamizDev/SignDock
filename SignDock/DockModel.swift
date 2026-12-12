import SwiftUI
import UniformTypeIdentifiers

struct ProvisionPlan {
    let bundle: String
    let certificate: Resource
    let device: Resource
    let kind: ProvisionKind
    let existingBundle: Resource?
    let reusable: Resource?
    let reusableData: Data?
    var summary: String {
        if reusable != nil { return "Reuse an existing active, matching profile." }
        if existingBundle == nil { return "Register an explicit Bundle ID and create one profile." }
        return "Create one profile for the existing Bundle ID."
    }
}

@MainActor
final class DockModel: ObservableObject {
    @Published var credentials: TeamCredentials?
    @Published var localCert: LocalCertificate?
    @Published var importedProfile: ProfileMetadata?
    @Published var retainedIdentity = false
    @Published var importedProfileData: Data?
    @Published var remoteCert: Resource?
    @Published var devices: [Resource] = []
    @Published var selectedDevice = ""
    @Published var bundle = ""
    @Published var plan: ProvisionPlan?
    @Published var result: ProfileMetadata?
    @Published var resultData: Data?
    @Published var message = ""
    @Published var busy = false
    @Published var logs: [String] = []

    init() {
        do {
            if let data = try Vault.load("team") {
                credentials = try JSONDecoder().decode(TeamCredentials.self, from: data)
            }
            if let data = try Vault.load("certificate") { localCert = LocalCertificate(data: data) }
            if let bytes = try Vault.load("manualIdentity") {
                let saved = try JSONDecoder().decode(SavedIdentity.self, from: bytes)
                retainedIdentity = saved.certificate == localCert?.data
            }
            if let bytes = try Vault.load("manualProfile") {
                importedProfile = try ProfileMetadata(bytes)
                importedProfileData = bytes
            }
            if let data = try Vault.load("lastProfile") {
                result = try ProfileMetadata(data)
                resultData = data
            }
        } catch { message = "Local resource could not be loaded. Reimport it." }
    }

    @discardableResult
    func saveCredentials(_ input: TeamCredentials) -> Bool {
        do {
            try input.validate()
            try Vault.save(JSONEncoder().encode(input), name: "team")
            credentials = input
            invalidateResources()
            report("Team API key saved locally.")
            return true
        } catch { report(error.localizedDescription); return false }
    }

    func forgetCredentials() {
        do {
            try Vault.remove("team")
            credentials = nil
            invalidateResources()
            report("Local API key removed. Apple key was not revoked.")
        } catch { report(error.localizedDescription) }
    }

    func importCertificate(_ data: Data, password: String, retain: Bool = false) {
        do {
            let cert = try LocalCertificate.inspect(p12: data, password: password)
            if retain {
                guard data.count <= 100_000 else { throw DockError.invalid("P12 too large for local credential storage.") }
                let saved = SavedIdentity(pkcs12: data, password: password, certificate: cert.data)
                try Vault.save(JSONEncoder().encode(saved), name: "manualIdentity")
            } else {
                try Vault.remove("manualIdentity")
            }
            try Vault.save(cert.data, name: "certificate")
            retainedIdentity = retain
            localCert = cert
            invalidateResources()
            report(retain ? "Signing identity saved in device-only Keychain." : "Public certificate imported. Private P12 and password not saved.")
        } catch { report(error.localizedDescription) }
    }

    func importProfile(_ data: Data) {
        do {
            let metadata = try ProfileMetadata(data)
            try Vault.save(data, name: "manualProfile")
            importedProfile = metadata
            importedProfileData = data
            plan = nil
            report("Profile metadata read locally.")
        } catch { report(error.localizedDescription) }
    }

    func forgetManualIdentity() {
        do {
            try Vault.remove("manualIdentity")
            retainedIdentity = false
            report("Stored P12 and password removed locally.")
        } catch { report(error.localizedDescription) }
    }

    func forgetImportedProfile() {
        do {
            try Vault.remove("manualProfile")
            importedProfile = nil
            importedProfileData = nil
            plan = nil
            report("Imported profile removed locally.")
        } catch { report(error.localizedDescription) }
    }

    func invalidateResources() {
        remoteCert = nil
        devices = []
        selectedDevice = ""
        plan = nil
    }

    private func report(_ text: String) {
        message = text
        logs.insert(text, at: 0)
        if logs.count > 30 { logs.removeLast() }
    }

    private func api() throws -> AppleAPI {
        guard let credentials else { throw DockError.invalid("Import a team API key first.") }
        return AppleAPI(credentials: credentials)
    }

    private func findCertificate(_ records: [Resource], local: LocalCertificate) throws -> Resource {
        let matches = records.filter {
            $0.certificate == local.data && $0.attributes.activated != false && ($0.expiry ?? .distantPast) > Date()
        }
        guard matches.count == 1, let cert = matches.first else {
            throw DockError.invalid("No unique, active Apple certificate matches the P12. Check the team, type and expiry.")
        }
        _ = try ProvisionKind.from(certificate: cert)
        return cert
    }

    func refresh() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        invalidateResources()
        do {
            let api = try api()
            let all = try await api.certificates()
            let allDevices = try await api.devices()
            devices = allDevices.filter {
                $0.attributes.status == "ENABLED" && ($0.attributes.platform == "IOS" || ["IPHONE", "IPAD", "IPOD"].contains($0.attributes.deviceClass ?? "")) &&
                $0.attributes.udid != nil
            }
            if let localCert {
                remoteCert = try findCertificate(all, local: localCert)
            }
            let hints = importedProfile?.devices ?? []
            let hinted = devices.filter { device in
                guard let udid = device.attributes.udid else { return false }
                return hints.contains { $0.caseInsensitiveCompare(udid) == .orderedSame }
            }
            if hinted.count == 1 { selectedDevice = hinted[0].id }
            else if devices.count == 1 { selectedDevice = devices[0].id }
            report(remoteCert == nil ? "API connected. Import a P12 to match a certificate." : "API connected. Signing certificate matched.")
        } catch { report(error.localizedDescription) }
    }

    private var expectedTeam: [String] {
        guard let localCert, let profile = importedProfile, profile.certificates.contains(localCert.data) else { return [] }
        return profile.teamIDs
    }

    private func validatedProfile(_ resource: Resource, data: Data, bundle: String, cert: Resource, device: Resource, kind: ProvisionKind) -> ProfileMetadata? {
        guard resource.attributes.profileState == "ACTIVE",
              resource.attributes.profileType == kind.rawValue,
              let certData = cert.certificate,
              let udid = device.attributes.udid,
              let metadata = try? ProfileMetadata(data),
              metadata.matches(bundle: bundle, cert: certData, udid: udid, development: kind == .development, expectedTeam: expectedTeam) else { return nil }
        return metadata
    }

    private func lookup(api: AppleAPI, identifier: String, certificate: Resource, device: Resource, kind: ProvisionKind) async throws -> ProvisionPlan {
        let existing = try await api.bundle(identifier: identifier)
        if let existing {
            for profile in try await api.profiles(bundleID: existing.id) {
                guard profile.attributes.profileType == kind.rawValue, profile.attributes.profileState == "ACTIVE" else { continue }
                let complete: Resource
                if profile.profile == nil { complete = try await api.profile(id: profile.id) } else { complete = profile }
                if let data = complete.profile, validatedProfile(complete, data: data, bundle: identifier, cert: certificate, device: device, kind: kind) != nil {
                    return ProvisionPlan(bundle: identifier, certificate: certificate, device: device, kind: kind, existingBundle: existing, reusable: complete, reusableData: data)
                }
            }
        }
        return ProvisionPlan(bundle: identifier, certificate: certificate, device: device, kind: kind, existingBundle: existing, reusable: nil, reusableData: nil)
    }

    func preview() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        plan = nil
        do {
            let id = bundle.trimmingCharacters(in: .whitespacesAndNewlines)
            guard id.count <= 155, id.range(of: "^[A-Za-z0-9-]+(\\.[A-Za-z0-9-]+)+$", options: .regularExpression) != nil else {
                throw DockError.invalid("Enter a valid explicit Bundle ID, e.g. com.example.app.")
            }
            guard let localCert, let device = devices.first(where: { $0.id == selectedDevice }) else {
                throw DockError.invalid("Import a P12, refresh resources, and select a device.")
            }
            let api = try api()
            let cert = try findCertificate(try await api.certificates(), local: localCert)
            let kind = try ProvisionKind.from(certificate: cert)
            plan = try await lookup(api: api, identifier: id, certificate: cert, device: device, kind: kind)
            report("Preview ready. No Apple resources changed.")
        } catch { report(error.localizedDescription) }
    }

    func apply() async {
        guard !busy, let approved = plan else { return }
        busy = true
        defer { busy = false; plan = nil }
        do {
            guard bundle.trimmingCharacters(in: .whitespacesAndNewlines) == approved.bundle,
                  selectedDevice == approved.device.id,
                  let localCert, localCert.data == approved.certificate.certificate else {
                throw DockError.invalid("Inputs changed. Preview again.")
            }
            let api = try api()
            let cert = try findCertificate(try await api.certificates(), local: localCert)
            let registered = try await api.devices()
            guard let device = registered.first(where: { $0.id == approved.device.id && $0.attributes.status == "ENABLED" && $0.attributes.udid == approved.device.attributes.udid }) else {
                throw DockError.invalid("Device no longer available.")
            }
            let current = try await lookup(api: api, identifier: approved.bundle, certificate: cert, device: device, kind: approved.kind)
            // An approval to reuse must never silently become approval to create.
            if approved.reusable != nil && current.reusable == nil {
                throw DockError.invalid("The reusable profile changed. Preview again.")
            }
            if approved.existingBundle != nil && current.existingBundle == nil {
                throw DockError.invalid("The Bundle ID changed. Preview again.")
            }
            let resource: Resource
            let data: Data
            if let reusable = current.reusable, let bytes = current.reusableData {
                resource = reusable
                data = bytes
            } else {
                let bundle: Resource
                if let existing = current.existingBundle { bundle = existing }
                else { bundle = try await api.createBundle(identifier: approved.bundle) }
                guard bundle.attributes.identifier == approved.bundle else { throw DockError.invalid("Apple returned an unexpected Bundle ID.") }
                let created = try await api.createProfile(bundle: bundle, certificate: cert, device: device, kind: approved.kind)
                resource = try await api.profile(id: created.id)
                guard let bytes = resource.profile else { throw DockError.invalid("Apple did not return profile data. Refresh before retrying.") }
                data = bytes
            }
            guard let metadata = validatedProfile(resource, data: data, bundle: approved.bundle, cert: cert, device: device, kind: approved.kind) else {
                throw DockError.invalid("Returned profile did not pass certificate/device/expiry checks. Do not use it.")
            }
            try Vault.save(data, name: "lastProfile")
            resultData = data
            result = metadata
            report("Validated profile ready to export.")
        } catch {
            report(error.localizedDescription + " · If creation was attempted, preview again before retrying.")
        }
    }

    func clearLastProfile() {
        do {
            try Vault.remove("lastProfile")
            result = nil
            resultData = nil
            report("Local cached profile removed. Apple resources were not changed.")
        } catch { report(error.localizedDescription) }
    }
}
