import SwiftUI

/// A single foreground coordinator for the existing box and camera log.
@MainActor @Observable
final class RunOriginals {
    static let shared = RunOriginals()
    static var choice: String? {
        let f = UserDefaults.standard.string(forKey:"run.originals") ?? ""
        return ["JPEG","RAW"].contains(f) ? f : nil
    }
    var message = ""
    var busy = false
    private var active: TimelapseSession?
    private var attempted = [UUID:Int]()
    private var retry = [UUID:Date]()
    private var requested: TimelapseSession?
    private var cable: String?
    var videoReading = false
    private var worker: Task<Void,Never>?

    func request(_ session: TimelapseSession, usb: String? = nil) {
        guard !busy, !TimelapseLog.shared.running else { return }
        requested = session
        cable = usb
        message = "Waiting for camera…"
    }
    func cancel() {
        requested = nil
        cable = nil
        worker?.cancel()
        active?.change { $0.needsSync = false }
        if TimelapseLog.shared.running { UserDefaults.standard.set(false,forKey:"run.during") }
        message = "Stopped. Imported originals stay in Library."
    }
    func watch(_ rig: CameraRig) async {
        while !Task.isCancelled {
            try? await Task.sleep(for:.seconds(2))
            guard !Task.isCancelled else { return }
            let log = TimelapseLog.shared
            guard !videoReading, !busy, !MediaLibrary.shared.isImporting, !rig.ramps.contains(where: { $0.phase == .focusing }) else { continue }
            let live = log.running
            let now = Date()
            let session: TimelapseSession?
            let manual = requested != nil
            if manual { session = requested }
            else if live {
                guard UserDefaults.standard.bool(forKey:"run.during"), Self.choice != nil,
                      let open = log.currentSession, open.info.syncFormat != nil,
                      open.count >= (attempted[open.info.id] ?? 0)+12 else { continue }
                session = open
            } else {
                guard Self.choice != nil else { continue }
                session = log.sessions.first { s in
                    s.info.needsSync == true && s.info.ended != nil && s.info.endUnknown != true &&
                    now.timeIntervalSince(s.info.ended ?? now) >= 4 && (retry[s.info.id] ?? .distantPast) <= now
                }
            }
            guard let s = session else { continue }
            if live && log.currentSession !== s { continue }
            if !log.sessions.contains(where: { $0 === s }) { requested = nil; cable = nil; continue }
            let format = manual ? (Self.choice ?? "JPEG") : (s.info.syncFormat ?? "JPEG")
            let usb = cable
            if manual { requested = nil; cable = nil }
            if live { attempted[s.info.id] = s.count }
            active = s
            busy = true
            let work = Task { @MainActor in
                do {
                    try await self.collect(s,rig:rig,format:format,live:live,manual:manual,usb:usb)
                } catch is CancellationError {
                    self.message = "Paused. Saved files are kept."
                } catch {
                    self.message = error.localizedDescription
                    self.retry[s.info.id] = Date().addingTimeInterval(60)
                }
            }
            worker = work
            await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            worker = nil
            active = nil
            busy = false
        }
    }

