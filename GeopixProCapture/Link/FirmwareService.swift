import CryptoKit
import Foundation

/// Finds firmware on GitHub (over cellular: the box has no internet) and uploads it to `POST /update`.
enum FirmwareService {
    struct Release: Identifiable, Equatable {
        let tag: String
        let date: Date?
        let assetName: String?
        let assetAPIURL: URL?
        let browserURL: URL?
        /// SHA-256 GitHub computed for the file, lowercase hex. nil when the list does not carry it.
        var sha256: String?
        var id: String { tag }
        var hasFirmware: Bool { assetName != nil }
    }

    enum Failure: LocalizedError {
        case box(String)
        case noFirmware
        case notFirmwareFile
        case damaged

        var errorDescription: String? {
            switch self {
            case .box(let text): return text
            case .noFirmware: return "No firmware file in this release"
            case .notFirmwareFile: return "Not a Geopix firmware file. Choose the one that ends in _firmware.bin"
            case .damaged: return "The firmware file is damaged or incomplete. Download it again"
            }
        }
    }

    static let repo = "JunFactorya04/Geopix-Solutions-update"
    static let releasesURL = URL(string: "https://api.github.com/repos/\(repo)/releases?per_page=6")!

    private static let githubSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    private static let boxSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.allowsCellularAccess = false
        // Counts from the last byte that moved. The box itself gives up on a silent phone after 50 s.
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 180
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    static func fetchReleases() async throws -> [Release] {
        var request = URLRequest(url: releasesURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await githubSession.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let list = try JSONSerialization.jsonObject(with: data) as? [JSONObject] else {
            throw URLError(.badServerResponse)
        }
        let iso = ISO8601DateFormatter()
        return list.compactMap { rel in
            guard !rel.flag("draft"), let tag = rel.str("tag_name") else { return nil }
            let assets = (rel.arr("assets") ?? []).compactMap { $0 as? JSONObject }
            let asset = assets.first { a in
                let name = (a.str("name") ?? "").lowercased()
                return name.range(of: #"firmware.*\.bin$"#, options: .regularExpression) != nil && !name.contains("merged")
            }
            return Release(tag: tag,
                           date: rel.str("published_at").flatMap { iso.date(from: $0) },
                           assetName: asset?.str("name"),
                           assetAPIURL: asset?.str("url").flatMap(URL.init(string:)),
                           browserURL: asset?.str("browser_download_url").flatMap(URL.init(string:)),
                           sha256: asset?.str("digest").flatMap(sha256(digest:)))
        }
    }

    /// GitHub writes `sha256:<64 hex digits>`.
    static func sha256(digest: String) -> String? {
        let text = digest.lowercased()
        guard text.hasPrefix("sha256:") else { return nil }
        let hex = String(text.dropFirst(7))
        return hex.count == 64 && hex.allSatisfy(\.isHexDigit) ? hex : nil
    }

    /// Downloads the release's firmware. Tries the raw repo copy, then the asset API, then the browser URL.
    static func download(_ release: Release, progress: @escaping @Sendable (Double) -> Void) async throws -> Data {
        guard let name = release.assetName else { throw Failure.noFirmware }
        var candidates: [URLRequest] = []
        if let raw = URL(string: "https://raw.githubusercontent.com/\(repo)/main/fw/\(release.tag)/\(name)") {
            candidates.append(URLRequest(url: raw))
        }
        if let api = release.assetAPIURL {
            var r = URLRequest(url: api)
            r.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
            candidates.append(r)
        }
        if let browser = release.browserURL { candidates.append(URLRequest(url: browser)) }

        var lastError: Error = URLError(.cannotConnectToHost)
        for request in candidates {
            do {
                let data = try await fetch(request, progress: progress)
                try validate(data, sha256: release.sha256)
                return data
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if Task.isCancelled { throw CancellationError() }
                lastError = error
            }
        }
        throw lastError
    }

    private static func fetch(_ request: URLRequest, progress: @escaping @Sendable (Double) -> Void) async throws -> Data {
        let (bytes, response) = try await githubSession.bytes(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let expected = max(response.expectedContentLength, 1)
        var data = Data()
        data.reserveCapacity(Int(max(expected, 0)))
        var buffer = [UInt8]()
        buffer.reserveCapacity(16 * 1024)
        for try await byte in bytes {
            buffer.append(byte)
            if buffer.count == 16 * 1024 {
                data.append(contentsOf: buffer)
                buffer.removeAll(keepingCapacity: true)
                progress(min(1, Double(data.count) / Double(expected)))
                try Task.checkCancellation()
            }
        }
        data.append(contentsOf: buffer)
        progress(1)
        return data
    }

    /// Accepts only a complete ESP32-S3 app image. The merged full-flash file and the bootloader also
    /// start with 0xE9, but have no app description at byte 32. The image carries a SHA-256 of itself in
    /// its last 32 bytes (byte 23 = 1); `sha256` is the published one, when known.
    static func validate(_ data: Data, sha256 published: String? = nil) throws {
        let head = [UInt8](data.prefix(36))
        guard data.count > 64 * 1024, head[0] == 0xE9,
              head[12] == 9, head[13] == 0, // chip: ESP32-S3
              Array(head[32..<36]) == [0x32, 0x54, 0xCD, 0xAB] else { throw Failure.notFirmwareFile }
        if head[23] == 1, Data(SHA256.hash(data: data.dropLast(32))) != Data(data.suffix(32)) {
            throw Failure.damaged
        }
        if let published {
            let hex = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard hex == published else { throw Failure.damaged }
        }
    }

    /// Raw `.bin` body, no multipart, over the box's own WiFi (check with `BoxWiFiProbe` first). `200 "OK"` = the box reboots ~1.5 s later.
    static func upload(_ firmware: Data, progress: @escaping @Sendable (Double) -> Void) async throws {
        var request = URLRequest(url: URL(string: "http://192.168.4.1/update")!)
        request.httpMethod = "POST"
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let delegate = UploadProgress(progress)
        let (data, response) = try await boxSession.upload(for: request, from: firmware, delegate: delegate)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw Failure.box(text?.isEmpty == false ? text! : "Update failed (\(status))")
        }
        progress(1)
    }

    private final class UploadProgress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        let onProgress: @Sendable (Double) -> Void
        init(_ onProgress: @escaping @Sendable (Double) -> Void) { self.onProgress = onProgress }

        func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                        totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
            guard totalBytesExpectedToSend > 0 else { return }
            onProgress(Double(totalBytesSent) / Double(totalBytesExpectedToSend))
        }
    }
}
