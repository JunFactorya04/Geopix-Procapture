import Foundation

/// Source to reference transform, in upright preview pixel coordinates.
struct AstroPose {
    typealias V = SIMD2<Double>
    var c = 1.0, s = 0.0
    var t = V.zero
    var matches = 0, rms = 0.0
    func apply(_ p: V) -> V { V(c*p.x-s*p.y,s*p.x+c*p.y)+t }
    static func norm(_ p: V) -> Double { p.x*p.x+p.y*p.y }
    static func solve(_ input:[V], _ reference:[V], width:Double) -> Self? {
        let a = Array(input.prefix(32)), b = Array(reference.prefix(32))
        guard min(a.count,b.count)>=5 else { return nil }
        let radius = max(1.6,width/800)
        func pairs(_ pose:Self) -> [(V,V)] {
            var used: UInt64 = 0
            var out = [(V,V)]()
            for x in a {
                let target = pose.apply(x)
                var best = radius*radius, index = -1
                for i in b.indices where used & (1 << i) == 0 {
                    let d = norm(b[i]-target)
                    if d < best { best=d; index=i }
                }
                if index >= 0 { used |= 1 << index; out.append((x,b[index])) }
            }
            return out
        }
        var winner = [(V,V)](), loss = Double.infinity
        for i in 0..<min(14,a.count) {
            for j in (i+1)..<min(18,a.count) {
                let u = a[j]-a[i], len = sqrt(norm(u))
                if len < width*0.08 { continue }
                for x in b.prefix(22) {
                    for y in b {
                        let v=y-x, l=sqrt(norm(v))
                        if abs(l-len)>radius*2 || l==0 { continue }
                        let c=(u.x*v.x+u.y*v.y)/(len*l)
                        if c < 0.978 { continue }
                        var pose=Self(c:c,s:(u.x*v.y-u.y*v.x)/(len*l))
                        pose.t=x-pose.apply(a[i])
                        let set=pairs(pose)
                        guard set.count>=max(5,winner.count) else { continue }
                        let err=set.reduce(0.0) { $0+norm(pose.apply($1.0)-$1.1) }
                        if set.count>winner.count || err<loss { winner=set; loss=err }
                    }
                }
            }
        }
        var pose=Self()
        for _ in 0..<3 {
            guard winner.count>=max(5,min(a.count,b.count)/3) else { return nil }
            let n=Double(winner.count)
            let m=winner.reduce(V.zero){$0+$1.0}/n, r=winner.reduce(V.zero){$0+$1.1}/n
            var dot=0.0, cross=0.0
            for (x,y) in winner {
                let u=x-m,v=y-r
                dot += u.x*v.x+u.y*v.y
                cross += u.x*v.y-u.y*v.x
            }
            let length=hypot(dot,cross)
            guard length>0 else { return nil }
            pose=Self(c:dot/length,s:cross/length)
            pose.t=r-pose.apply(m)
            winner=pairs(pose)
        }
        pose.matches=winner.count
        guard winner.count>=max(5,min(a.count,b.count)/3), pose.c>=0.978 else { return nil }
        pose.rms=sqrt(winner.reduce(0.0){$0+norm(pose.apply($1.0)-$1.1)}/Double(winner.count))
        return pose.rms <= radius*0.65 ? pose : nil
    }
}

enum AstroStack {
    typealias Pixel = SIMD4<Float16>

    /// Only penalize unusually soft frames. Unknown measurements stay neutral.
    static func sharpnessWeights(_ hfd: [Double?]) -> [Float] {
        let good = hfd.compactMap { $0 }.filter { $0.isFinite && $0 > 0 }.sorted()
        guard good.count >= 3 else { return Array(repeating: 1, count: hfd.count) }
        let centre = (good[(good.count-1)/2] + good[good.count/2]) / 2
        return hfd.map { value in
            guard let value, value.isFinite, value > centre * 1.1 else { return 1 }
            let ratio = centre * 1.1 / value
            return Float(max(0.25, ratio * ratio))
        }
    }
    enum Failure: Error { case invalidInput, shortRead }
    /// Aligned linear RGBA half-float strips. Transparent edges never vote.
    static func reduce(_ planes:[[Pixel]], weights:[Float]) throws -> [Pixel] {
        guard let n=planes.first?.count, weights.count==planes.count,
              weights.allSatisfy({$0.isFinite && $0>0}),planes.allSatisfy({$0.count==n}) else { throw Failure.invalidInput }
        var out=[Pixel](repeating:.zero,count:n)
        var lum=[Float](repeating:0,count:planes.count), sorted=lum
        func median(_ k:Int) -> Float {
            for j in 1..<k {
                var h=j
                let v=sorted[j]
                while h>0 && sorted[h-1]>v { sorted[h]=sorted[h-1];h-=1 }
                sorted[h]=v
            }
            return (sorted[(k-1)/2]+sorted[k/2])*0.5
        }
        for i in 0..<n {
            if i%16384==0 { try Task.checkCancellation() }
            var k=0
            for j in planes.indices {
                let p=planes[j][i]
                let y=Float(p.x)*0.2126+Float(p.y)*0.7152+Float(p.z)*0.0722
                lum[j] = .nan
                if p.w>0.999 && y.isFinite { lum[j]=y; sorted[k]=y; k+=1 }
            }
            guard k>0 else { continue }
            var centre:Float=0, gate=Float.infinity
            if k>=5 {
                centre=median(k)
                for j in 0..<k { sorted[j]=abs(sorted[j]-centre) }
                gate=max(0.001,5.2*median(k))
            }
            var total:Float=0, rgb=SIMD3<Float>.zero
            for j in planes.indices where abs(lum[j]-centre)<=gate {
                let p=planes[j][i]
                rgb += SIMD3(Float(p.x),Float(p.y),Float(p.z))*weights[j]
                total += weights[j]
            }
            if total>0 {
                rgb /= total
                out[i]=Pixel(Float16(rgb.x),Float16(rgb.y),Float16(rgb.z),1)
            }
        }
        return out
    }
    static func combine(files:[URL],weights:[Float],width:Int,height:Int,
                        emit:([Pixel],Int,Int)throws->Void) throws {
        guard width>0,height>0,(2...32).contains(files.count) else { throw Failure.invalidInput }
        var readers=[FileHandle]()
        defer { for r in readers { try? r.close() } }
        for f in files { readers.append(try FileHandle(forReadingFrom:f)) }
        let rows=max(1,min(128,16_777_216/(files.count*width*8)))
        for y in stride(from:0,to:height,by:rows) {
            try Task.checkCancellation()
            let h=min(rows,height-y), count=h*width
            var planes=[[Pixel]]()
            for reader in readers {
                guard let bytes=try reader.read(upToCount:count*8),bytes.count==count*8 else { throw Failure.shortRead }
                var plane=[Pixel](repeating:.zero,count:count)
                _ = plane.withUnsafeMutableBytes { bytes.copyBytes(to:$0) }
                planes.append(plane)
            }
            try emit(reduce(planes,weights:weights),y,h)
        }
    }
}
