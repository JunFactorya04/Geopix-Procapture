import Foundation

struct CreateIssue: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Top-left pixel coordinates, linear RGB, alpha one. No dependency on camera SDKs.
struct CreatePixels: Sendable {
    typealias P = SIMD4<Float>
    let w: Int, h: Int
    var data: [P]
    init(_ width: Int, _ height: Int) {
        w = width; h = height
        data = Array(repeating: P(0,0,0,1), count: w*h)
    }
    static func light(_ p: P) -> Float { p.x*0.2126 + p.y*0.7152 + p.z*0.0722 }
    func stars(_ horizon: Double) -> [SIMD2<Double>] {
        starField(horizon).points
    }
    func starField(_ horizon: Double) -> (points: [SIMD2<Double>], hfd: Double?) {
        let rows = min(h,Int(Double(h)*horizon))
        let grey = data.prefix(w*rows).map { UInt8(clamping: Int(sqrt(max(0,min(1,Self.light($0))))*255)) }
        let points = StarMeter.stars(in: GreyImage(width:w,height:rows,pixels:grey),limit:45)
        return (points.map { SIMD2<Double>($0.x,$0.y) },StarMeter.fieldSize(points))
    }

    /// Consensus over candidate translations with unique matches.
    static func drift(_ ref: [SIMD2<Double>], _ frame: [SIMD2<Double>], limit: Double) throws -> SIMD2<Double> {
        var best = [SIMD2<Double>]()
        for a in ref.prefix(20) {
            for b in frame.prefix(24) {
                let shift = b-a
                if max(abs(shift.x),abs(shift.y)) > limit { continue }
                var offsets = [SIMD2<Double>]()
                var used = Set<Int>()
                for x in ref {
                    for (i,y) in frame.enumerated() {
                        let d = y-x-shift
                        if d.x*d.x+d.y*d.y < 2.25 && used.insert(i).inserted {
                            offsets.append(y-x); break
                        }
                    }
                }
                if offsets.count > best.count { best = offsets }
            }
        }
        guard best.count >= max(4,min(ref.count,frame.count)/5) else {
            throw CreateIssue("Too few matching stars. Try a shorter sequence or adjust the sky area.")
        }
        return best.reduce(.zero,+) / Double(best.count)
    }
    func sample(_ x: Double, _ y: Double) -> P? {
        guard x >= 0, x <= Double(w-1), y >= 0, y <= Double(h-1) else { return nil }
        let i = Int(x), j = Int(y), k = min(i+1,w-1), l = min(j+1,h-1)
        let fx = Float(x-Double(i)), fy = Float(y-Double(j))
        let a = data[j*w+i]*(1-fx) + data[j*w+k]*fx
        let b = data[l*w+i]*(1-fx) + data[l*w+k]*fx
        return a*(1-fy)+b*fy
    }
    mutating func addSky(_ next: Self, shift: SIMD2<Double>, horizon: Double, count: Int) throws {
        let factor = 1/Float(count)
        for y in 0..<h {
            if y%64 == 0 { try Task.checkCancellation() }
            let sky = horizon >= 1 ? Float(1) : Float(min(1,max(0,(horizon-Double(y)/Double(h))*60)))
            for x in 0..<w {
                let i = y*w+x
                let land = next.data[i]
                let skyPixel = next.sample(Double(x)+shift.x,Double(y)+shift.y) ?? data[i]
                let value = land*(1-sky)+skyPixel*sky
                data[i] += (value-data[i])*factor
            }
        }
    }

    /// Fixed camera. Keep the full colour of the brightest residual above a local background.
    mutating func trails(_ frame: Self, base: inout Self, count: Int, horizon: Double, decay: Float, threshold: Float) throws {
        let rows = Int(Double(h)*horizon)
        let radius = max(2,w/320)
        for y in 0..<h {
            if y%64 == 0 { try Task.checkCancellation() }
            for x in 0..<w {
                let i = y*w+x, p = frame.data[i]
                var signal = P.zero
                if y < rows {
                    let u = frame.data[y*w+max(0,x-radius)] + frame.data[y*w+min(w-1,x+radius)]
                    let v = frame.data[max(0,y-radius)*w+x] + frame.data[min(h-1,y+radius)*w+x]
                    let diff = p-(u+v)*0.25
                    if Self.light(diff) > threshold {
                        signal = P(max(0,diff.x),max(0,diff.y),max(0,diff.z),0)
                    }
                }
                let bg = p-signal
                base.data[i] += (bg-base.data[i])/Float(count)
                let old = data[i]*decay
                data[i] = Self.light(signal) > Self.light(old) ? signal : old
                data[i].w = 0
            }
        }
    }
    func on(_ base: Self) -> Self {
        var out = Self(w,h)
        for i in data.indices { out.data[i] = data[i]+base.data[i] }
        return out
    }

    /// Planar panorama, left to right. Minimise overlap error near the chosen spacing.
    func spacing(to next: Self, overlap: Double) throws -> Int {
        let centre = Int(Double(w)*(1-overlap))
        var best = centre, cost = Double.infinity
        let step = max(1,w/140)
        func evaluate(_ d: Int) -> Double {
            var error = 0.0, n = 0
            for y in stride(from: 0,to: h,by: max(1,h/48)) {
                for x in stride(from: d,to: w,by: step) {
                    let a = Self.light(data[y*w+x]), b = Self.light(next.data[y*w+x-d])
                    error += Double(abs(a-b)/(0.04+abs(a)+abs(b))); n += 1
                }
            }
            return error/Double(max(1,n))
        }
        let lo = max(1,centre-w/8), hi = min(w-1,centre+w/8)
        for d in stride(from:lo,through:hi,by:step) {
            let c = evaluate(d)
            if c < cost { best = d; cost = c }
        }
        for d in max(lo,best-step)...min(hi,best+step) {
            let c = evaluate(d)
            if c < cost { best = d; cost = c }
        }
        guard cost < 0.26 else { throw CreateIssue("Overlap is weak. Check direction, level and overlap.") }
        return best
    }
    mutating func paste(_ frame: Self, at start: Int, overlap: Int) throws {
        guard start >= 0, start+frame.w <= w, frame.h == h else { throw CreateIssue("Invalid panorama extent.") }
        for y in 0..<h {
            if y%64 == 0 { try Task.checkCancellation() }
            for x in 0..<frame.w {
                let i = y*w+start+x
                let t = min(1,Float(x+1)/Float(overlap+1))
                data[i] += (frame.data[y*frame.w+x]-data[i])*t
            }
        }
    }
}
