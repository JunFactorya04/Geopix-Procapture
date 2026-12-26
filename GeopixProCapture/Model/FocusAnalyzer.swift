import Accelerate
import CoreGraphics
import Foundation

/// Image analysis behind the manual-focus assists, done on the phone from live-view frames with
/// Apple's Accelerate (vImage + vDSP), so it works the same for every camera brand:
/// - focus peaking: Sobel edge strength, keeping only the strongest edges (adaptive threshold);
/// - focus score: Tenengrad (mean squared Sobel magnitude) inside the focus frame;
/// - zebra: stripes on near-clipped highlights;
/// - RGB + luminance histograms and clipping percentages.
enum FocusAnalyzer {
    struct Options: Sendable {
        var peaking = true
        /// Fraction of the strongest edges to paint: low 0.04, mid 0.08, high 0.14.
        var peakingFraction: Float = 0.08
        var peakingRGB: (UInt8, UInt8, UInt8) = (255, 40, 40)
        var zebra = false
        /// Luminance (0…1) at or above which zebra stripes are drawn.
        var zebraLevel: Float = 0.95
        /// Focus-frame region in unit coordinates (0…1, origin top-left).
        var region = CGRect(x: 0.42, y: 0.43, width: 0.16, height: 0.24)
        var maxWidth = 400
    }

    struct Result: @unchecked Sendable {
        let width: Int
        let height: Int
        /// Coloured peaking and zebra pixels on transparent, at analysis size; nil when both are off.
        let overlay: CGImage?
        let peakingPixels: Int
        let zebraPixels: Int
        /// Tenengrad sharpness in the focus region. Only comparable within one scene.
        let score: Double
        let histogram: Histogram
        let vector: Vectorscope
    }

    /// How often each colour appears: Cb to the right, Cr up, neutral in the middle.
    struct Vectorscope: Equatable, Sendable {
        static let side = 32
        /// Magnifies the middle, where most scenes are.
        static let gain: Float = 1.5
        /// 0…1, row 0 at the top.
        var cells = [Float](repeating: 0, count: side * side)
    }

    struct Histogram: Equatable, Sendable {
        static let bins = 64
        /// Fraction of pixels per bin (each channel sums to 1).
        var luma = [Float](repeating: 0, count: bins)
        var red = [Float](repeating: 0, count: bins)
        var green = [Float](repeating: 0, count: bins)
        var blue = [Float](repeating: 0, count: bins)
        /// Fraction of pixels that are nearly black / nearly white.
        var shadowsClipped: Float = 0
        var highlightsClipped: Float = 0
    }

    static let sobelX: [Float] = [-1, 0, 1, -2, 0, 2, -1, 0, 1]
    static let sobelY: [Float] = [-1, -2, -1, 0, 0, 0, 1, 2, 1]
    /// Edges weaker than this never count as sharp, so a fully blurred frame shows no peaking.
    static let edgeFloor: Float = 0.18

