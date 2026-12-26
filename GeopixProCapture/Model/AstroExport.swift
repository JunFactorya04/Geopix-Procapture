import Foundation
import CoreImage
import CoreGraphics

extension CreateEngine {
    /// Opt-in for short fixed-tripod sequences. Proxies drive registration only.
    static func astro(_ files:[CreateSource], to url:URL, horizon:Double, preview:Bool,
                      progress:@escaping @Sendable (Double) async -> Void) async throws {
        guard (2...32).contains(files.count) else { throw CreateIssue("Precision Stack accepts 2–32 frames.") }
        let fm=FileManager.default
        let dir=fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:dir,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:dir) }
        let limit: Int? = preview ? 1920 : nil
        let proxy=try read(files[0],limit:1920)
        let field=proxy.starField(horizon)
        let reference=field.points
        var diameters=[field.hfd]
        guard reference.count>=5 else { throw CreateIssue("Need at least five stars in the first frame.") }
        let size=CGSize(width:proxy.w,height:proxy.h)
        var width=0,height=0,planes=[URL]()
        for (index,src) in files.enumerated() {
            try Task.checkCancellation()
            let plane=dir.appendingPathComponent("plane-\(index)")
            // A function of its own, with typed steps: Xcode 26.3 gives up on it as a closure.
            func frame() throws {
                var pose=AstroPose()
                if index>0 {
                    let measured=try read(src,limit:1920,match:size).starField(horizon)
                    diameters.append(measured.hfd)
                    let points=measured.points
                    guard let solved=AstroPose.solve(points,reference,width:size.width) else {
                        throw CreateIssue("Frame \(index+1) failed registration. Remove it or shorten the sequence.")
                    }
                    pose=solved
                }
                guard let source=PhotoRenderer.source(src.url,raw:src.raw,maxPixels:limit) else { throw EditError.unreadable }
                let e=source.extent
                guard !e.isInfinite,!e.isEmpty,e.width<=16000,e.height<=16000,e.width*e.height<=50_000_000 else {
                    throw CreateIssue("This build supports up to 50 MP.")
                }
                if index==0 {
                    width=Int(e.width); height=Int(e.height)
                    let perPixel:Int=8*(files.count+1)+10
                    let need:Int64=Int64(width*height*perPixel)+350_000_000
                    let attrs=try fm.attributesOfFileSystem(forPath:dir.path)
                    if let free=attrs[.systemFreeSize] as? NSNumber, free.int64Value<need {
                        throw CreateIssue("Free at least \(ByteCountFormatter.string(fromByteCount:need,countStyle:.file)) for this stack.")
                    }
                }
                guard Int(e.width)==width,Int(e.height)==height else { throw CreateIssue("Image dimensions differ.") }
                let base=source.transformed(by:.init(translationX:-e.minX,y:-e.minY))
                let w=CGFloat(width),h=CGFloat(height)
                let sx:CGFloat=w/size.width,sy:CGFloat=h/size.height
                let rect=CGRect(x:0,y:0,width:w,height:h)
                var image=base
                if index>0 {
                    // Pixel centres are top-down. Core Image coordinates are bottom-up.
                    let dx:Double=pose.t.x+0.5*(1-pose.c+pose.s)
                    let dy:Double=pose.t.y+0.5*(1-pose.c-pose.s)
                    let c=CGFloat(pose.c),sn=CGFloat(pose.s)
                    let b:CGFloat = -sn*sy/sx
                    let c2:CGFloat=sn*sx/sy
                    let tx:CGFloat=sx*(CGFloat(dx)-sn*size.height)
                    let ty:CGFloat=h*(1-c)-sy*CGFloat(dy)
                    let t=CGAffineTransform(a:c,b:b,c:c2,d:c,tx:tx,ty:ty)
                    let clear=CIImage(color:CIColor.clear).cropped(to:rect)
                    let aligned=base.transformed(by:t).composited(over:clear).cropped(to:rect)
                    image=aligned
                    if horizon<1 {
                        let line:CGFloat=h*CGFloat(1-horizon)
                        let upper:CGFloat=line+max(1,h*0.012)
                        let gradient=CIFilter(name:"CILinearGradient",parameters:[
                            "inputPoint0":CIVector(x:0,y:line),"inputPoint1":CIVector(x:0,y:upper),
                            "inputColor0":CIColor.black,"inputColor1":CIColor.white])
                        guard let mask=gradient?.outputImage else { throw EditError.export }
                        image=aligned.applyingFilter("CIBlendWithMask",parameters:[
                            kCIInputBackgroundImageKey:base,kCIInputMaskImageKey:mask.cropped(to:rect)]).cropped(to:rect)
                    }
                }
                try Data().write(to:plane)
                let fh=try FileHandle(forWritingTo:plane)
                defer { try? fh.close() }
                for top in stride(from:0,to:height,by:256) {
                    try Task.checkCancellation()
                    let rows=min(256,height-top)
                    let tile=CGRect(x:0,y:height-top-rows,width:width,height:rows)
                    var bytes=Data(count:rows*width*8)
                    bytes.withUnsafeMutableBytes { ptr in
                        PhotoRenderer.context.render(image,toBitmap:ptr.baseAddress!,rowBytes:width*8,
                            bounds:tile,format:.RGBAh,colorSpace:linear)
                    }
                    try fh.write(contentsOf:bytes)
                }
            }
            try autoreleasepool(invoking:frame)
            planes.append(plane)
            await progress(0.58*Double(index+1)/Double(files.count))
        }
        let merged=dir.appendingPathComponent("merged")
        try Data().write(to:merged)
        let dest=try FileHandle(forWritingTo:merged)
        do {
            try AstroStack.combine(files:planes,weights:AstroStack.sharpnessWeights(diameters),width:width,height:height) { pixels,_,_ in
                try pixels.withUnsafeBytes { try dest.write(contentsOf:Data($0)) }
            }
            try dest.close()
        } catch { try? dest.close(); throw error }
        await progress(0.9)
        try Task.checkCancellation()
        let bytes=try Data(contentsOf:merged,options:.alwaysMapped)
        let result=CIImage(bitmapData:bytes,bytesPerRow:width*8,size:CGSize(width:width,height:height),format:.RGBAh,colorSpace:linear)
        if preview {
            try PhotoRenderer.context.writeJPEGRepresentation(of:result,to:url,colorSpace:PhotoRenderer.sRGB)
        } else {
            try PhotoRenderer.context.writeTIFFRepresentation(of:result,to:url,format:.RGBA16,colorSpace:PhotoRenderer.sRGB)
        }
        try Task.checkCancellation()
        await progress(1)
    }
}
