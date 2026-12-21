import Accelerate
import CoreGraphics
import Foundation

/// "Show the sharp area" for a finished photo: which parts of the picture are in focus, painted as a
/// green hatched overlay with a white outline, the rest slightly dimmed.
///
/// Sharpness is judged per 16 px block (on a copy about 1024 px wide) as the steepest edge in the
/// block divided by the brightness range around it. A blurred edge spreads the same step over more
/// pixels, so it scores low however contrasty it is, and plain areas (sky, walls) are left out
/// because they have no edge to judge. Blocks are then cleaned up (lone blocks dropped, small holes
/// filled) and the outline is smoothed by interpolating the block grid.
extension FocusAnalyzer {
    struct FocusArea: @unchecked Sendable {
        /// Hatching and outline on transparent, same aspect as the photo.
        let overlay: CGImage?
        /// Share of the picture judged in focus (0…1).
        let fraction: Double
    }

    static let areaBlock = 16
    /// Steepest edge / local range at or above which a block counts as sharp (a crisp step scores about 4).
    static let areaSharpRatio: Float = 2.2
    /// Brightness range (0…1) below which a block has too little detail to judge.
    static let areaMinRange: Float = 0.10

    static func focusArea(_ image: CGImage, maxWidth: Int = 1024) -> FocusArea? {
        let scale = min(1, Double(maxWidth) / Double(max(image.width, 1)))
        let w = max(32, Int((Double(image.width) * scale).rounded()))
        let h = max(32, Int((Double(image.height) * scale).rounded()))
        let n = w * h

        var rgba = [UInt8](repeating: 0, count: n * 4)
        let drawn: Bool = rgba.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }

        var luma = [Float](repeating: 0, count: n)
        rgba.withUnsafeBufferPointer { (px: UnsafeBufferPointer<UInt8>) -> Void in
            luma.withUnsafeMutableBufferPointer { (y: inout UnsafeMutableBufferPointer<Float>) -> Void in
                for i in 0..<n {
                    var l: Float = 0.2126 * Float(px[i * 4])
                    l += 0.7152 * Float(px[i * 4 + 1])
                    l += 0.0722 * Float(px[i * 4 + 2])
                    y[i] = l / 255
                }
            }
        }

        var gx = [Float](repeating: 0, count: n)
        var gy = [Float](repeating: 0, count: n)
        var mag = [Float](repeating: 0, count: n)
        let ok: Bool = luma.withUnsafeMutableBufferPointer { src in
            gx.withUnsafeMutableBufferPointer { dx in
                gy.withUnsafeMutableBufferPointer { dy in
                    var s = vImage_Buffer(data: src.baseAddress, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 4)
                    var bx = vImage_Buffer(data: dx.baseAddress, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 4)
                    var by = vImage_Buffer(data: dy.baseAddress, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 4)
                    let e1 = vImageConvolve_PlanarF(&s, &bx, nil, 0, 0, sobelX, 3, 3, 0, vImage_Flags(kvImageEdgeExtend))
                    let e2 = vImageConvolve_PlanarF(&s, &by, nil, 0, 0, sobelY, 3, 3, 0, vImage_Flags(kvImageEdgeExtend))
                    return e1 == kvImageNoError && e2 == kvImageNoError
                }
            }
        }
        guard ok else { return nil }
        vDSP_vdist(gx, 1, gy, 1, &mag, 1, vDSP_Length(n))

        // Per block: steepest edge, darkest and brightest value.
        let b = areaBlock
        let gw = max(1, w / b), gh = max(1, h / b)
        var steep = [Float](repeating: 0, count: gw * gh)
        var lo = [Float](repeating: 1, count: gw * gh)
        var hi = [Float](repeating: 0, count: gw * gh)
        for yy in 0..<min(h, gh * b) {
            let row = yy / b
            for xx in 0..<min(w, gw * b) {
                let k = row * gw + xx / b
                let i = yy * w + xx
                if mag[i] > steep[k] { steep[k] = mag[i] }
                if luma[i] < lo[k] { lo[k] = luma[i] }
                if luma[i] > hi[k] { hi[k] = luma[i] }
            }
        }