    private func collect(_ session: TimelapseSession, rig:CameraRig, format:String, live:Bool, manual:Bool, usb:String?) async throws {
        let log = TimelapseLog.shared
        let library = MediaLibrary.shared
        let sources: [CardSource]
        if let usb {
            guard !live, let device = USBCameraBrowser.shared.found.first(where: { $0.id == usb }),
                  !rig.slots.contains(where: { $0.entry?.isUSB == true && !$0.isOffline }),
                  let source = CardSource.usb(device) else { throw CreateIssue("Stop shooting and switch the camera to USB transfer mode.") }
            sources = [source]
        } else {
            let matches = rig.slots.filter { slot in
                slot.model.connection == .connected && slot.model.mediaCameraName == session.info.camera &&
                (session.info.cameraID == nil || session.info.cameraID == (slot.entry?.identity ?? slot.storageKey))
            }
            guard matches.count == 1, let slot = matches.first else { throw CreateIssue("Reconnect the same Live Control camera or select USB transfer after shooting.") }
            if slot.model.transport is SonyPTPTransport {
                sources = [.camera(slot,sonySlot:1),.camera(slot,sonySlot:2)]
            } else if slot.model.canBrowseCard {
                sources = [.camera(slot)]
            } else { throw CreateIssue("Live photos only. Use USB transfer after shooting.") }
        }
        defer { if usb != nil { sources.first?.release?() } }
        func guardRun() throws {
            try Task.checkCancellation()
            guard log.sessions.contains(where: { $0 === session }), log.running == live,
                  !live || log.currentSession === session,
                  !rig.ramps.contains(where: { $0.phase == .focusing }) else { throw CancellationError() }
        }
        try guardRun()
        let photos = session.photos()
        let expected = session.info.shots ?? photos.count
        guard photos.count >= 2, photos.first?.data.date != nil, photos.last?.data.date != nil else {
            throw CreateIssue("Need two logged photos with EXIF times. Use manual card import.")
        }
        var missed = session.missed
        if live || missed.after == nil { missed.after = 0 }
        message = "Matching \(format) · \(photos.count) logged"
        let card: CardSource, files: [CardFile]
        do {
            (card,files) = try await TimelapseOriginals.find(photos,missed:missed,in:sources,format:format,focusTimes:session.info.focusTimes ?? [])
        } catch TimelapseOriginals.Problem.notFound {
            throw CreateIssue("No matching \(format) originals. Check the card and camera clock.")
        }
        try guardRun()
        guard files.count <= max(expected,photos.count) else {
            throw CreateIssue("More files than logged shots. Check the card in Media → Import.")
        }
        guard !library.isImporting else { throw CreateIssue("Finish the current Media import first.") }
        let target = live ? Array(files.dropLast().suffix(12)) : files
        guard !target.isEmpty else { return }
        library.beginTransfer("Timelapse · \(format)",total:target.count)
        defer { library.endTransfer(message:message) }
        var waiting = LinkWait()
        let began = Date()
        var copied: Int64 = 0
        var ids = [UUID]()
        var index = [String:UUID]()
        for shot in library.shots {
            for file in shot.files {
                if let key = file.cardKey { index[key] = shot.id }
            }
        }
        for file in target {
            try guardRun()
            let key = card.key(file)
            if file.versioned, let id = index[key] {
                ids.append(id)
            } else {
                let (tmp,expectedBytes) = try await library.original(file,from:card,waiting:&waiting)
                defer { try? FileManager.default.removeItem(at:tmp) }
                try guardRun()
                let added = try await library.add(fileAt:tmp,name:file.name,camera:card.camera,source:.card,
                    expectedBytes:expectedBytes ?? file.bytes,cardKey:key,cardGroup:card.group(file))
                guard let id = added?.id ?? library.cardShot(file,from:card)?.id else { throw MediaError.mismatch }
                copied += expectedBytes ?? file.bytes ?? 0
                index[key] = id
                ids.append(id)
            }
            message = "\(format) · \(ids.count)/\(target.count)"
            library.updateTransfer(done:ids.count,failed:0,bytesPerSecond:Double(copied)/max(0.5,Date().timeIntervalSince(began)))
            if live { try await Task.sleep(for:.milliseconds(500)) }
        }
        try guardRun()
        let complete = !live && ids.count >= max(expected,photos.count)
        session.change {
            let previous = live && $0.syncFormat == format ? ($0.imported ?? []) : []
            var seen = Set<UUID>()
            $0.imported = (previous+ids).filter { seen.insert($0).inserted }
            $0.syncFormat = format
            if !live { $0.needsSync = !complete && !manual && $0.endUnknown != true }
        }
        if !complete && !live { retry[session.info.id] = Date().addingTimeInterval(90) }
        message = complete ? "\(ids.count) \(format) in Library" : "\(session.info.imported?.count ?? 0)/\(max(expected,photos.count)) · check missing frames"
    }
}
