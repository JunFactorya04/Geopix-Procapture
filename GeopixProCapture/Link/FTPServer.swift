import Foundation
import Network

/// A small upload-only FTP server, so a camera's own "FTP Transfer" can push photos into the app over
/// Wi-Fi (Sony α: MENU › Network › FTP Transfer; Canon, Nikon and Fujifilm have the same feature).
/// Plain FTP, passive (PASV/EPSV) or active (PORT/EPRT) data connections, one user. Nothing is ever
/// served back: LIST answers with the files received this session, RETR is refused.
/// Every upload is written to a `.partial` file first and handed over only when the camera closed
/// the data connection normally.
final class FTPServer: @unchecked Sendable {
    enum Event: Sendable {
        case ready(port: UInt16)
        case failed(String)
        /// A camera logged in (its address).
        case client(String)
        case clientGone
        case loginRefused(user: String)
        case receiving(name: String, bytes: Int64)
        case received(url: URL, name: String, bytes: Int64)
        case receiveFailed(name: String)
    }

    let port: UInt16
    let user: String
    let password: String
    /// Where uploads are written while they arrive.
    let folder: URL
    /// Called on the server's own queue.
    var onEvent: (@Sendable (Event) -> Void)?

    fileprivate let queue = DispatchQueue(label: "geopix.ftp")
    private var listener: NWListener?
    fileprivate var sessions: [ObjectIdentifier: FTPSession] = [:]
    /// Path → size of every file received this run (SIZE and LIST answer from it).
    fileprivate var receivedSizes: [String: Int64] = [:]

    /// `port` 0 picks a free port (tests).
    init(port: UInt16, user: String, password: String, folder: URL) {
        self.port = port
        self.user = user
        self.password = password
        self.folder = folder
    }

    func start() {
        queue.async { [self] in
            guard listener == nil else { return }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let nwPort = port == 0 ? NWEndpoint.Port.any : (NWEndpoint.Port(rawValue: port) ?? .any)
            let l: NWListener
            do {
                l = try NWListener(using: params, on: nwPort)
            } catch {
                emit(.failed("Port \(port) is not free: \(error.localizedDescription)"))
                return
            }
            l.stateUpdateHandler = { [weak self, weak l] state in
                guard let self else { return }
                switch state {
                case .ready: self.emit(.ready(port: l?.port?.rawValue ?? self.port))
                case .failed(let error):
                    self.emit(.failed(error.localizedDescription))
                    self.queue.async { self.listener?.cancel(); self.listener = nil }
                default: break
                }
            }
            l.newConnectionHandler = { [weak self] connection in
                guard let self else { connection.cancel(); return }
                let session = FTPSession(control: connection, server: self)
                self.sessions[ObjectIdentifier(session)] = session
                session.start()
            }
            listener = l
            l.start(queue: queue)
        }
    }

    func stop() {
        queue.async { [self] in
            listener?.cancel()
            listener = nil
            for session in sessions.values { session.close() }
            sessions = [:]
        }
    }

    fileprivate func emit(_ event: Event) { onEvent?(event) }

    fileprivate func remove(_ session: FTPSession) { sessions[ObjectIdentifier(session)] = nil }

    // MARK: Helpers (pure, tested)

    /// "/DCIM/100MSDCF" + "../X" → "/DCIM/X". Never climbs above "/".
    static func resolve(_ path: String, from cwd: String) -> String {
        let joined = path.hasPrefix("/") ? path : cwd + "/" + path
        var parts: [Substring] = []
        for part in joined.split(separator: "/") {
            if part == "." || part.isEmpty { continue }
            if part == ".." { _ = parts.popLast(); continue }
            parts.append(part)
        }
        return "/" + parts.joined(separator: "/")
    }

    /// "227 Entering Passive Mode (172,20,10,1,8,75)".
    static func pasvReply(ip: String, port: UInt16) -> String {
        "227 Entering Passive Mode (\(ip.replacingOccurrences(of: ".", with: ",")),\(port >> 8),\(port & 0xFF))"
    }

