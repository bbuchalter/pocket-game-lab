import SwiftUI
import UniformTypeIdentifiers
import WebKit
import UIKit

@main
@MainActor
struct GameBoxApp: App {
    @StateObject private var library = GameLibrary()

    var body: some Scene {
        WindowGroup {
            LibraryView(library: library)
                .onOpenURL { url in
                    // Document imports only. No custom external URL scheme,
                    // no file URL returned to the executing web page.
                    guard url.isFileURL else { return }
                    library.importURL(url)
                }
        }
    }
}

@MainActor
struct LibraryView: View {
    @ObservedObject var library: GameLibrary
    @State private var importing = false
    @State private var playing: GameProject?
    @State private var confirmingDelete: GameProject?
    @State private var showingAbout = false

    var body: some View {
        NavigationStack {
            Group {
                if library.projects.isEmpty {
                    ContentUnavailableView {
                        Label("No games yet", systemImage: "gamecontroller")
                    } description: {
                        Text("Import a self-contained HTML file or a project folder with index.html.")
                    } actions: {
                        Button("Import a game") { importing = true }
                            .buttonStyle(.borderedProminent)
                            .disabled(library.busy)
                    }
                } else {
                    List {
                        Section {
                            ForEach(library.projects) { project in
                                Button {
                                    playing = project
                                } label: {
                                    HStack(spacing: 13) {
                                        Image(systemName: icon(for: project))
                                            .font(.title2)
                                            .foregroundStyle(Color.accentColor)
                                            .frame(width: 34, height: 38)
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(project.title).font(.headline).foregroundStyle(.primary)
                                            Text("Imported \(project.imported.formatted(date: .abbreviated, time: .omitted))")
                                                .font(.caption).foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Image(systemName: "play.fill")
                                            .font(.subheadline).foregroundStyle(.secondary)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .swipeActions {
                                    Button(role: .destructive) {
                                        confirmingDelete = project
                                    } label: { Label("Delete", systemImage: "trash") }
                                }
                            }
                        } header: { Text("Your games") }
                    }
                }
            }
            .navigationTitle("Pocket Game Lab")
            .safeAreaInset(edge: .bottom) {
                HStack(alignment: .top, spacing: 9) {
                    Image(systemName: "exclamationmark.shield")
                        .foregroundStyle(.orange)
                    Text("Prototype · Parent validation required before unrestricted use.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(14)
                .background(.regularMaterial)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button("Install bundled demo", systemImage: "gamecontroller") { library.installDemo() }
                        Button("Install parent network diagnostic", systemImage: "checklist") { library.installDiagnostic() }
                        Button("Install extended security diagnostic", systemImage: "shield.lefthalf.filled") { library.installSecurityDiagnostic() }
                        Divider()
                        Button("About this prototype", systemImage: "info.circle") { showingAbout = true }
                    } label: {
                        Label("Tools", systemImage: "ellipsis.circle")
                    }
                    .disabled(library.busy)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        importing = true
                    } label: {
                        Label("Import", systemImage: "plus")
                    }
                    .disabled(library.busy)
                }
            }
            .overlay {
                if library.busy {
                    ProgressView("Copying project…")
                        .padding(22)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                }
            }
            .fileImporter(isPresented: $importing,
                          allowedContentTypes: [.html, .folder],
                          allowsMultipleSelection: false) { result in
                do {
                    if let url = try result.get().first { library.importURL(url) }
                } catch { library.message = error.localizedDescription }
            }
            .fullScreenCover(item: $playing) { project in
                if let root = library.root(for: project) {
                    PlayerView(project: project, root: root)
                } else {
                    ContentUnavailableView("Game unavailable", systemImage: "exclamationmark.triangle")
                }
            }
            .alert("Pocket Game Lab", isPresented: Binding(get: { library.message != nil }, set: { if !$0 { library.message = nil } })) {
                Button("OK", role: .cancel) { library.message = nil }
            } message: { Text(library.message ?? "") }
            .confirmationDialog("Delete this game and its saved data?",
                                isPresented: Binding(get: { confirmingDelete != nil }, set: { if !$0 { confirmingDelete = nil } }),
                                titleVisibility: .visible, presenting: confirmingDelete) { project in
                Button("Delete \(project.title)", role: .destructive) { library.delete(project); confirmingDelete = nil }
                Button("Cancel", role: .cancel) { confirmingDelete = nil }
            }
            .sheet(isPresented: $showingAbout) {
                NavigationStack {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 15) {
                            Text("Pocket Game Lab 0.1").font(.title.bold())
                            Text("A copied, local HTML game runtime for testing. It is not yet an audited sandbox or a replacement for Screen Time.")
                            Text("Local resources are served through a per-game scheme. App-Bound Domains, content rules, CSP, a denying loopback proxy and navigation delegates are configured before launch.")
                            Text("There is no network switch or address bar. The diagnostics must be run on an online device, after Safari's limit is reached. Monitor actual egress on a controlled network.")
                            Text("Importing from an iCloud or third-party Files provider may use that provider's network connection before game execution. Pocket Game Lab copies the selected files and does not fetch assets.")
                                .foregroundStyle(.secondary)
                        }
                        .padding()
                    }
                    .navigationTitle("About")
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showingAbout = false } } }
                }
            }
        }
    }

    private func icon(for project: GameProject) -> String {
        project.title.contains("Diagnostic") ? "shield.checkered" : "gamecontroller"
    }
}

