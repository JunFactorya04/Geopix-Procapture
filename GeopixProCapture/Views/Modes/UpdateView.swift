import SwiftUI
import UniformTypeIdentifiers

/// Firmware update: list GitHub releases (over cellular), download, then POST the .bin to the box.
@MainActor
@Observable
final class FirmwareModel {
    enum Stage: Equatable {
        case idle, downloading, uploading, done, failed
    }

    var releases: [FirmwareService.Release] = []
    var loading = false
    var offline = false
    var stage: Stage = .idle
    var progress: Double = 0
    var message = ""
    var pendingInstall: (name: String, data: Data)?
    @ObservationIgnored private var task: Task<Void, Never>?

    var cancellable: Bool { stage == .downloading || stage == .uploading }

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
                message = "\(release.tag) is downloaded."
                pendingInstall = (release.tag, data)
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
            pendingInstall = (url.lastPathComponent, data)
        } catch {
            stage = .failed
            message = error.localizedDescription
        }
    }

    func install(_ data: Data, store: BoxStore) {
        stage = .uploading
        progress = 0
        message = "Going back to the main menu on the box…"
        task = Task {
            do {
                // The box only accepts an update from its main menu.
                if store.hub.mode != "MENU" {
                    store.open(launch: -1, box: 0)
                    let deadline = Date().addingTimeInterval(10)
                    while store.hub.mode != "MENU" && Date() < deadline {
                        try await Task.sleep(for: .milliseconds(250))
                    }
                    guard store.hub.mode == "MENU" else {
                        throw FirmwareService.Failure.box("Go back to the main menu on the box first")
                    }
                }
                message = "Installing…"
                try await FirmwareService.upload(data) { p in
                    Task { @MainActor in self.progress = p }
                }
                stage = .done
                message = "Installed. The box is restarting; this page reconnects by itself."
            } catch is CancellationError {
                stage = .idle
                message = "Stopped"
            } catch {
                stage = .failed
                message = error.localizedDescription
            }
        }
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
                if model.stage == .downloading || model.stage == .uploading || model.stage == .done {
                    ProgressView(value: model.progress)
                        .tint(model.stage == .done ? .green : .blue)
                        .animation(.snappy, value: model.progress)
                }
                if !model.message.isEmpty {
                    Text(model.message)
                        .font(.footnote)
                        .foregroundStyle(model.stage == .failed ? Color.red : Color.secondary)
                }
                if model.cancellable {
                    Button("✕ Stop", role: .destructive) { model.cancel() }
                        .buttonStyle(.borderless)
                }
            }
            .padding(.vertical, 4)
            .onAppear { if model.releases.isEmpty && !model.loading { model.load() } }
                .alert("Download \(confirmDownload?.tag ?? "") from GitHub?",
                   isPresented: Binding(get: { confirmDownload != nil }, set: { if !$0 { confirmDownload = nil } })) {
                Button("Cancel", role: .cancel) {}
                Button("Download") { [release = confirmDownload] in if let release { model.download(release) } }
            }
                .alert("\(model.pendingInstall?.name ?? "") is ready. Install it on this box now? The box restarts when done.",
                   isPresented: Binding(get: { model.pendingInstall != nil }, set: { if !$0 { model.pendingInstall = nil } })) {
                Button("Cancel", role: .cancel) {}
                Button("Install") { [data = model.pendingInstall?.data] in if let data { model.install(data, store: store) } }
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
                            .disabled(model.cancellable)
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
            .disabled(model.cancellable)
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