    /// PORT "h1,h2,h3,h4,p1,p2" → host and port.
    static func parsePort(_ arg: String) -> (String, UInt16)? {
        let n = arg.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard n.count == 6, n.allSatisfy({ (0...255).contains($0) }) else { return nil }
        return ("\(n[0]).\(n[1]).\(n[2]).\(n[3])", UInt16(n[4] << 8 | n[5]))
    }

    /// EPRT "|1|172.20.10.3|50123|" → host and port.
    static func parseEPRT(_ arg: String) -> (String, UInt16)? {
        guard let d = arg.first else { return nil }
        let f = arg.split(separator: d, omittingEmptySubsequences: false)
        guard f.count >= 4, let port = UInt16(f[3]), !f[2].isEmpty else { return nil }
        return (String(f[2]), port)
    }
}

/// One camera's control connection and its data connections. Lives on the server's queue.
private final class FTPSession {
    enum Pending { case store(String), list(String) }

    let control: NWConnection
    unowned let server: FTPServer
    private var buffer = Data()
    private var userName: String?
    private var loggedIn = false
    private var cwd = "/"
    private var passive: NWListener?
    private var data: NWConnection?
    private var active: NWEndpoint?
    private var pending: Pending?
    private var upload: (handle: FileHandle, url: URL, name: String, path: String, bytes: Int64)?
    private var lastProgress = Date.distantPast
    private var closed = false

    init(control: NWConnection, server: FTPServer) {
        self.control = control
        self.server = server
    }

    private var queue: DispatchQueue { server.queue }

