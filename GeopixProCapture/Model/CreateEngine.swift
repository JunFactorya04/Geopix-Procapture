import Foundation
import CoreImage
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

enum CreateMode: String, Identifiable, CaseIterable, Sendable {
    case lapse = "Timelapse", milky = "Milky Way Stack", pano = "Panorama", trails = "Star Trails"
    var id: String { rawValue }
    var icon: String { switch self { case .lapse: return "timelapse"; case .milky: return "sparkles"; case .pano: return "pano"; case .trails: return "moon.stars" } }
    var help: String {
        switch self {
        case .lapse: return "Pick the first and last photo, then Range."
        case .milky, .trails: return "Same view, camera on a tripod."
        case .pano: return "One level row, left to right, same exposure."
        }
    }
    /// The page these are made on. nil = the panorama, made here.
    var result: TimelapseMovie.Result? {
        switch self { case .lapse: return .video; case .milky: return .milkyWay; case .trails: return .starTrail; case .pano: return nil }
    }
    var fewest: Int {
        switch self { case .lapse, .pano: return 2; case .milky: return MilkyWay.fewest; case .trails: return StarTrail.fewest }
    }
}
struct CreateSettings: Equatable, Sendable {
    var raw = false
    var reverse = false
    var horizon = 0.7
    var overlap = 0.35
    var decay = 0.0
    var threshold = 0.008
    var fps = 24
    var output = "JPEG"
    var side = 1920
    var precision = false
}
struct CreateSource: Sendable {
    let url: URL
    let raw: Bool
}
enum CreateEngine {
    static let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
    static func sorted(_ sources: [CreateSource]) throws -> [CreateSource] {
        var keyed: [(CreateSource,String)] = []
        for s in sources {
            try Task.checkCancellation()
            let time = CGImageSourceCreateWithURL(s.url as CFURL,nil).map { PhotoFacts($0).taken } ?? ""
            keyed.append((s,time))
        }
        // Do not place undated items ahead of an otherwise dated sequence.
        if keyed.contains(where: { $0.1.isEmpty }) { return sources }
        return keyed.enumerated().sorted {
            if $0.element.1 == $1.element.1 { return $0.offset < $1.offset }
            return $0.element.1 < $1.element.1
        }.map { $0.element.0 }
    }

    static func read(_ src: CreateSource, limit: Int, match: CGSize? = nil) throws -> CreatePixels {
        try autoreleasepool {
            guard let image = PhotoRenderer.source(src.url,raw:src.raw,maxPixels:limit) else {
                throw CreateIssue("Could not decode \(src.url.lastPathComponent). Check the original or try JPEG.")
            }
            let rect = image.extent
            guard !rect.isInfinite, rect.width >= 32, rect.height >= 32 else { throw EditError.unreadable }
            let scale = min(1,CGFloat(limit)/max(rect.width,rect.height))
            let size = match ?? CGSize(width: floor(rect.width*scale/2)*2,height: floor(rect.height*scale/2)*2)
            guard min(size.width,size.height) >= 16, abs((size.width/size.height)/(rect.width/rect.height)-1)<0.03 else {
                throw CreateIssue("Use photos with the same aspect ratio and orientation.")
            }
            let normalized = image.transformed(by:.init(translationX:-rect.minX,y:-rect.minY))
                .transformed(by:.init(scaleX:size.width/rect.width,y:size.height/rect.height))
            var result = CreatePixels(Int(size.width),Int(size.height))
            let stride = result.w*MemoryLayout<CreatePixels.P>.stride
            result.data.withUnsafeMutableBytes { bytes in
                PhotoRenderer.context.render(normalized,toBitmap:bytes.baseAddress!,rowBytes:stride,
                    bounds:CGRect(origin:.zero,size:size),format:.RGBAf,colorSpace:linear)
            }
            return result
        }
    }
    static func image(_ pixels: CreatePixels) -> CIImage {
        let bytes = pixels.data.withUnsafeBytes { Data($0) }
        return CIImage(bitmapData:bytes,bytesPerRow:pixels.w*16,size:CGSize(width:pixels.w,height:pixels.h),format:.RGBAf,colorSpace:linear)
    }

