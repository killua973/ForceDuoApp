import SwiftUI
import Observation

struct InstalledApp: Identifiable, Hashable {
    let id: String
    let name: String
    let signer: String
    let storeSigned: Bool
    let container: String
    let bundleName: String

    init(_ r: FDAppRecord) {
        id = r.bundleID
        name = r.name
        signer = r.signer
        storeSigned = r.storeSigned
        container = r.containerUUID
        bundleName = r.bundleName
    }
}

enum AppFilter: String, CaseIterable, Identifiable {
    case all = "All", needsResign = "Needs re-sign", patched = "Patched", original = "Original"
    var title: LocalizedStringKey { LocalizedStringKey(rawValue) }
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .all: "square.grid.2x2"
        case .needsResign: "exclamationmark.triangle.fill"
        case .patched: "bolt.fill"
        case .original: "checkmark.seal"
        }
    }
}

enum PatchState {
    case original        // untouched Info.plist
    case patched         // landscape keys written, signature still valid
    case needsResign     // landscape keys written, signature invalid: app will not launch until re-signed

    var label: LocalizedStringKey {
        switch self {
        case .original: "Original"
        case .patched: "Patched"
        case .needsResign: "Needs re-sign"
        }
    }
    var tint: Color {
        switch self {
        case .original: .secondary
        case .patched: .green
        case .needsResign: .orange
        }
    }
}

/// ForceLandscape's bookkeeping: which bundle IDs are patched right now. Kept in
/// UserDefaults and mirrored in the keychain so it survives reinstalling the app.
private struct SavedState: Codable {
    var patched: [String]
}

private enum StateStore {
    private static let service = "ForceLandscape.state"
    private static let account = "v1"

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    private static func keychainLoad() -> SavedState? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(SavedState.self, from: data)
    }

    private static func keychainSave(_ data: Data) {
        let attributes: [String: Any] = [kSecValueData as String: data,
                                         kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]
        if SecItemUpdate(query as CFDictionary, attributes as CFDictionary) == errSecItemNotFound {
            SecItemAdd(query.merging(attributes) { $1 } as CFDictionary, nil)
        }
    }

    static func load() -> SavedState {
        var state = SavedState(patched: [])
        var hadDefaults = false
        if let data = UserDefaults.standard.data(forKey: "state.v1"), let saved = try? JSONDecoder().decode(SavedState.self, from: data) {
            state = saved
            hadDefaults = true
        }
        if let kept = keychainLoad(), !hadDefaults { state = kept }
        return state
    }

    static func save(_ state: SavedState) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        UserDefaults.standard.set(data, forKey: "state.v1")
        keychainSave(data)
    }
}

@MainActor
@Observable
final class LandscapeCatalog {
    var apps: [InstalledApp] = []
    var loading = false
    var applying = false
    var resigning = false
    var errorMessage: String?
    var resultMessage: String?
    var engineLog = ""
    var icons: [String: UIImage] = [:]

    /// What the user wants enabled (UI toggles).
    var selection: Set<String> = []
    /// Bundle IDs whose Info.plist is currently patched, as persisted after a successful apply.
    private(set) var patched: Set<String>
    /// Patched apps whose signature no longer validates (detected after each scan).
    private(set) var needsResign: Set<String> = []

    init() {
        patched = Set(StateStore.load().patched)
        selection = patched
    }

    func state(of app: InstalledApp) -> PatchState {
        guard patched.contains(app.id) else { return .original }
        return needsResign.contains(app.id) ? .needsResign : .patched
    }

    func apps(for filter: AppFilter, search: String) -> [InstalledApp] {
        apps.filter { app in
            let passes: Bool = switch filter {
            case .all: true
            case .needsResign: state(of: app) == .needsResign
            case .patched: state(of: app) == .patched
            case .original: state(of: app) == .original
            }
            guard passes else { return false }
            guard !search.isEmpty else { return true }
            return app.name.localizedCaseInsensitiveContains(search) || app.id.localizedCaseInsensitiveContains(search)
        }
    }

    func count(_ filter: AppFilter) -> Int { apps(for: filter, search: "").count }

