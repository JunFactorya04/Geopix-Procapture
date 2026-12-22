import Foundation

/// Asks `192.168.4.1` which box it is. Firmware goes over the box's own WiFi, not Bluetooth: without
/// this check an upload with the iPhone on another network only waits for a timeout.
@MainActor
enum BoxWiFiProbe {
    struct Answer: Equatable {
        var label: String
        var mode: String
    }

    enum Step: Equatable {
        case joinWiFi
        case wrongBox(String)
        case leaveMode
        case upload
    }

    /// nil = no box answered in time: the iPhone is not on a GEOPIX network, or the box WiFi is off.
    static func ask(url: URL = BoxStore.socketURL, timeout: Duration = .seconds(4)) async -> Answer? {
        let (answers, continuation) = AsyncStream.makeStream(of: Answer?.self, bufferingPolicy: .bufferingOldest(1))
        var socket: WebSocketLink?
        socket = WebSocketLink(url: url) { event in
            MainActor.assumeIsolated {
                switch event {
                case .open: socket?.send(BLELink.plainHello)
                case .text(let text): if let found = parse(text) { continuation.yield(found) }
                case .closed: continuation.yield(nil)
                }
            }
        }
        socket?.open()
        let timer = Task {
            try? await Task.sleep(for: timeout)
            continuation.yield(nil)
        }
        var result: Answer?
        for await answer in answers {
            result = answer
            break
        }
        timer.cancel()
        socket?.close()
        socket = nil
        return result
    }

    static func parse(_ text: String) -> Answer? {
        guard let msg = JSONText.parse(text), msg.str("t") == "snap", let st = msg.obj("st") else { return nil }
        return Answer(label: st.str("me") ?? "", mode: st.str("mode") ?? "MENU")
    }

    /// `expected` is the box the app is linked to over Bluetooth; empty when it is not known.
    static func nextStep(_ answer: Answer?, expected: String) -> Step {
        guard let answer else { return .joinWiFi }
        if !expected.isEmpty, !answer.label.isEmpty, answer.label != expected { return .wrongBox(answer.label) }
        return answer.mode == "MENU" ? .upload : .leaveMode
    }
}