    static func make(_ inputs: [CreateSource], mode: CreateMode, options o: CreateSettings, preview: Bool,
                     progress: @escaping @Sendable (Double) async -> Void) async throws -> URL {
        guard mode != .lapse else { throw CreateIssue("Use the timelapse editor.") }
        guard inputs.count >= 2 else { throw CreateIssue("Select at least two photos.") }
        var files = try sorted(inputs)
        if o.reverse { files.reverse() }
        let video = mode == .trails && o.output == "MOV"
        let precision = mode == .milky && o.precision
        let ext = video ? "mov" : (!preview && (precision || o.output == "TIFF") ? "tiff" : "jpg")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("GeoPix-\(UUID().uuidString).\(ext)")
        let side = preview ? (mode == .milky ? 1280 : 720) : min(o.side,1920)
        var movie: CreateMovie?
        do {
            if precision {
                try await astro(files,to:url,horizon:o.horizon,preview:preview,progress:progress)
                return url
            }
            var offsets = [0]
            if mode == .pano {
                guard files.count <= 12 else { throw CreateIssue("Select up to 12 photos per row.") }
                var previous = try read(files[0],limit:480)
                let size = CGSize(width:previous.w,height:previous.h)
                for i in 1..<files.count {
                    try Task.checkCancellation()
                    let f = try read(files[i],limit:480,match:size)
                    let d = try previous.spacing(to:f,overlap:o.overlap)
                    offsets.append(offsets[i-1]+d)
                    previous = f
                }
                let span = offsets.last! + previous.w
                let factor = min(Double(side)/Double(max(previous.w,previous.h)),Double(preview ? 1440 : 6144)/Double(span))
                let width = Int(Double(previous.w)*factor)
                let height = Int(Double(previous.h)*factor)
                offsets = offsets.map { Int(Double($0)*factor) }
                guard (offsets.last!+width)*height <= 8_000_000 else { throw CreateIssue("Choose a smaller size.") }
                var result = CreatePixels(offsets.last!+width,height)
                for (i,f) in files.enumerated() {
                    try Task.checkCancellation()
                    let frame = try read(f,limit:max(width,height),match:CGSize(width:width,height:height))
                    let overlap = i == 0 ? 0 : width-(offsets[i]-offsets[i-1])
                    try result.paste(frame,at:offsets[i],overlap:max(0,overlap))
                    await progress(Double(i+1)/Double(files.count))
                }
                try write(result,url)
                return url
            }
            var result = try read(files[0],limit:side)
            let size = CGSize(width:result.w,height:result.h)
            if mode == .milky {
                let ref = result.stars(o.horizon)
                guard ref.count >= 4 else { throw CreateIssue("First frame has fewer than four detected stars. Try a larger sky area.") }
                for i in 1..<files.count {
                    try Task.checkCancellation()
                    let frame = try read(files[i],limit:side,match:size)
                    let d = try CreatePixels.drift(ref,frame.stars(o.horizon),limit:Double(result.w)*0.15)
                    try result.addSky(frame,shift:d,horizon:o.horizon,count:i+1)
                    await progress(Double(i+1)/Double(files.count))
                }
            } else {
                var base = CreatePixels(result.w,result.h)
                var tracks = CreatePixels(result.w,result.h)
                if video { movie = try CreateMovie(url,size,o.fps) }
                for i in files.indices {
                    try Task.checkCancellation()
                    if i > 0 { result = try read(files[i],limit:side,match:size) }
                    try tracks.trails(result,base:&base,count:i+1,horizon:o.horizon,
                                      decay:o.decay == 0 ? 1 : Float(exp2(-1/o.decay)),threshold:Float(o.threshold))
                    if let movie {
                        try await movie.ready()
                        try autoreleasepool { try movie.push(image(tracks.on(base)),index:i) }
                    }
                    await progress(Double(i+1)/Double(files.count))
                }
                if let movie { try await movie.finish(files.count) }
                else { result = tracks.on(base) }
            }
            try Task.checkCancellation()
            if !video { try write(result,url) }
            return url
        } catch {
            movie?.cancel()
            try? FileManager.default.removeItem(at:url)
            throw error
        }
    }
    static func write(_ pixels: CreatePixels,_ url: URL) throws {
        try Task.checkCancellation()
        let source = image(pixels)
        let tiff = url.pathExtension == "tiff"
        let type = tiff ? UTType.tiff : UTType.jpeg
        guard let cg = PhotoRenderer.context.createCGImage(source,from:source.extent,format:tiff ? .RGBA16 : .RGBA8,colorSpace:PhotoRenderer.sRGB),
              let dest = CGImageDestinationCreateWithURL(url as CFURL,type.identifier as CFString,1,nil) else { throw EditError.export }
        CGImageDestinationAddImage(dest,cg,[kCGImageDestinationLossyCompressionQuality:0.96] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw EditError.export }
    }
}

