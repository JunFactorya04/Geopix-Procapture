import Foundation

/// Who a WiFi camera says it is: the name and number it reports when a link opens. It is not a
/// proof of identity (nothing signs it), but it catches another camera sitting at a remembered IP.
struct CameraIdentity: Equatable {
    var name: String
    /// Sony: GUID of the PTP/IP handshake. Canon: serial number. nil when the camera gives none.
    var id: String?

    enum Check: String { case first, same, different }

    /// A number counts only after it was the same on two links: a body that sends a new one each
    /// time must never lock its owner out.
    static let provenAfter = 2

    static func check(knownName: String, knownID: String?, times: Int, name: String, id: String?) -> Check {
        if let knownID, knownID == id { return .same }
        let sameName = isGeneric(knownName) || isGeneric(name) || plain(knownName) == plain(name)
        guard sameName else { return .different }
        if knownID != nil, id != nil, times >= provenAfter { return .different }
        return knownID == nil ? .first : .same
    }

    /// Names the app made up for a camera that had not told its own yet.
    static func isGeneric(_ name: String) -> Bool {
        ["", "sony", "canon", "camera", "sony camera", "canon camera"].contains(name.lowercased())
    }

    /// "Sony ILCE-7M4" and "ILCE-7M4" are the same name.
    private static func plain(_ name: String) -> String {
        let n = name.lowercased()
        return n.hasPrefix("sony ") ? String(n.dropFirst(5)) : n
    }
}

/// The four checks between "on this WiFi" and "pictures arrive", shown under each camera in Network.
struct CameraCheck: Equatable {
    enum State: Equatable { case done, active, problem, waiting }
    var network: State
    var answers: State
    var identity: State
    var live: State

    init(onNetwork: Bool, connecting: Bool, connected: Bool, identified: Bool, stranger: Bool, live isLive: Bool) {
        let known = identified || connected
        network = onNetwork ? .done : .problem
        answers = known || stranger ? .done : (connecting ? .active : .problem)
        identity = stranger ? .problem : (known ? .done : .waiting)
        live = connected && isLive ? .done : (known ? .active : .waiting)
    }

    @MainActor
    init(_ model: CameraModel, onNetwork: Bool) {
        self.init(onNetwork: onNetwork, connecting: model.connection == .connecting,
                  connected: model.connection == .connected, identified: model.identified,
                  stranger: model.stranger != nil, live: model.isSimulated || model.fps > 0)
    }
}
