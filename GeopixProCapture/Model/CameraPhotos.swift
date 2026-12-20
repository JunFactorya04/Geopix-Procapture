import UIKit
import Photos

/// A photo the camera took, pulled to the phone for review (JPEG as the camera sent it).
struct CameraPhoto: Identifiable, Equatable {
    let id = UUID()
    let data: Data
    let image: UIImage
    let name: String
    let date = Date()

    init?(data: Data, name: String) {
        guard let image = UIImage(data: data) else { return nil }
        self.data = data
        self.image = image
        self.name = name
    }

    static func == (a: CameraPhoto, b: CameraPhoto) -> Bool { a.id == b.id }
}

/// One file on the camera's card (Canon CCAPI path).
struct CardFile: Identifiable, Hashable {
    let path: String
    /// Locked on the camera (Sony/Canon Protect key): the shots that matter.
    var protected = false
    var id: String { path }
    var name: String { path.split(separator: "/").last.map(String.init) ?? path }
    var isRaw: Bool { ["CR3", "CR2", "ARW"].contains(name.split(separator: ".").last?.uppercased() ?? "") }
}

/// Card browsing and image download; transports without it keep the defaults.
extension CameraTransport {
    func setMovieMode(_ on: Bool) {}
    func record(_ start: Bool) {}
    var canBrowseCard: Bool { false }
    func listCard(limit: Int) async throws -> [CardFile] { [] }
    func cardImage(_ file: CardFile, thumbnail: Bool) async throws -> Data {
        throw NSError(domain: "Camera", code: 0, userInfo: [NSLocalizedDescriptionKey: "This camera can't browse its card yet"])
    }
    func cardOriginal(_ file: CardFile) async throws -> (URL, Int64?) {
        throw NSError(domain: "Camera", code: 0, userInfo: [NSLocalizedDescriptionKey: "This camera can't send originals yet"])
    }
}

extension CameraModel {
    static let keptPhotos = 60

    /// Reads `connection` so views refresh when a camera connects or drops.
    var canBrowseCard: Bool { connection == .connected && (transport?.canBrowseCard ?? false) }

    func listCard(limit: Int) async throws -> [CardFile] {
        guard let transport else { return [] }
        return try await transport.listCard(limit: limit)
    }

    func cardImage(_ file: CardFile, thumbnail: Bool) async throws -> Data {
        guard let transport else { throw URLError(.notConnectedToInternet) }
        return try await transport.cardImage(file, thumbnail: thumbnail)
    }

    func cardOriginal(_ file: CardFile) async throws -> (URL, Int64?) {
        guard let transport else { throw URLError(.notConnectedToInternet) }
        return try await transport.cardOriginal(file)
    }

    /// The camera's name as the Media library groups it.
    var mediaCameraName: String { cameraName.isEmpty ? "Camera" : cameraName }

    /// A unique name for a shot that arrives without one (Sony's new-shot object): "SHOT_20261219_211405_123.JPG".
    static func shotFileName(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd_HHmmss_SSS"
        return "SHOT_\(f.string(from: date)).JPG"
    }

    /// Called by a transport when a just-taken photo arrived. It stays in memory for review; it goes
    /// into the Media library only when the person picks it there (Media › Import › New shots).
    func received(photo data: Data, name: String) {
        guard let photo = CameraPhoto(data: data, name: name) else { return }
        photos.append(photo)
        shotHint = nil
        if photos.count > Self.keptPhotos { photos.removeFirst(photos.count - Self.keptPhotos) }
    }

    /// Demo: the shot is the demo scene at the current focus, full size.
    func addDemoPhoto() {
        guard let cg = Self.renderDemoScene(focus: focusPosition, scale: 4),
              let jpeg = UIImage(cgImage: cg).jpegData(compressionQuality: 0.9) else { return }
        received(photo: jpeg, name: String(format: "DSC%05d.JPG", 1000 + shots))
    }

    /// Adds the JPEG to the iPhone's Photos (asks for add-only permission the first time).
    static func saveToPhotos(_ data: Data) async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { return false }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
            }
            return true
        } catch {
            return false
        }
    }
}
