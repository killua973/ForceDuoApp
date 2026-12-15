import SwiftUI
import UniformTypeIdentifiers

@main
struct ForceLandscapeApp: App {
    @State private var catalog = LandscapeCatalog()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(catalog)
                .task { await catalog.reload() }
        }
    }
}

struct RootView: View {
    @Environment(LandscapeCatalog.self) private var catalog
    @State private var filter: AppFilter? = .all
    @State private var column: NavigationSplitViewColumn = .detail
    @State private var visibility: NavigationSplitViewVisibility = .automatic
    @State private var showSettings = false

    var body: some View {
        NavigationSplitView(columnVisibility: $visibility, preferredCompactColumn: $column) {
            Sidebar(filter: $filter, showSettings: $showSettings)
                .navigationSplitViewColumnWidth(min: 280, ideal: 320, max: 380)
        } detail: {
            NavigationStack {
                AppListView(filter: filter ?? .all, filterBinding: $filter)
            }
        }
        .navigationSplitViewStyle(.balanced)
        .sheet(isPresented: $showSettings) { SettingsView() }
        .alert("Error", isPresented: Binding(get: { catalog.errorMessage != nil }, set: { if !$0 { catalog.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(catalog.errorMessage ?? "")
        }
        .sheet(isPresented: Binding(get: { catalog.resultMessage != nil }, set: { if !$0 { catalog.resultMessage = nil } })) {
            ResultSheet(message: catalog.resultMessage ?? "")
        }
    }
}

// MARK: - Sidebar

struct Sidebar: View {
    @Environment(LandscapeCatalog.self) private var catalog
    @Binding var filter: AppFilter?
    @Binding var showSettings: Bool

    var body: some View {
        List(selection: $filter) {
            Section {
                HeaderCard()
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
            Section("Filters") {
                ForEach(AppFilter.allCases) { item in
                    NavigationLink(value: item) {
                        Label(item.title, systemImage: item.symbol)
                            .badge(catalog.count(item))
                    }
                }
            }
            Section("Device") {
                LabeledContent("Model", value: FDEngine.deviceModel())
                LabeledContent("iOS", value: UIDevice.current.systemVersion)
                Button { showSettings = true } label: {
                    Label("Signing certificate", systemImage: "key.fill")
                        .badge(FDSigner.hasCertificate ? 1 : 0)
                }
                NavigationLink("Report for the developer") { LogView() }
            }
            Section("Credits") {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: "hotd0g").font(.subheadline.monospaced().weight(.semibold))
                    Text("Sandbox escape for iOS 15.0 – 27.3 by Simon Münch (lostfnm), licensed under GPL-3.0.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: "worse_query").font(.subheadline.monospaced().weight(.semibold))
                    Text("Sandbox extension PoC by Taj C (forcequit), licensed under GPL-3.0.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: "NeoSpring").font(.subheadline.monospaced().weight(.semibold))
                    Text(verbatim: "WebKit respring technique by neonmodder123, skadz108 and rooootdev; page from GestaltX / Ketamine (GPL-3.0).")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("ForceLandscape")
    }
}

struct HeaderCard: View {
    @Environment(LandscapeCatalog.self) private var catalog

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "ipad.landscape")
                    .font(.title2)
                    .foregroundStyle(.tint)
                VStack(alignment: .leading) {
                    Text("Landscape for portrait-only iPad apps").font(.headline)
                    Text("Adds landscape orientations to an app's Info.plist on iPad").font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 8) {
                StatPill(value: catalog.count(.needsResign), title: "Needs re-sign", tint: .orange)
                StatPill(value: catalog.count(.patched), title: "Patched", tint: .green)
                StatPill(value: catalog.count(.original), title: "Original", tint: .secondary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
        .padding(.vertical, 6)
    }
}

struct StatPill: View {
    let value: Int, title: LocalizedStringKey, tint: Color
    var body: some View {
        VStack(spacing: 2) {
            Text("\(value)").font(.title3.bold().monospacedDigit()).foregroundStyle(tint)
            Text(title).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .glassEffect(.regular.tint(tint.opacity(0.12)), in: .rect(cornerRadius: 14))
    }
}

// MARK: - App list

struct AppListView: View {
    @Environment(LandscapeCatalog.self) private var catalog
    @Environment(\.horizontalSizeClass) private var sizeClass
    let filter: AppFilter
    @Binding var filterBinding: AppFilter?
    @State private var search = ""
    @State private var confirm = false

    var body: some View {
        let items = catalog.apps(for: filter, search: search)
        List {
            if sizeClass == .compact {
                Section {
                    Picker("Filters", selection: Binding(get: { filter }, set: { filterBinding = $0 })) {
                        ForEach(AppFilter.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
            }
            if catalog.loading && catalog.apps.isEmpty {
                HStack { Spacer(); ProgressView("Reading the app list…"); Spacer() }
                    .listRowBackground(Color.clear)
            } else if items.isEmpty {
                ContentUnavailableView(search.isEmpty ? LocalizedStringKey("No apps") : LocalizedStringKey("No results"),
                                       systemImage: filter.symbol,
                                       description: Text(catalog.apps.isEmpty ? LocalizedStringKey("The app list could not be read yet.") : LocalizedStringKey("Try another filter.")))
                    .listRowBackground(Color.clear)
            } else {
                Section {
                    ForEach(items) { app in
                        AppRow(app: app)
                    }
                } footer: {
                    Text("Turn an app on to enable landscape on iPad. Editing Info.plist invalidates the app's signature: it will not launch until re-signed (use the Re-sign button or Settings). Turn a patched app off to restore its original Info.plist.")
                }
            }
        }
        .contentMargins(.bottom, 96, for: .scrollContent)
        .navigationTitle(filter.title)
        .searchable(text: $search, prompt: Text("Search apps or bundle IDs"))
        .refreshable { await catalog.reload() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Select all unpatched apps", systemImage: "checklist") { catalog.selectAllNeedsResign() }
                    Button("Deselect all", systemImage: "xmark.circle") { catalog.deselectAll() }
                    Divider()
                    Button("Reload", systemImage: "arrow.clockwise") { Task { await catalog.reload() } }
                } label: {
                    Image(systemName: "ellipsis")
                }
            }
        }
        .safeAreaInset(edge: .bottom) { GlassDock(confirm: $confirm) }
        .confirmationDialog("Apply the changes?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Apply \(catalog.pendingChanges.count) changes") { Task { await catalog.apply() } }
        } message: {
            Text("The original Info.plist of each app is backed up inside ForceLandscape first. Patching changes the app's signature; re-sign afterwards.")
        }
        .sensoryFeedback(.success, trigger: catalog.patched)
    }
}

struct AppRow: View {
    @Environment(LandscapeCatalog.self) private var catalog
    let app: InstalledApp

    var body: some View {
        let state = catalog.state(of: app)
        HStack(spacing: 12) {
            AppIcon(id: app.id, name: app.name)
            VStack(alignment: .leading, spacing: 3) {
                Text(app.name).font(.body.weight(.medium)).lineLimit(1)
                Text(app.id).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                HStack(spacing: 6) {
                    Tag(text: Text(state.label), tint: state.tint)
                    if state == .needsResign { Tag(text: Text(verbatim: "signature invalid"), tint: .red) }
                    if !app.storeSigned { Tag(text: Text("Sideload"), tint: .purple) }
                }
            }
            Spacer(minLength: 8)
            if state == .needsResign {
                Button {
                    Task { await catalog.resign(app) }
                } label: {
                    if catalog.resigning { ProgressView() } else { Label("Re-sign", systemImage: "signature") }
                }
                .buttonStyle(.glass)
                .controlSize(.small)
                .disabled(catalog.resigning || !FDSigner.hasCertificate)
                .help(FDSigner.hasCertificate ? Text("Re-sign with the stored certificate") : Text("Add a certificate in Settings first"))
            }
            Toggle("", isOn: catalog.binding(for: app))
                .labelsHidden()
        }
        .padding(.vertical, 2)
        .contentShape(.rect)
        .onTapGesture { catalog.binding(for: app).wrappedValue.toggle() }
    }
}

struct Tag: View {
    let text: Text, tint: Color
    var body: some View {
        text
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .foregroundStyle(tint)
            .background(tint.opacity(0.14), in: .capsule)
    }
}

struct AppIcon: View {
    @Environment(LandscapeCatalog.self) private var catalog
    let id: String, name: String
    var body: some View {
        Group {
            if let image = catalog.icons[id] {
                Image(uiImage: image).resizable()
            } else {
                ZStack {
                    LinearGradient(colors: [.blue, .purple], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Text(String(name.prefix(1)).uppercased()).font(.title3.bold()).foregroundStyle(.white)
                }
            }
        }
        .frame(width: 44, height: 44)
        .clipShape(.rect(cornerRadius: 10, style: .continuous))
    }
}

// MARK: - Liquid Glass dock

struct GlassDock: View {
    @Environment(LandscapeCatalog.self) private var catalog
    @Binding var confirm: Bool
    @State private var showSettings = false

    var body: some View {
        let pending = catalog.pendingChanges
        HStack(spacing: 10) {
            DockButton(icon: "bolt.fill", tint: .green, disabled: pending.isEmpty || catalog.applying || catalog.loading) {
                confirm = true
            } label: {
                Text(pending.isEmpty ? "Apply" : "Apply \(pending.count)")
            }
            DockButton(icon: "sparkles", tint: .blue, disabled: catalog.applying) {
                LiveApplySection.respring()
            } label: { Text("Respring") }
            DockButton(icon: "key.fill", tint: .orange, disabled: false) {
                showSettings = true
            } label: { Text("Certificate") }
            DockButton(icon: "arrow.clockwise", tint: .secondary, disabled: catalog.loading) {
                Task { await catalog.reload() }
            } label: { Text("Reload") }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .glassEffect(.regular.interactive(), in: .capsule)
        .padding(.horizontal, 16).padding(.bottom, 8)
        .sheet(isPresented: $showSettings) { SettingsView() }
    }
}

struct DockButton<Label: View>: View {
    let icon: String, tint: Color, disabled: Bool
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.title3).foregroundStyle(tint)
                label().font(.caption2.weight(.semibold)).foregroundStyle(.primary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
        }
        .buttonStyle(.glass)
        .disabled(disabled)
    }
}

// MARK: - Settings: signing certificate

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var p12URL: URL?
    @State private var profileURL: URL?
    @State private var message: String?
    @State private var showPicker = false
    @State private var pickProfile = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let summary = FDSigner.certificateSummary() {
                        LabeledContent("Certificate", value: summary)
                    } else {
                        Text("No certificate stored. Re-signed apps use the certificate you add here.")
                    }
                    Button(p12URL == nil ? "Choose .p12 certificate…" : "Certificate: \(p12URL?.lastPathComponent ?? "")",
                           systemImage: "doc.badge.plus") { pickProfile = false; showPicker = true }
                    Button(profileURL == nil ? "Choose .mobileprovision…" : "Profile: \(profileURL?.lastPathComponent ?? "")",
                           systemImage: "doc.badge.plus") { pickProfile = true; showPicker = true }
                    SecureField("Certificate password", text: $password)
                    Button("Save certificate", systemImage: "key.fill") { save() }
                        .disabled(p12URL == nil || profileURL == nil || password.isEmpty)
                    if FDSigner.hasCertificate {
                        Button("Remove certificate", role: .destructive) { FDSigner.clearCertificate(); message = "Certificate removed." }
                    }
                } header: {
                    Text("Re-signing")
                } footer: {
                    Text("Use a certificate and provisioning profile you are authorized to use (your own Apple Developer certificate). Re-signing produces a valid signature; it does not bypass code-signing checks. Patching an app's Info.plist always invalidates its signature until it is re-signed.")
                }
                if let message {
                    Section { Text(message).foregroundStyle(.secondary) }
                }
            }
            .navigationTitle("Settings")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .fileImporter(isPresented: $showPicker, allowedContentTypes: pickProfile ? [.data] : [.pkcs12]) { result in
                if case .success(let url) = result {
                    if url.startAccessingSecurityScopedResource() {
                        defer { url.stopAccessingSecurityScopedResource() }
                        if pickProfile { profileURL = url } else { p12URL = url }
                    }
                }
            }
        }
    }

    private func save() {
        guard let p12URL, let profileURL else { return }
        let p12 = try? Data(contentsOf: p12URL)
        let profile = try? Data(contentsOf: profileURL)
        do {
            if try FDSigner.storeCertificateData(p12 ?? Data(), password: password, profileData: profile ?? Data()) {
                message = "Certificate stored in the keychain."
                password = ""
            } else {
                message = "Could not store the certificate."
            }
        } catch {
            message = error.localizedDescription
        }
    }
}

// MARK: - Result sheet / respring

struct ResultSheet: View {
    let message: String
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Label("Done", systemImage: "checkmark.seal.fill")
                        .font(.title2.bold()).foregroundStyle(.green)
                    Text(message).textSelection(.enabled)
                    Button { LiveApplySection.respring() } label: {
                        Label("Respring", systemImage: "sparkles").font(.headline).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            }
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Close") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

struct LiveApplySection {
    static func respring() {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
            ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        guard var host = scene?.windows.first(where: \.isKeyWindow)?.rootViewController ?? scene?.windows.first?.rootViewController else { return }
        while let presented = host.presentedViewController { host = presented }
        respring_present(host)
    }
}

struct LogView: View {
    @Environment(LandscapeCatalog.self) private var catalog
    private var report: String {
        "ForceLandscape \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") · iOS \(UIDevice.current.systemVersion) · \(FDEngine.deviceModel())\n" + catalog.engineLog
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("If something does not work, send this text to the developer. It contains short codes only, no personal data.")
                    .font(.footnote).foregroundStyle(.secondary)
                Text(catalog.engineLog.isEmpty ? String(localized: "No log yet.") : report)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .navigationTitle("Report")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { ShareLink(item: report) }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = report }
            }
        }
    }
}
