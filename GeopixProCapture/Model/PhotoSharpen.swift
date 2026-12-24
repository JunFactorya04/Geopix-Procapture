import Accelerate
import CoreImage
import ImageIO

/// Sharpening that takes lens and sensor blur back instead of drawing lines along edges: Richardson-Lucy
/// deconvolution of the brightness in linear light, the published method behind the "capture sharpening"
/// of RAW developers. Two limits keep it natural: flat areas (noise, skin, sky) stay as they are, and no
/// pixel goes beyond its neighbours by more than a trace, so there are no white halos.
enum Deconvolution {
    static func apply(to input: CIImage, amount: Double, radius: Double, masking: Double) -> CIImage {
        let whole = input.extent
        guard amount > 0, !whole.isInfinite, !whole.isEmpty else { return input }
        // Less than this is not a blur a pixel grid can show (small previews of a large photo).
        var arguments: [String: Any] = ["amount": min(1, amount), "radius": min(3, max(0.6, radius)),
                                        "masking": min(1, max(0, masking)), "whole": CIVector(cgRect: whole)]
        // In squares: one pass over a 33 MP photo would need more than 1 GB.
        let side: CGFloat = 1536
        var result: CIImage?
        for y in stride(from: whole.minY, to: whole.maxY, by: side) {
            for x in stride(from: whole.minX, to: whole.maxX, by: side) {
                let tile = CGRect(x: x, y: y, width: side, height: side).intersection(whole)
                arguments["tile"] = CIVector(cgRect: tile)
                guard let done = try? DeconvolutionKernel.apply(withExtent: tile, inputs: [input], arguments: arguments) else { return input }
                result = result.map { done.composited(over: $0) } ?? done
            }
        }
        return result?.cropped(to: whole) ?? input
    }

    /// Pixels around a tile that still change its result.
    static func margin(_ radius: Double) -> Int { Int((8 * radius).rounded(.up)) + 6 }

    /// Gain per pixel for a plane of linear brightness.
    static func gains(_ light: [Float], width w: Int, height h: Int, radius: Double, masking: Double) -> [Float] {
        let n = w * h
        guard n > 0, light.count == n else { return [Float](repeating: 1, count: max(0, n)) }
        let y = light.map { max($0, 1e-5) }
        let kernel = gaussian(radius)
        var sharp = y
        for _ in 0..<10 {
            let seen = blur(sharp, w, h, kernel)
            var ratio = [Float](repeating: 0, count: n)
            vDSP_vdiv(seen, 1, y, 1, &ratio, 1, vDSP_Length(n))
            let back = blur(ratio, w, h, kernel)
            var next = [Float](repeating: 0, count: n)
            vDSP_vmul(sharp, 1, back, 1, &next, 1, vDSP_Length(n))
            var floor: Float = 1e-6
            vDSP_vthr(next, 1, &floor, &sharp, 1, vDSP_Length(n))
        }
        let (low, high, contrast) = surroundings(y, w, h)
        let threshold = Float(0.002 + maskingRange * masking)
        var gain = [Float](repeating: 1, count: n)
        for i in 0..<n {
            let t = min(1, max(0, contrast[i] / threshold - 0.5))
            let mask = t * t * (3 - 2 * t)
            let kept = max(0, min(high[i] + 0.02, max(low[i] - 0.02, sharp[i].squareRoot())))
            gain[i] = 1 + mask * (kept * kept / y[i] - 1)
        }
        return gain
    }

    /// Contrast below which nothing is sharpened, with Masking at 100.
    private static let maskingRange = 0.12

    /// Darkest and brightest neighbour and their smoothed difference, in square-root light, close to what
    /// the eye sees.
    private static func surroundings(_ y: [Float], _ w: Int, _ h: Int) -> (low: [Float], high: [Float], contrast: [Float]) {
        let root = vForce.sqrt(y)
        let low = extreme(root, w, h, vDSP_vmin), high = extreme(root, w, h, vDSP_vmax)
        return (low, high, blur(vDSP.subtract(high, low), w, h, gaussian(1.5)))
    }

    // MARK: Automatic values

    /// What one piece of a photo tells: the blur at its edges (nil when it has few) and the contrast of
    /// its calm areas, which is mostly noise.
    struct Measure: Equatable, Sendable {
        var blur: Double?
        var noise: Double
    }

