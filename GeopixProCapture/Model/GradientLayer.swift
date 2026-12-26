import Foundation

/// Coordinates from the upper left of the oriented image. Radius is relative to its short edge.
struct GPGradient: Codable, Hashable, Identifiable, Sendable {
    enum Shape: String, Codable, Sendable { case linear = "Linear", radial = "Radial" }
    var id = UUID()
    var shape: Shape
    var x = 0.5, y = 0.5
    var angle = 90.0, radius = 0.22, feather = 0.7
    var opacity = 100.0, ev = 0.0, saturation = 0.0, contrast = 0.0, warmth = 0.0
    var inverted = false, enabled = true
    #if !GEOMETRY_ONLY
    var extra: [String:Double]?
    var grade: ImportedColor?
    var colors: ColorMix?
    #endif

    func handles(_ size: CGSize) -> [CGPoint] {
        let cx = x * size.width, cy = y * size.height
        let r = radius * min(size.width, size.height)
        let a = angle * Double.pi / 180
        return [0.0, 1, -1].map { k in CGPoint(x: cx + k*r*cos(a), y: cy + k*r*sin(a)) }
    }

    mutating func drag(_ index: Int, to p: CGPoint, size: CGSize) {
        guard min(size.width,size.height) > 0 else { return }
        if index == 0 {
            x = min(1,max(0,p.x / size.width))
            y = min(1,max(0,p.y / size.height))
        } else {
            let dx = p.x - size.width*x, dy = p.y - size.height*y
            guard hypot(dx,dy) > 1 else { return }
            radius = min(1.5,max(0.04,hypot(dx,dy)/min(size.width,size.height)))
            angle = atan2(dy,dx)*180/Double.pi + (index == 2 ? 180 : 0)
            if angle > 180 { angle -= 360 }
        }
    }
}

#if canImport(CoreImage) && !LAYER_TEST && !GEOMETRY_ONLY
import CoreImage

extension GPGradient {
    func mask(_ rect: CGRect) -> CIImage {
        let p = handles(rect.size)
        func point(_ i: Int) -> CIVector {
            CIVector(x: rect.minX + p[i].x, y: rect.maxY - p[i].y)
        }
        let full = CGFloat(min(100,max(0,opacity))/100)
        let white = CIColor(red:full,green:full,blue:full), black = CIColor(red:0,green:0,blue:0)
        let filter = CIFilter(name: shape == .linear ? "CILinearGradient" : "CIRadialGradient")!
        filter.setValue(inverted ? black : white, forKey:"inputColor0")
        filter.setValue(inverted ? white : black, forKey:"inputColor1")
        if shape == .linear {
            filter.setValue(point(2), forKey:"inputPoint0")
            filter.setValue(point(1), forKey:"inputPoint1")
        } else {
            let r = radius * min(rect.width, rect.height)
            filter.setValue(point(0), forKey:"inputCenter")
            filter.setValue(r*(1-feather), forKey:"inputRadius0")
            filter.setValue(r, forKey:"inputRadius1")
        }
        return filter.outputImage!.cropped(to:rect)
    }

    func apply(_ image: CIImage, shrink: CGFloat = 1) -> CIImage {
        guard enabled, opacity > 0 else { return image }
        let local = settings
        guard !local.isNeutral else { return image }
        // The constructed recipe contains no nested masks. Blend once after all local edits.
        let result = PhotoRenderer.apply(local,to:image,cube:nil,shrink:shrink)
        return result.applyingFilter("CIBlendWithMask", parameters:[
            kCIInputBackgroundImageKey:image,"inputMaskImage":mask(image.extent)])
    }
}
#endif

#if !GEOMETRY_ONLY
/// A local edit only stores adjustments, never another layer, frame, look or camera state.
extension GPGradient {
    var settings: PhotoRecipe {
        get {
            var r = PhotoRecipe()
            r.exposure = ev
            r.temperature = warmth
            r.contrast = contrast
            r.saturation = saturation
            for c in EditControl.allCases where c != .strength && c != .grain {
                if let v = extra?[c.rawValue] { r[keyPath:c.keyPath] = v }
            }
            r.imported = grade
            r.mix = colors
            return r
        }
        set {
            ev = newValue.exposure
            warmth = newValue.temperature
            contrast = newValue.contrast
            saturation = newValue.saturation
            grade = newValue.imported
            colors = newValue.mix
            var values = [String:Double]()
            for c in EditControl.allCases {
                switch c {
                case .exposure, .temperature, .contrast, .saturation, .strength, .grain: continue
                default:
                    let v = newValue[keyPath:c.keyPath]
                    if v != c.neutral { values[c.rawValue] = v }
                }
            }
            extra = values.isEmpty ? nil : values
        }
    }
}

extension PhotoRecipe {
    /// Missing IDs can occur during undo. Never redirect a stale write to the global image.
    mutating func changeTarget(_ id: UUID?, _ change: (inout PhotoRecipe) -> Void) {
        guard let id else { change(&self); return }
        guard let i = gradients.firstIndex(where: { $0.id == id }) else { return }
        var local = gradients[i].settings
        change(&local)
        gradients[i].settings = local
    }
}
#endif