    static func analyze(_ image: CGImage, options: Options = Options()) -> Result? {
        let scale = min(1, Double(options.maxWidth) / Double(max(image.width, 1)))
        let w = max(8, Int((Double(image.width) * scale).rounded()))
        let h = max(8, Int((Double(image.height) * scale).rounded()))
        let n = w * h

        // 1. Downscale into RGBA8 (row 0 = top of the image).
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

        // 2. Luminance plane and histograms.
        var luma = [Float](repeating: 0, count: n)
        var hist = Histogram()
        let bins = Histogram.bins
        var dark = 0, bright = 0
        // Explicit types throughout: Xcode 26.3's type checker times out on the inferred version.
        rgba.withUnsafeBufferPointer { (px: UnsafeBufferPointer<UInt8>) -> Void in
            luma.withUnsafeMutableBufferPointer { (y: inout UnsafeMutableBufferPointer<Float>) -> Void in
                let fbins = Float(bins)
                for i in 0..<n {
                    let r: Int = Int(px[i * 4])
                    let g: Int = Int(px[i * 4 + 1])
                    let b: Int = Int(px[i * 4 + 2])
                    var l: Float = 0.2126 * Float(r)
                    l += 0.7152 * Float(g)
                    l += 0.0722 * Float(b)
                    l /= 255
                    y[i] = l
                    hist.red[r * bins / 256] += 1
                    hist.green[g * bins / 256] += 1
                    hist.blue[b * bins / 256] += 1
                    let lb: Int = min(bins - 1, Int(l * fbins))
                    hist.luma[lb] += 1
                    if l <= 0.02 { dark += 1 } else if l >= 0.98 { bright += 1 }
                }
            }
        }
        let inv = 1 / Float(n)
        hist.luma = vDSP.multiply(inv, hist.luma)
        hist.red = vDSP.multiply(inv, hist.red)
        hist.green = vDSP.multiply(inv, hist.green)
        hist.blue = vDSP.multiply(inv, hist.blue)
        hist.shadowsClipped = Float(dark) * inv
        hist.highlightsClipped = Float(bright) * inv

        let vector = vectorscope(rgba, width: w, height: h)

        // 3. Sobel gradients with vImage, magnitude with vDSP.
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

        // 4. Focus score: Tenengrad in the focus region.
        let rx0 = max(0, min(w - 1, Int(options.region.minX * CGFloat(w))))
        let ry0 = max(0, min(h - 1, Int(options.region.minY * CGFloat(h))))
        let rx1 = max(rx0 + 1, min(w, Int(options.region.maxX * CGFloat(w))))
        let ry1 = max(ry0 + 1, min(h, Int(options.region.maxY * CGFloat(h))))
        var sum: Double = 0
        for yy in ry0..<ry1 {
            for xx in rx0..<rx1 {
                let m = Double(mag[yy * w + xx])
                sum += m * m
            }
        }
        let score = sum / Double((rx1 - rx0) * (ry1 - ry0))

        // 5. Peaking threshold: keep the strongest `peakingFraction` of edges, never below the floor.
        let threshold = max(edgeFloor, percentile(mag, keepTop: options.peakingFraction))

        // 6. Overlay: peaking colour wins over zebra stripes.
        var peakingPixels = 0, zebraPixels = 0
        var overlay: CGImage?
        if options.peaking || options.zebra {
            var out = [UInt8](repeating: 0, count: n * 4)
            let (pr, pg, pb) = options.peakingRGB
            for yy in 0..<h {
                for xx in 0..<w {
                    let i = yy * w + xx
                    if options.peaking && mag[i] >= threshold {
                        out[i * 4] = pr; out[i * 4 + 1] = pg; out[i * 4 + 2] = pb; out[i * 4 + 3] = 255
                        peakingPixels += 1
                    } else if options.zebra && luma[i] >= options.zebraLevel {
                        zebraPixels += 1
                        if (xx + yy) / 3 % 2 == 0 {
                            out[i * 4] = 230; out[i * 4 + 1] = 230; out[i * 4 + 2] = 230; out[i * 4 + 3] = 230
                        } else {
                            out[i * 4 + 3] = 140
                        }
                    }
                }
            }
            overlay = makeImage(out, width: w, height: h)
        }

        return Result(width: w, height: h, overlay: overlay, peakingPixels: peakingPixels, zebraPixels: zebraPixels,
                      score: score, histogram: hist, vector: vector)
    }

    /// Every third pixel of every third row is plenty for a small scope.
    private static func vectorscope(_ rgba: [UInt8], width w: Int, height h: Int) -> Vectorscope {
        let side: Int = Vectorscope.side
        let half: Float = Float(side) / 2
        let scale: Float = Vectorscope.gain * Float(side) / 255
        var counts = [Float](repeating: 0, count: side * side)
        rgba.withUnsafeBufferPointer { (px: UnsafeBufferPointer<UInt8>) -> Void in
            for yy in stride(from: 0, to: h, by: 3) {
                for xx in stride(from: 0, to: w, by: 3) {
                    let i: Int = (yy * w + xx) * 4
                    let r: Float = Float(px[i])
                    let g: Float = Float(px[i + 1])
                    let b: Float = Float(px[i + 2])
                    var cb: Float = -0.1146 * r
                    cb -= 0.3854 * g
                    cb += 0.5 * b
                    var cr: Float = 0.5 * r
                    cr -= 0.4542 * g
                    cr -= 0.0458 * b
                    let col: Int = min(side - 1, max(0, Int(half + cb * scale)))
                    let row: Int = min(side - 1, max(0, Int(half - cr * scale)))
                    counts[row * side + col] += 1
                }
            }
        }
        let top: Float = max(1, counts.max() ?? 1)
        var scope = Vectorscope()
        for i in counts.indices where counts[i] > 0 { scope.cells[i] = (counts[i] / top).squareRoot() }
        return scope
    }

    /// Value above which the top `keepTop` fraction of magnitudes lie (512-bin histogram over 0…4).
    static func percentile(_ values: [Float], keepTop: Float) -> Float {
        let binCount = 512, maxValue: Float = 4
        var counts = [Int](repeating: 0, count: binCount)
        for v in values { counts[min(binCount - 1, max(0, Int(v / maxValue * Float(binCount))))] += 1 }
        let target = Int(Float(values.count) * keepTop)
        var seen = 0
        for b in stride(from: binCount - 1, through: 0, by: -1) {
            seen += counts[b]
            if seen >= target { return Float(b) / Float(binCount) * maxValue }
        }
        return 0
    }

    static func makeImage(_ rgba: [UInt8], width: Int, height: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