    func start() {
        control.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: self?.reply("220 Geopix inbox ready")
            case .failed, .cancelled: self?.close()
            default: break
            }
        }
        control.start(queue: queue)
        readCommands()
    }

    func close() {
        guard !closed else { return }
        closed = true
        abortUpload(notify: true)
        passive?.cancel()
        data?.cancel()
        control.cancel()
        if loggedIn { server.emit(.clientGone) }
        server.remove(self)
    }

    private func reply(_ line: String) {
        control.send(content: Data((line + "\r\n").utf8), completion: .idempotent)
    }

    private func readCommands() {
        control.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] chunk, _, complete, error in
            guard let self, !self.closed else { return }
            if let chunk { self.buffer.append(chunk) }
            while let nl = self.buffer.firstIndex(of: 0x0A) {
                var line = self.buffer[self.buffer.startIndex..<nl]
                if line.last == 0x0D { line = line.dropLast() }
                self.buffer.removeSubrange(self.buffer.startIndex...nl)
                self.handle(String(decoding: line, as: UTF8.self))
            }
            if complete || error != nil || self.buffer.count > 65_536 {
                self.close()
            } else {
                self.readCommands()
            }
        }
    }

    private func handle(_ line: String) {
        let parts = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
        let cmd = parts.first.map { $0.uppercased() } ?? ""
        let arg = parts.count > 1 ? String(parts[1]) : ""

        switch cmd {
        case "USER":
            userName = arg
            loggedIn = false
            reply("331 Password required")
            return
        case "PASS":
            if userName == server.user, arg == server.password {
                loggedIn = true
                reply("230 Logged in")
                server.emit(.client(peerAddress))
            } else {
                reply("530 Wrong user name or password")
                server.emit(.loginRefused(user: userName ?? ""))
            }
            return
        case "AUTH":
            reply("534 Secure FTP is not supported: set Secure Protocol to Off")
            return
        case "QUIT":
            reply("221 Bye")
            control.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] _ in self?.close() })
            return
        case "SYST": reply("215 UNIX Type: L8"); return
        case "FEAT": reply("211-Features:\r\n PASV\r\n EPSV\r\n SIZE\r\n UTF8\r\n211 End"); return
        case "OPTS": reply("200 OK"); return
        case "NOOP": reply("200 OK"); return
        default: break
        }

        guard loggedIn else {
            reply("530 Log in first")
            return
        }

        switch cmd {
        case "PWD", "XPWD": reply("257 \"\(cwd)\" is the current directory")
        case "CWD", "XCWD":
            cwd = FTPServer.resolve(arg, from: cwd)
            reply("250 Directory changed to \(cwd)")
        case "CDUP", "XCUP":
            cwd = FTPServer.resolve("..", from: cwd)
            reply("250 Directory changed to \(cwd)")
        case "MKD", "XMKD": reply("257 \"\(FTPServer.resolve(arg, from: cwd))\" created")
        case "RMD", "XRMD", "DELE": reply("250 OK")
        case "TYPE", "MODE", "STRU": reply("200 OK")
        case "ALLO": reply("202 No storage allocation needed")
        case "REST":
            // A half-sent file is thrown away, so only a fresh start can be accepted.
            if (Int64(arg) ?? 0) == 0 { reply("350 Restarting at 0") } else { reply("502 Resume not supported: send the whole file") }
        case "RNFR": reply("350 Ready for destination name")
        case "RNTO": reply("250 OK")
        case "SIZE":
            if let size = server.receivedSizes[FTPServer.resolve(arg, from: cwd)] { reply("213 \(size)") } else { reply("550 No such file") }
        case "MDTM": reply("550 No such file")
        case "STAT": reply("211 Geopix inbox")
        case "PASV": openPassive(extended: false)
        case "EPSV": openPassive(extended: true)
        case "PORT":
            guard let (host, port) = FTPServer.parsePort(arg), let p = NWEndpoint.Port(rawValue: port) else { reply("501 Bad PORT"); return }
            resetData()
            active = .hostPort(host: NWEndpoint.Host(host), port: p)
            reply("200 PORT OK")
        case "EPRT":
            guard let (host, port) = FTPServer.parseEPRT(arg), let p = NWEndpoint.Port(rawValue: port) else { reply("501 Bad EPRT"); return }
            resetData()
            active = .hostPort(host: NWEndpoint.Host(host), port: p)
            reply("200 EPRT OK")
        case "STOR", "APPE", "STOU":
            let name = arg.isEmpty ? "upload-\(UUID().uuidString.prefix(6)).bin" : arg
            begin(.store(FTPServer.resolve(name, from: cwd)))
        case "LIST", "NLST", "MLSD":
            let dir = arg.hasPrefix("-") || arg.isEmpty ? cwd : FTPServer.resolve(arg, from: cwd)
            begin(.list(dir))
        case "RETR": reply("550 This inbox only receives files")
        case "ABOR":
            abortUpload(notify: true)
            resetData()
            reply("226 Aborted")
        default: reply("502 Command not implemented")
        }
    }

    // MARK: Data connection

    private var peerAddress: String {
        if case let .hostPort(host, _) = control.endpoint { return Self.text(host) }
        return "camera"
    }

    private var localIPv4: String? {
        guard case let .hostPort(host, _)? = control.currentPath?.localEndpoint else { return nil }
        switch host {
        case .ipv4(let a): return a.rawValue.map(String.init).joined(separator: ".")
        case .ipv6(let a): return a.asIPv4.map { $0.rawValue.map(String.init).joined(separator: ".") }
        default: return nil
        }
    }

    static func text(_ host: NWEndpoint.Host) -> String {
        switch host {
        case .ipv4(let a): return a.rawValue.map(String.init).joined(separator: ".")
        case .ipv6(let a): return a.asIPv4.map { $0.rawValue.map(String.init).joined(separator: ".") } ?? "\(a)"
        case .name(let n, _): return n
        @unknown default: return "camera"
        }
    }

    private func resetData() {
        passive?.cancel()
        passive = nil
        data?.cancel()
        data = nil
        active = nil
        pending = nil
    }

    private func openPassive(extended: Bool) {
        resetData()
        guard let l = try? NWListener(using: .tcp, on: .any) else {
            reply("425 Can't open data connection")
            return
        }
        l.stateUpdateHandler = { [weak self, weak l] state in
            guard let self, let l, self.passive === l else { return }
            switch state {
            case .ready:
                let port = l.port?.rawValue ?? 0
                if extended {
                    self.reply("229 Entering Extended Passive Mode (|||\(port)|)")
                } else if let ip = self.localIPv4 {
                    self.reply(FTPServer.pasvReply(ip: ip, port: port))
                } else {
                    self.reply("425 Use EPSV")
                }
            case .failed:
                self.reply("425 Can't open data connection")
            default: break
            }
        }
        l.newConnectionHandler = { [weak self] connection in
            guard let self, self.data == nil else { connection.cancel(); return }
            self.data = connection
            connection.start(queue: self.queue)
            self.passive?.cancel()
            self.passive = nil
            self.runPending()
        }
        passive = l
        l.start(queue: queue)
    }

    private func begin(_ job: Pending) {
        guard passive != nil || data != nil || active != nil else {
            reply("425 Use PASV or PORT first")
            return
        }
        pending = job
        if let active, data == nil {
            let c = NWConnection(to: active, using: .tcp)
            self.active = nil
            data = c
            c.start(queue: queue)
            runPending()
        } else if data != nil {
            runPending()
        } else {
            // Wait for the camera to open the passive connection.
            queue.asyncAfter(deadline: .now() + 15) { [weak self] in
                guard let self, self.pending != nil, self.data == nil else { return }
                self.pending = nil
                self.reply("425 No data connection")
            }
        }
    }

    private func runPending() {
        guard let data, let job = pending else { return }
        pending = nil
        switch job {
        case .list(let dir):
            reply("150 Here comes the listing")
            let prefix = dir == "/" ? "/" : dir + "/"
            let lines = server.receivedSizes
                .filter { $0.key.hasPrefix(prefix) && !$0.key.dropFirst(prefix.count).contains("/") }
                .map { "-rw-r--r-- 1 geopix geopix \($0.value) Jan 01 00:00 \(($0.key as NSString).lastPathComponent)\r\n" }
                .joined()
            data.send(content: Data(lines.utf8), contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] _ in
                guard let self else { return }
                data.cancel()
                if self.data === data { self.data = nil }
                self.reply("226 Listing sent")
            })
        case .store(let path):
            let name = (path as NSString).lastPathComponent
            let url = server.folder.appendingPathComponent(UUID().uuidString + ".partial")
            guard FileManager.default.createFile(atPath: url.path, contents: nil),
                  let handle = try? FileHandle(forWritingTo: url) else {
                reply("451 Can't write the file")
                data.cancel()
                self.data = nil
                return
            }
            upload = (handle, url, name, path, 0)
            reply("150 Ok to send data")
            server.emit(.receiving(name: name, bytes: 0))
            receiveUpload(on: data)
        }
    }

    private func receiveUpload(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] chunk, _, complete, error in
            guard let self, var up = self.upload, self.data === connection else { return }
            if let chunk, !chunk.isEmpty {
                do {
                    try up.handle.write(contentsOf: chunk)
                } catch {
                    self.abortUpload(notify: true)
                    self.reply("452 Storage full")
                    connection.cancel()
                    self.data = nil
                    return
                }
                up.bytes += Int64(chunk.count)
                self.upload = up
                if Date().timeIntervalSince(self.lastProgress) > 0.25 {
                    self.lastProgress = Date()
                    self.server.emit(.receiving(name: up.name, bytes: up.bytes))
                }
            }
            if complete {
                try? up.handle.close()
                self.upload = nil
                connection.cancel()
                self.data = nil
                self.server.receivedSizes[up.path] = up.bytes
                self.reply("226 Transfer complete")
                self.server.emit(.received(url: up.url, name: up.name, bytes: up.bytes))
            } else if error != nil {
                self.abortUpload(notify: true)
                connection.cancel()
                self.data = nil
                self.reply("426 Connection closed; transfer aborted")
            } else {
                self.receiveUpload(on: connection)
            }
        }
    }

    private func abortUpload(notify: Bool) {
        guard let up = upload else { return }
        upload = nil
        try? up.handle.close()
        try? FileManager.default.removeItem(at: up.url)
        if notify { server.emit(.receiveFailed(name: up.name)) }
    }
}