    /// An edge that is blurred once more loses the more steepness the sharper it was; the ratio gives its
    /// blur without knowing its contrast.
    static func measure(_ light: [Float], width w: Int, height h: Int) -> Measure {
        guard w > 8, h > 8, light.count == w * h else { return Measure(blur: nil, noise: 0) }
        let y = light.map { max($0, 1e-5) }
        let soft = blur(y, w, h, gaussian(1))
        var found = [Float]()
        for step in [1, w] {
            for row in 3..<h - 3 {
                for x in 3..<w - 3 {
                    let i = row * w + x
                    let here = abs(y[i + step] - y[i - step])
                    guard here > 0.06 else { continue }
                    let ahead = abs(y[i + 2 * step] - y[i]), back = abs(y[i] - y[i - 2 * step])
                    guard here >= back, here > ahead else { continue }
                    let ratio = here / max(1e-6, abs(soft[i + step] - soft[i - step]))
                    found.append(ratio > 1.02 ? 1 / (ratio * ratio - 1).squareRoot() : 5)
                }
            }
        }
        let calm = surroundings(y, w, h).contrast.sorted()
        found.sort()
        return Measure(blur: found.count >= 50 ? Double(found[found.count * 2 / 5]) : nil, noise: Double(calm[calm.count / 4]))
    }

    /// Radius of the sharpest parts (the rest may be out of focus on purpose), and a mask that leaves the
    /// photo's own noise alone. The ISO only bounds the mask, so that a photo full of texture taken at a
    /// low ISO is not held back.
    static func settings(_ parts: [Measure], iso: Int?) -> (radius: Double, masking: Double) {
        let blurs = parts.compactMap(\.blur).sorted()
        let radius = blurs.isEmpty ? 1 : min(2, max(0.5, blurs[blurs.count / 4]))
        let noises = parts.map(\.noise).sorted()
        let noise = noises.isEmpty ? 0 : noises[noises.count / 4]
        let limit: Double
        switch iso ?? 800 {
        case ...400: limit = 0.25
        case ...1600: limit = 0.5
        default: limit = 1
        }
        let masking = min(limit, max(0, (2.6 * noise - 0.002) / maskingRange))
        return ((radius * 10).rounded() / 10, (masking * 50).rounded() * 2)
    }

