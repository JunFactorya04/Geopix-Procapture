import CoreGraphics
import Foundation

/// Touch AF: tapping the live picture moves the camera's own AF frame there, like touching the
/// camera's screen. Sony: AF Area Position (0xD2DC) on a 640 × 480 grid over the picture, which the
/// body applies when Focus Area is a movable one (Flexible Spot, Expand Flexible Spot, Zone,
/// Tracking). Canon CCAPI: `PUT shooting/liveview/afframeposition` in sensor pixels, mapped through
/// the live view geometry the camera reports (`flipdetail?kind=info`). In AF-S the camera then
/// focuses there once (half press); in AF-C it keeps tracking from there by itself.
extension CameraTransport {
    func moveAFFrame(to point: CGPoint, thenFocus: Bool) {}
}

enum TouchAF {
    /// A tap in a view of `viewSize` showing a picture of `imageSize` (aspect fill when `fill`,
    /// whole picture inside the view when `fit`, otherwise the view already has the picture's shape) as a unit point on the picture.
    static func imagePoint(tap: CGPoint, viewSize: CGSize, imageSize: CGSize, fill: Bool, fit: Bool = false) -> CGPoint {
        guard viewSize.width > 0, viewSize.height > 0 else { return CGPoint(x: 0.5, y: 0.5) }
        guard fill || fit, imageSize.width > 0, imageSize.height > 0 else {
            return CGPoint(x: clamp(tap.x / viewSize.width), y: clamp(tap.y / viewSize.height))
        }
        let (sx, sy) = (viewSize.width / imageSize.width, viewSize.height / imageSize.height)
        let s = fit ? min(sx, sy) : max(sx, sy)
        let shown = CGSize(width: imageSize.width * s, height: imageSize.height * s)
        let x = (tap.x - (viewSize.width - shown.width) / 2) / shown.width
        let y = (tap.y - (viewSize.height - shown.height) / 2) / shown.height
        return CGPoint(x: clamp(x), y: clamp(y))
    }

    /// The way back: where a point of the picture is in the view, as a unit point of the view.
    static func viewPoint(image p: CGPoint, viewSize: CGSize, imageSize: CGSize, fill: Bool) -> CGPoint {
        guard viewSize.width > 0, viewSize.height > 0, imageSize.width > 0, imageSize.height > 0 else { return p }
        let (sx, sy) = (viewSize.width / imageSize.width, viewSize.height / imageSize.height)
        let s: CGFloat = fill ? max(sx, sy) : min(sx, sy)
        let across: CGFloat = imageSize.width * s / viewSize.width, down: CGFloat = imageSize.height * s / viewSize.height
        return CGPoint(x: 0.5 + (p.x - 0.5) * across, y: 0.5 + (p.y - 0.5) * down)
    }

    /// Sony AF Area Position value: x in the high 16 bits (0…639), y in the low 16 bits (0…479).
    static func sonyValue(_ p: CGPoint) -> UInt32 {
        let x = UInt32(min(639, max(0, (p.x * 640).rounded(.down))))
        let y = UInt32(min(479, max(0, (p.y * 480).rounded(.down))))
        return x << 16 | y
    }

    /// Sony Focus Area values where the frame cannot be moved: Wide, Center and their Lock-on versions.
    static let sonyFixedAreas: Set<Int64> = [0x0001, 0x0003, 0x0201, 0x0203]

    /// Canon: the unit point inside the live view image rectangle (sensor pixels), as integers.
    static func canonPosition(_ p: CGPoint, image: CGRect) -> (x: Int, y: Int) {
        (Int((image.minX + clamp(p.x) * image.width).rounded()), Int((image.minY + clamp(p.y) * image.height).rounded()))
    }

    private static func clamp(_ v: CGFloat) -> CGFloat { min(1, max(0, v)) }
}

extension CameraModel {
    /// Tap on the live picture at `imagePoint` (unit coordinates on the picture). The on-screen focus
    /// frame (assist, loupe) moves in every mode; the camera's AF frame follows when AF is on.
    func touchFocus(at imagePoint: CGPoint) {
        guard focusMode != .mf, magnification <= 1 else { return }
        if isDemo {
            autofocusOnce()
            return
        }
        guard connection == .connected else { return }
        transport?.moveAFFrame(to: imagePoint, thenFocus: focusMode == .afs)
    }
}
