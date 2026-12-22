import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Firmware update: list GitHub releases, download and check the .bin, wait for the box's own WiFi, upload.
/// The file is kept until it is installed, so joining the WiFi or trying again needs no second download.
@MainActor
@Observable
final class FirmwareModel {
    enum Stage: Equatable {
        case idle, downloading, waiting, uploading, restarting, done, failed
    }

    struct File {
        var name: String
        var data: Data
    }

    var releases: [FirmwareService.Release] = []
    var loading = false
    var offline = false
    var stage: Stage = .idle
    var progress: Double = 0
    var message = ""
    var pendingInstall: File?
    /// Chosen for install and not on the box yet.
    private(set) var file: File?
    @ObservationIgnored private var task: Task<Void, Never>?

    var cancellable: Bool { stage == .downloading || stage == .waiting || stage == .uploading }
    var busy: Bool { cancellable || stage == .restarting }

    func load() {
        loading = true
        offline = false
        Task {
            do {
                releases = try await FirmwareService.fetchReleases()
            } catch {
                offline = true
            }
            loading = false
        }
    }

    func download(_ release: FirmwareService.Release) {
        stage = .downloading
        progress = 0
        message = "Downloading \(release.tag)…"
        task = Task {
            do {
                let data = try await FirmwareService.download(release) { p in
                    Task { @MainActor in self.progress = p }
                }
                stage = .idle
                message = "\(release.tag) is downloaded and checked."
                let file = File(name: release.tag, data: data)
                self.file = file
                pendingInstall = file
            } catch is CancellationError {
                stage = .idle
                message = "Stopped"
            } catch {
                stage = .failed
                message = error.localizedDescription
            }
        }
    }

    func useFile(_ url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            try FirmwareService.validate(data)
            let file = File(name: url.lastPathComponent, data: data)
            self.file = file
            pendingInstall = file
        } catch {
            stage = .failed
            message = error.localizedDescription
        }
    }

    func install(_ file: File, store: BoxStore) {
        self.file = file
        stage = .waiting
        progress = 0
        message = "Looking for the box WiFi…"
        task = Task {
            do {
                try await waitForBox(store)
                stage = .uploading
                message = "Installing \(file.name)… Keep the app open."
                UIApplication.shared.isIdleTimerDisabled = true
                defer { UIApplication.shared.isIdleTimerDisabled = false }
                try await FirmwareService.upload(file.data) { p in
                    Task { @MainActor in self.progress = p }
                }
                self.file = nil
                stage = .restarting
                message = "Installed. The box is restarting…"
                let back = await boxIsBack(store)
                stage = .done
                message = back ? "Done. The box restarted with \(store.hub.firmware ?? file.name)."
                    : "Installed. Bring the iPhone near the box to connect again."
            } catch {
                if error is CancellationError || Task.isCancelled {
                    stage = .idle
                    message = "Stopped"
                } else {
                    stage = .failed
                    message = Self.text(for: error)
                }
            }
        }
    }

    /// Returns once the right box answers on its own WiFi from its main menu. The iPhone may have to
    /// join that WiFi first, so this keeps looking while the steps are on screen.
    private func waitForBox(_ store: BoxStore) async throws {
        let deadline = Date().addingTimeInterval(300)
        var askedForMenu: Date?
        while Date() < deadline {
            try Task.checkCancellation()
            let answer = store.isDemo ? nil : await BoxWiFiProbe.ask()
            try Task.checkCancellation()
            switch BoxWiFiProbe.nextStep(answer, expected: store.hub.label) {
            case .upload:
                return
            case .joinWiFi:
                message = "Waiting for this iPhone to join GEOPIX-\(store.label(of: 0))…"
            case .wrongBox(let label):
                message = "This iPhone is on GEOPIX-\(label). Join GEOPIX-\(store.label(of: 0)) instead."
            case .leaveMode:
                // The box only accepts an update from its main menu.
                if let askedForMenu, Date().timeIntervalSince(askedForMenu) > 10 {
                    throw FirmwareService.Failure.box("Go back to the main menu on the box, then try again")
                }
                message = "Going back to the main menu on the box…"
                if askedForMenu == nil {
                    askedForMenu = Date()
                    store.open(launch: -1, box: 0)
                }
            }
            try await Task.sleep(for: .seconds(1))
        }
        throw FirmwareService.Failure.box("The box WiFi was not found. Turn it on, join it, then try again")
    }

    /// The box restarts about 1.5 s after the upload and links again over Bluetooth by itself.
    private func boxIsBack(_ store: BoxStore) async -> Bool {
        let deadline = Date().addingTimeInterval(60)
        var dropped = false
        while Date() < deadline, !Task.isCancelled {
            if !store.isLive { dropped = true } else if dropped { return true }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return false
    }

    private static func text(for error: Error) -> String {
        guard error is URLError else { return error.localizedDescription }
        return "The box WiFi was lost during the update. If the version above does not change, install again."
    }

    func cancel() { task?.cancel() }
}