        // Sharp blocks: range taken over the 3×3 neighbourhood so a soft edge wider than one block still counts as soft.
        var sharp = [Float](repeating: 0, count: gw * gh)
        for j in 0..<gh {
            for i in 0..<gw {
                var mn: Float = 1, mx: Float = 0
                for dj in -1...1 {
                    for di in -1...1 {
                        let jj = min(gh - 1, max(0, j + dj)), ii = min(gw - 1, max(0, i + di))
                        mn = min(mn, lo[jj * gw + ii]); mx = max(mx, hi[jj * gw + ii])
                    }
                }
                let range = mx - mn
                if range >= areaMinRange && steep[j * gw + i] / max(range, 0.001) >= areaSharpRatio { sharp[j * gw + i] = 1 }
            }
        }

        // Clean up: keep a sharp block with at least two sharp neighbours, add any block that is mostly
        // surrounded by sharp ones; then close small holes (dilate, erode).
        func around(_ g: [Float], _ j: Int, _ i: Int, outside: Float, _ f: (Float, Float) -> Float, _ start: Float) -> Float {
            var acc = start
            for dj in -1...1 {
                for di in -1...1 {
                    let jj = j + dj, ii = i + di
                    let v = (jj < 0 || ii < 0 || jj >= gh || ii >= gw) ? outside : g[jj * gw + ii]
                    acc = f(acc, v)
                }
            }
            return acc
        }
        var keep = [Float](repeating: 0, count: gw * gh)
        for j in 0..<gh {
            for i in 0..<gw {
                let neighbours = around(sharp, j, i, outside: 0, { $0 + $1 }, 0)
                let k = j * gw + i
                keep[k] = (sharp[k] > 0 && neighbours >= 3) || neighbours >= 5 ? 1 : 0
            }
        }
        var dilated = keep
        for j in 0..<gh { for i in 0..<gw { dilated[j * gw + i] = around(keep, j, i, outside: 0, { max($0, $1) }, 0) } }
        for j in 0..<gh { for i in 0..<gw { keep[j * gw + i] = around(dilated, j, i, outside: 1, { min($0, $1) }, 1) } }

        // Paint at full analysis size, interpolating the block grid for a smooth outline.
        var inside = [Bool](repeating: false, count: n)
        var count = 0
        let fb = Float(b)
        for yy in 0..<h {
            let sy = (Float(yy) + 0.5) / fb - 0.5
            let y0 = min(gh - 1, max(0, Int(sy.rounded(.down)))), y1 = min(gh - 1, y0 + 1)
            let fy = min(1, max(0, sy - sy.rounded(.down)))
            for xx in 0..<w {
                let sx = (Float(xx) + 0.5) / fb - 0.5
                let x0 = min(gw - 1, max(0, Int(sx.rounded(.down)))), x1 = min(gw - 1, x0 + 1)
                let fx = min(1, max(0, sx - sx.rounded(.down)))
                let top = keep[y0 * gw + x0] * (1 - fx) + keep[y0 * gw + x1] * fx
                let bottom = keep[y1 * gw + x0] * (1 - fx) + keep[y1 * gw + x1] * fx
                if top * (1 - fy) + bottom * fy >= 0.5 {
                    inside[yy * w + xx] = true
                    count += 1
                }
            }
        }
        guard count > 0 else { return FocusArea(overlay: nil, fraction: 0) }

        var out = [UInt8](repeating: 0, count: n * 4)
        for yy in 0..<h {
            for xx in 0..<w {
                let i = yy * w + xx
                let o = i * 4
                if inside[i] {
                    let border = xx == 0 || yy == 0 || xx == w - 1 || yy == h - 1
                    let outline = !border && (!inside[i - 1] || !inside[i + 1] || !inside[i - w] || !inside[i + w])
                    if outline {
                        out[o] = 240; out[o + 1] = 240; out[o + 2] = 240; out[o + 3] = 240 // premultiplied white
                    } else {
                        // Diagonal hatching, like the in-focus view of depth-of-field apps.
                        let a: Float = (xx + yy) / 6 % 2 == 0 ? 0.62 : 0.32
                        out[o] = UInt8(40 * a); out[o + 1] = UInt8(230 * a); out[o + 2] = UInt8(90 * a); out[o + 3] = UInt8(255 * a)
                    }
                } else {
                    out[o + 3] = 70 // dim the soft parts
                }
            }
        }
        return FocusArea(overlay: makeImage(out, width: w, height: h), fraction: Double(count) / Double(n))
    }
}