    var pendingChanges: [InstalledApp: Bool] {
        var changes: [InstalledApp: Bool] = [:]
        for app in apps {
            let wanted = selection.contains(app.id)
            if wanted != patched.contains(app.id) { changes[app] = wanted }
        }
        return changes
    }

    func binding(for app: InstalledApp) -> Binding<Bool> {
        Binding(
            get: { self.selection.contains(app.id) },
            set: { on in
                if on { self.selection.insert(app.id) } else { self.selection.remove(app.id) }
            })
    }

    func selectAllNeedsResign() {
        for app in apps where state(of: app) == .needsResign || state(of: app) == .original { selection.insert(app.id) }
    }

    func deselectAll() { selection.removeAll() }

    func reload() async {
        loading = true
        errorMessage = nil
        defer { loading = false }
        let result: Result<[InstalledApp], Error> = await Task.detached {
            do {
                let records = try FDEngine.shared.loadApps() ?? []
                return .success(records
                    .filter { !($0.signer.isEmpty && $0.bundleID.hasPrefix("com.apple.")) }
                    .map(InstalledApp.init))
            } catch {
                return .failure(error)
            }
        }.value
        engineLog = FDEngine.shared.lastLog
        switch result {
        case .success(let list):
            apps = list
            reconcile()
            await detectNeedsResign()
            await loadIcons()
        case .failure(let error):
            errorMessage = error.localizedDescription
        }
    }

    /// Keep the bookkeeping in line with what is installed now.
    private func reconcile() {
        let byID = Set(apps.map(\.id))
        patched = patched.filter { byID.contains($0) }
        selection = selection.filter { byID.contains($0) }
        persist()
    }

    /// A patched app whose main binary fails signature validation needs a re-sign before launch.
    private func detectNeedsResign() async {
        let candidates = apps.filter { patched.contains($0.id) }
        let found: [String] = await Task.detached {
            var needs: [String] = []
            for app in candidates {
                let record = FDAppRecord()
                record.bundleID = app.id
                record.containerUUID = app.container
                record.bundleName = app.bundleName
                let path = FDPatch.shared.appPath(for: record)
                if FDSigner.needsResign(atAppPath: path) { needs.append(app.id) }
            }
            return needs
        }.value
        needsResign = Set(found)
    }

    func apply() async {
        let changes = pendingChanges
        guard !changes.isEmpty else { return }
        applying = true
        defer { applying = false }
        var lines: [String] = []
        var failed: Error?
        for (app, wanted) in changes {
            let record = FDAppRecord()
            record.bundleID = app.id
            record.name = app.name
            record.containerUUID = app.container
            record.bundleName = app.bundleName
            do {
                let summary: String? = try FDPatch.shared.setLandscapePatched(wanted, for: record)
                if let summary {
                    lines.append(summary)
                    if wanted { patched.insert(app.id) } else { patched.remove(app.id) }
                }
            } catch {
                failed = error
            }
        }
        persist()
        await reload()
        if let failed {
            errorMessage = failed.localizedDescription
        } else {
            let resignedNeeded = apps.filter { patched.contains($0.id) && needsResign.contains($0.id) }
            resultMessage = lines.joined(separator: "\n") + "\n\n"
                + (resignedNeeded.isEmpty
                    ? String(localized: "Done. Respring or relaunch the apps to pick up the change.")
                    : String(localized: "\(resignedNeeded.count) app(s) changed the signature and will not launch until re-signed. Use Re-sign in the list or Settings."))
        }
    }

    /// Re-sign one patched app with the certificate stored in Settings.
    func resign(_ app: InstalledApp) async {
        resigning = true
        defer { resigning = false }
        let record = FDAppRecord()
        record.bundleID = app.id
        record.containerUUID = app.container
        record.bundleName = app.bundleName
        let path = FDPatch.shared.appPath(for: record)
        let result: Result<String, Error> = await Task.detached {
            do { return .success(try FDSigner.shared.resignApp(atPath: path)) } catch { return .failure(error) }
        }.value
        switch result {
        case .success(let text):
            resultMessage = text
            await reload()
        case .failure(let error):
            errorMessage = error.localizedDescription
        }
    }

    private func persist() {
        StateStore.save(SavedState(patched: patched.sorted()))
    }
}