struct UpdateSections: View {
    @Environment(BoxStore.self) private var store
    @State private var model = FirmwareModel()
    @State private var confirmDownload: FirmwareService.Release?
    @State private var pickingFile = false

    var body: some View {
        let installed = store.hub.firmware ?? "--"

        Section("Firmware") {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Installed on this box")
                    Spacer()
                    Text(installed).font(.body.weight(.semibold)).monospacedDigit()
                }
                if model.stage == .downloading || model.stage == .uploading || model.stage == .restarting || model.stage == .done {
                    ProgressView(value: model.progress)
                        .tint(model.stage == .done ? .green : .blue)
                        .animation(.snappy, value: model.progress)
                }
                if !model.message.isEmpty {
                    Text(model.message)
                        .font(.footnote)
                        .foregroundStyle(model.stage == .failed ? Color.red : Color.secondary)
                }
                if model.stage == .waiting {
                    JoinBoxWiFiSteps(network: "GEOPIX-\(store.label(of: 0))")
                }
                if model.stage == .failed || model.stage == .idle, let file = model.file {
                    Button("Install \(file.name)") { model.install(file, store: store) }
                        .secondaryActionStyle()
                }
                if model.cancellable {
                    Button("✕ Stop", role: .destructive) { model.cancel() }
                        .buttonStyle(.borderless)
                }
            }
            .padding(.vertical, 4)
            .onAppear {
                if model.releases.isEmpty && !model.loading { model.load() }
                // `-demoUpdate`: the WiFi steps, for screenshots and UI tests.
                if store.isDemo, model.file == nil, ProcessInfo.processInfo.arguments.contains("-demoUpdate") {
                    model.install(.init(name: "v9.9", data: Data()), store: store)
                }
            }
                .alert("Download \(confirmDownload?.tag ?? "") from GitHub?",
                   isPresented: Binding(get: { confirmDownload != nil }, set: { if !$0 { confirmDownload = nil } })) {
                Button("Cancel", role: .cancel) {}
                Button("Download") { [release = confirmDownload] in if let release { model.download(release) } }
            }
                .alert("\(model.pendingInstall?.name ?? "") is ready. Install it on box \(store.label(of: 0)) now? It goes over the box's own WiFi, and the box restarts when done.",
                   isPresented: Binding(get: { model.pendingInstall != nil }, set: { if !$0 { model.pendingInstall = nil } })) {
                Button("Cancel", role: .cancel) {}
                Button("Install") { [file = model.pendingInstall] in if let file { model.install(file, store: store) } }
            }
                .fileImporter(isPresented: $pickingFile, allowedContentTypes: [UTType(filenameExtension: "bin") ?? .data, .data]) { result in
                if case .success(let url) = result { model.useFile(url) }
            }
        }

        Section {
            if model.loading && model.releases.isEmpty {
                HStack(spacing: 8) { ProgressView(); Text("Checking GitHub…").foregroundStyle(.secondary) }
            }
            if model.offline {
                Text("Could not reach GitHub. Turn on mobile data, or choose a .bin file.")
                    .font(.footnote).foregroundStyle(.orange)
            }
            ForEach(model.releases) { release in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(release.tag).font(.body.weight(.semibold))
                        Text((release.date?.formatted(date: .abbreviated, time: .omitted) ?? "")
                             + (release.hasFirmware ? "" : " · no firmware file"))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if release.tag == installed {
                        Chip(text: "Installed", tone: .green)
                    } else if release.hasFirmware {
                        Button("Install") { confirmDownload = release }
                            .secondaryActionStyle()
                            .disabled(model.busy)
                    }
                }
            }
            Button {
                pickingFile = true
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Choose a .bin file…")
                    Text("From Files, after saving it from GitHub").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .disabled(model.busy)
        } header: {
            Text("Install")
        }

        Section {
            Button {
                model.load()
            } label: {
                Label("Check GitHub again", systemImage: "arrow.clockwise")
                    .symbolEffect(.bounce, value: model.loading)
            }
            .disabled(model.loading)
        }
    }
}

/// How to put the iPhone on the box's own WiFi. The QR code on the box joins it without typing.
private struct JoinBoxWiFiSteps: View {
    let network: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            step(1, "On the box open CONNECT › Phone Link and turn the WiFi on.")
            step(2, "Scan the WiFi QR code on the box with the iPhone Camera and join \(network).")
            step(3, "Come back here. The update starts by itself.")
            Text("Joined but nothing happens? Allow Local Network for Geopix.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            OpenSettingsButton(title: "Open Geopix settings")
                .buttonStyle(.borderless)
                .font(.footnote)
        }
        .padding(.vertical, 4)
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(n).").font(.subheadline.weight(.bold)).monospacedDigit()
            Text(text).font(.subheadline).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