final class CreateMovie {
    let writer: AVAssetWriter
    let input: AVAssetWriterInput
    let adapter: AVAssetWriterInputPixelBufferAdaptor
    let fps: Int32
    init(_ url: URL,_ size: CGSize,_ rate: Int) throws {
        fps = Int32(rate)
        writer = try AVAssetWriter(outputURL:url,fileType:.mov)
        let tags = [AVVideoColorPrimariesKey:AVVideoColorPrimaries_ITU_R_709_2,
                    AVVideoTransferFunctionKey:AVVideoTransferFunction_ITU_R_709_2,
                    AVVideoYCbCrMatrixKey:AVVideoYCbCrMatrix_ITU_R_709_2]
        input = AVAssetWriterInput(mediaType:.video,outputSettings:[AVVideoCodecKey:AVVideoCodecType.h264,
            AVVideoWidthKey:Int(size.width),AVVideoHeightKey:Int(size.height),AVVideoColorPropertiesKey:tags])
        adapter = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:input,sourcePixelBufferAttributes:[
            kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String:Int(size.width),kCVPixelBufferHeightKey as String:Int(size.height)])
        guard writer.canAdd(input) else { throw EditError.export }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? EditError.export }
        writer.startSession(atSourceTime:.zero)
    }
    func ready() async throws {
        let until = Date().addingTimeInterval(30)
        while !input.isReadyForMoreMediaData {
            guard writer.status == .writing, Date()<until else { throw writer.error ?? EditError.export }
            try await Task.sleep(for:.milliseconds(8))
        }
    }
    /// As `ready`, for work that is not asynchronous.
    func wait() throws {
        let until = Date().addingTimeInterval(30)
        while !input.isReadyForMoreMediaData {
            guard writer.status == .writing, Date() < until else { throw writer.error ?? EditError.export }
            Thread.sleep(forTimeInterval: 0.005)
        }
    }
    func push(_ frame: CIImage,index: Int) throws {
        var target: CVPixelBuffer?
        guard let pool = adapter.pixelBufferPool, CVPixelBufferPoolCreatePixelBuffer(nil,pool,&target)==kCVReturnSuccess,
              let target else { throw EditError.export }
        PhotoRenderer.context.render(frame,to:target,bounds:frame.extent,colorSpace:PhotoRenderer.video)
        guard adapter.append(target,withPresentationTime:CMTime(value:Int64(index),timescale:fps)) else { throw writer.error ?? EditError.export }
    }
    func finish(_ count: Int) async throws {
        input.markAsFinished()
        writer.endSession(atSourceTime:CMTime(value:Int64(count),timescale:fps))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? EditError.export }
    }
    func cancel() { if writer.status == .writing { writer.cancelWriting() } }
}