@MainActor
struct PlayerView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var showNearby = false
    @StateObject private var session: GameSession
    @State private var showConsole = false
    @State private var controlsHidden = false

    init(project: GameProject, root: URL) {
        _session = StateObject(wrappedValue: GameSession(project: project, root: root))
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            VStack(spacing: 0) {
                if !controlsHidden || session.failure != nil {
                    HStack(spacing: 12) {
                        Button { dismiss() } label: {
                            Label("Library", systemImage: "chevron.down")
                                .labelStyle(.iconOnly)
                                .frame(minWidth: 44, minHeight: 44)
                        }
                        .accessibilityLabel("Return to game library")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(session.project.title).font(.headline).lineLimit(1)
                            Text(session.status).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Button { session.reload() } label: { Image(systemName: "arrow.clockwise").frame(minWidth: 36, minHeight: 44) }
                            .accessibilityLabel("Reload game")
                            .disabled(!session.ready)
                        Button { showNearby = true } label: {
                            Label("Nearby play", systemImage: "person.2").labelStyle(.iconOnly)
                        }
                        .disabled(!session.ready)
                        Button { showConsole = true } label: { Image(systemName: "terminal").frame(minWidth: 36, minHeight: 44) }
                            .accessibilityLabel("JavaScript console")
                        Button { controlsHidden = true } label: { Image(systemName: "arrow.up.left.and.arrow.down.right").frame(minWidth: 36, minHeight: 44) }
                            .accessibilityLabel("Hide controls")
                            .disabled(session.webView == nil)
                    }
                    .padding(.horizontal, 6)
                    .background(.bar)
                    Divider()
                }
                if let failure = session.failure {
                    ContentUnavailableView {
                        Label("Game not running", systemImage: "exclamationmark.shield")
                    } description: {
                        Text(failure)
                    } actions: {
                        Button("Return to library") { dismiss() }.buttonStyle(.borderedProminent)
                        Button("View console") { showConsole = true }
                    }
                } else if let view = session.webView {
                    WebViewHost(webView: view)
                        .id(ObjectIdentifier(view))
                        .ignoresSafeArea(edges: controlsHidden ? .all : .bottom)
                } else {
                    Spacer()
                    ProgressView(session.status)
                    Spacer()
                }
            }
            if controlsHidden && session.failure == nil {
                Button {
                    controlsHidden = false
                } label: {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                        .padding(12)
                        .background(.regularMaterial, in: Circle())
                }
                .accessibilityLabel("Show game controls")
                .padding(10)
            }
        }
        .statusBarHidden(controlsHidden && session.failure == nil)
        .task { await session.start() }
        .onDisappear { session.stop() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { session.nearby.enterBackground() }
            if phase == .active { session.nearby.becomeActive() }
        }
        .sheet(isPresented: $showNearby) {
            NearbyPlayView(nearby: session.nearby)
        }
        .sheet(isPresented: $showConsole) {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 9) {
                        Text(session.status).font(.headline)
                        Text("Blocked navigation attempts: \(session.blockedNavigations)")
                            .font(.caption).foregroundStyle(.secondary)
                        Divider()
                        if session.logs.isEmpty {
                            Text("No console messages yet.").foregroundStyle(.secondary)
                        }
                        ForEach(Array(session.logs.enumerated()), id: \.offset) { _, line in
                            Text(line).font(.system(.caption, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                            Divider()
                        }
                    }
                    .padding()
                }
                .navigationTitle("Console")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Copy") {
                            UIPasteboard.general.string = ([session.status, "Blocked navigations: \(session.blockedNavigations)"] + session.logs).joined(separator: "\n")
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { showConsole = false } }
                }
            }
        }
    }
}

private struct WebViewHost: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}


@MainActor
private struct NearbyPlayView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var nearby: NearbyGame

    var body: some View {
        NavigationStack {
            Form {
                switch nearby.state {
                case .idle, .failed:
                    if nearby.state == .failed {
                        Text("Couldn’t connect. Check local network permission and use the same Wi-Fi network.")
                    }
                    Text("The current game can exchange messages with your paired device.")
                    Button("Host nearby game") { nearby.host() }
                    Button("Find nearby games") { nearby.browse() }
                case .hosting(let id):
                    Text("Ask your friend to select Host \(String(id.suffix(4)).uppercased()) on their phone.")
                    ProgressView("Waiting for a player…")
                    Button("Cancel hosting", role: .cancel) { nearby.stop() }
                case .browsing:
                    if nearby.hosts.isEmpty {
                        ProgressView("Looking for hosts on this Wi-Fi network…")
                    }
                    ForEach(nearby.hosts) { host in
                        Button("Host \(host.label)") { nearby.join(host) }
                    }
                    Button("Stop searching", role: .cancel) { nearby.stop() }
                case .joining:
                    ProgressView("Connecting to host…")
                    Button("Cancel joining", role: .cancel) { nearby.stop() }
                case .verifying(let number):
                    Text("Compare this number with your friend’s screen.")
                    Text(number).font(.system(.title2, design: .monospaced))
                    Button("Numbers match") { nearby.approve() }
                    Button("Cancel pairing", role: .cancel) { nearby.stop() }
                case .awaitingApproval:
                    ProgressView("Waiting for your friend to confirm…")
                    Button("Cancel pairing", role: .cancel) { nearby.stop() }
                case .connected:
                    Text("Connected. Return to the game to play.")
                    Button("Disconnect", role: .destructive) { nearby.stop() }
                }
            }
            .navigationTitle("Nearby Play")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}