    /// Reads 25 pieces of the full-size photo.
    static func settings(for url: URL, raw: Bool, develop: RawDevelopment) -> (radius: Double, masking: Double)? {
        guard let photo = PhotoRenderer.source(url, raw: raw, maxPixels: nil, develop: develop),
              let linear = CGColorSpace(name: CGColorSpace.linearSRGB) else { return nil }
        let whole = photo.extent
        let side = min(256, Int(whole.width) / 2, Int(whole.height) / 2)
        guard side > 32 else { return nil }
        var parts = [Measure]()
        for row in 0..<5 {
            for column in 0..<5 {
                let x = (whole.minX + (whole.width - CGFloat(side)) * CGFloat(column) / 4).rounded(.down)
                let y = (whole.minY + (whole.height - CGFloat(side)) * CGFloat(row) / 4).rounded(.down)
                var pixels = [Float](repeating: 0, count: side * side * 4)
                PhotoRenderer.context.render(photo, toBitmap: &pixels, rowBytes: side * 16,
                                             bounds: CGRect(x: x, y: y, width: CGFloat(side), height: CGFloat(side)),
                                             format: .RGBAf, colorSpace: linear)
                var light = [Float](repeating: 0, count: side * side)
                for i in 0..<side * side {
                    var sum: Float = 0.2126 * pixels[i * 4]
                    sum += 0.7152 * pixels[i * 4 + 1]
                    sum += 0.0722 * pixels[i * 4 + 2]
                    light[i] = sum
                }
                parts.append(measure(light, width: side, height: side))
            }
        }
        var iso: Int?
        if let file = CGImageSourceCreateWithURL(url as CFURL, nil),
           let all = CGImageSourceCopyPropertiesAtIndex(file, 0, nil) as? [CFString: Any],
           let exif = all[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            iso = (exif[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first
        }
        return settings(parts, iso: iso)
    }

    private static func gaussian(_ sigma: Double) -> [Float] {
        let reach = max(1, Int((3 * sigma).rounded()))
        let raw = (-reach...reach).map { exp(-Double($0 * $0) / (2 * sigma * sigma)) }
        let sum = raw.reduce(0, +)
        return raw.map { Float($0 / sum) }
    }

    /// Separable blur; the border repeats its last pixel.
    private static func blur(_ plane: [Float], _ w: Int, _ h: Int, _ kernel: [Float]) -> [Float] {
        let reach = kernel.count / 2
        var across = [Float](repeating: 0, count: w * h)
        var line = [Float](repeating: 0, count: w + 2 * reach)
        for y in 0..<h {
            let row = y * w
            for x in 0..<reach {
                line[x] = plane[row]
                line[w + reach + x] = plane[row + w - 1]
            }
            line.replaceSubrange(reach..<reach + w, with: plane[row..<row + w])
            across.withUnsafeMutableBufferPointer { out in
                vDSP_conv(line, 1, kernel, 1, out.baseAddress! + row, 1, vDSP_Length(w), vDSP_Length(kernel.count))
            }
        }
        var result = [Float](repeating: 0, count: w * h)
        across.withUnsafeBufferPointer { from in
            result.withUnsafeMutableBufferPointer { to in
                for y in 0..<h {
                    let out = to.baseAddress! + y * w
                    for k in 0..<kernel.count {
                        let source = min(h - 1, max(0, y + k - reach))
                        var weight = kernel[k]
                        vDSP_vsma(from.baseAddress! + source * w, 1, &weight, out, 1, out, 1, vDSP_Length(w))
                    }
                }
            }
        }
        return result
    }

    private typealias Pick = (UnsafePointer<Float>, vDSP_Stride, UnsafePointer<Float>, vDSP_Stride,
                              UnsafeMutablePointer<Float>, vDSP_Stride, vDSP_Length) -> Void

    /// Smallest or largest value of the 3 × 3 pixels around each pixel.
    private static func extreme(_ plane: [Float], _ w: Int, _ h: Int, _ pick: Pick) -> [Float] {
        var across = plane
        plane.withUnsafeBufferPointer { from in
            across.withUnsafeMutableBufferPointer { to in
                for y in 0..<h where w > 1 {
                    let a = from.baseAddress! + y * w, out = to.baseAddress! + y * w
                    pick(a, 1, a + 1, 1, out, 1, vDSP_Length(w - 1))
                    pick(out + 1, 1, a, 1, out + 1, 1, vDSP_Length(w - 1))
                }
            }
        }
        var result = across
        across.withUnsafeBufferPointer { from in
            result.withUnsafeMutableBufferPointer { to in
                for y in 0..<h {
                    let out = to.baseAddress! + y * w
                    for other in [y - 1, y + 1] where other >= 0 && other < h {
                        pick(out, 1, from.baseAddress! + other * w, 1, out, 1, vDSP_Length(w))
                    }
                }
            }
        }
        return result
    }
}

/// Runs the sharpening on the pixels Core Image hands over, with enough margin that tiles meet unseen.
final class DeconvolutionKernel: CIImageProcessorKernel {
    override class var outputFormat: CIFormat { .RGBAf }
    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAf }

    override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect {
        let margin = CGFloat(Deconvolution.margin(arguments?["radius"] as? Double ?? 1))
        let wanted = outputRect.insetBy(dx: -margin, dy: -margin)
        // Nothing beyond the photo is asked for: the blur repeats its edge pixels itself.
        guard let whole = (arguments?["whole"] as? CIVector)?.cgRectValue else { return wanted }
        return wanted.intersection(whole.integral)
    }

    override class func process(with inputs: [CIImageProcessorInput]?, arguments: [String: Any]?,
                                output: CIImageProcessorOutput) throws {
        guard let input = inputs?.first else { return }
        let amount = Float(arguments?["amount"] as? Double ?? 0)
        let w = Int(input.region.width), h = Int(input.region.height)
        let wide = Int(output.region.width), tall = Int(output.region.height)
        let dx = Int(output.region.minX - input.region.minX), dy = Int(input.region.maxY - output.region.maxY)
        guard dx >= 0, dy >= 0, dx + wide <= w, dy + tall <= h else { return }
        var light = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            let row = (input.baseAddress + y * input.bytesPerRow).assumingMemoryBound(to: Float.self)
            for x in 0..<w {
                let pixel = row + x * 4
                var sum: Float = 0.2126 * pixel[0]
                sum += 0.7152 * pixel[1]
                sum += 0.0722 * pixel[2]
                light[y * w + x] = sum
            }
        }
        let gain = Deconvolution.gains(light, width: w, height: h, radius: arguments?["radius"] as? Double ?? 1,
                                       masking: arguments?["masking"] as? Double ?? 0)
        // Core Image can ask for a border around the tile and stretches it over everything beyond; it has to
        // be clear, or it covers the tile beside it.
        let region = output.region
        let tile = ((arguments?["tile"] as? CIVector)?.cgRectValue ?? region).integral.intersection(region)
        guard !tile.isEmpty else { return }
        let columns = Int(tile.minX - region.minX)..<Int(tile.maxX - region.minX)
        let rows = Int(region.maxY - tile.maxY)..<Int(region.maxY - tile.minY)
        for y in 0..<tall {
            let from = (input.baseAddress + (y + dy) * input.bytesPerRow).assumingMemoryBound(to: Float.self) + dx * 4
            let to = (output.baseAddress + y * output.bytesPerRow).assumingMemoryBound(to: Float.self)
            for x in 0..<wide {
                guard rows.contains(y), columns.contains(x) else {
                    for c in 0..<4 { to[x * 4 + c] = 0 }
                    continue
                }
                let g = 1 + amount * (gain[(y + dy) * w + x + dx] - 1)
                to[x * 4] = from[x * 4] * g
                to[x * 4 + 1] = from[x * 4 + 1] * g
                to[x * 4 + 2] = from[x * 4 + 2] * g
                to[x * 4 + 3] = from[x * 4 + 3]
            }
        }
    }
}
