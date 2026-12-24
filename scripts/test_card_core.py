"""Offline Swift checks. Compile real parsers and catalog code with fake camera I/O."""
from pathlib import Path
from tempfile import TemporaryDirectory
import subprocess
root=Path(__file__).resolve().parents[1]/'GeopixProCapture'
def get(name):
 return (root/'Link/Cameras'/f'{name}.swift').read_text()
def section(name,a,b):
 s=get(name)
 return s[s.index(a):s.index(b,s.index(a))]
code='''import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
''' + get('PTPIP').split('// MARK: - Little-endian helpers')[1]
code+='enum PTPIP {\n'+section('PTPIP','    enum Op {','    static func packet')+'}\nenum PTPIPClient {\n'+section('PTPIP','    struct Response {','    private var command:')+'}\nenum EOS {\n'+section('CanonPTPUSBTransport','    struct ObjectInfo:', '    static func prop(for')+'}\nenum USB {\n'+section('PTPUSB','    static func commandContainer','\n}\n\n/// Session callbacks')+'}\n'
code+=r'''
enum CameraLog { static func add(_ msg: String) {} }
class CameraModel { var mediaCameraName = "Test"; func beginTransfer() {}; func endTransfer() {} }
enum SonyPTPTransport { static func shotTimeout(bytes: UInt32) -> Double { 12 } }
actor CardCache {
 static let shared = CardCache()
 func url(_ key: String, ext: String) throws -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }
}
func ids(_ list: [UInt32]) -> Data {
 var d = Data(); d.appendLE(UInt32(list.count))
 for v in list { d.appendLE(v) }
 return d
}
func entry(_ h: UInt32) -> Data {
 var d = Data()
 let name = "DSC\(h).JPG"
 d.appendLE(UInt32(h > 300 ? 0x20001 : 0x10001))
 d.appendLE(UInt16(0x3801)); d.appendLE(UInt16(1)); d.appendLE(UInt32(4))
 d.append(Data(count: 40)); d.append(UInt8(name.count+1)); d.appendUTF16Z(name)
 d.append(UInt8(16)); d.appendUTF16Z("20261221T103000")
 return d
}
@MainActor final class PTPChannel {
 var remoteCalls:[UInt16]=[]
 var remoteMode="normal"
 var seek:UInt64 = .max
 let packets=(try! String(contentsOfFile:CommandLine.arguments[1],encoding:.utf8)).split(separator:"\n").map{Data(base64Encoded:String($0))!}
 var chunkSizes:[UInt32]=[]
 // A big file, and a camera that knows only one way to read a part of it.
 var bigSize:UInt32=0
 var partOp:UInt16=0x9211
 var partCode:UInt16=0x2009
 var parts:[[UInt32]]=[]
 func remote(_ op: UInt16, _ p: [UInt32]) -> PTPIPClient.Response {
 remoteCalls.append(op)
 var data=Data()
 var code:UInt16=0x2001
 switch op {
 case 0x1001:
 data.appendLE(UInt16(100));data.appendLE(UInt32(17));data.appendLE(UInt16(100))
 data.append(UInt8(2));data.appendUTF16Z("X");data.appendLE(UInt16(0))
 let ops:[UInt16]=remoteMode=="none" ? [0x1009] : [0x923B,0x923C,0x923D,0x923E]
 data.appendLE(UInt32(ops.count));for o in ops {data.appendLE(o)}
 case 0x923B:
 precondition(p==[2])
 if remoteMode=="busy" { code=0x2019 }
 if remoteMode=="noSlot" { code=0x201D }
 data.appendLE(UInt32(remoteMode=="empty" ? 0:1))
 if remoteMode != "empty" {data.appendLE(UInt64(123))}
 case 0x923C:
 precondition(p.count==5 && Array(p.suffix(3))==[100,2,0])
 if (p[0]==0 && p[1]==0) || UInt64(p[0]) | (UInt64(p[1])<<32) == seek {data=packets[0]}
 else {
 let at=UInt64(p[0]) | (UInt64(p[1])<<32)
 precondition(at==1760000098999 || (remoteMode=="stuck" && at==1760000099000))
 data=remoteMode=="stuck" ? packets[0] : packets[1]
 }
 case 0x923E:
 precondition(p[0]==0x20000 && p[1]==0x02000001 && (p[2]==1 || p[2]==2));data=Data([UInt8(p[2])])
 case 0x923D:
 precondition(p[0]==0x20000 && p[1]==0x02000001 && p[3]==0)
 precondition(p[2]==(chunkSizes.isEmpty ? 0:4194304))
 chunkSizes.append(p[4]);data=Data(repeating:55,count:Int(p[4] & 0x7fffffff))
 default:fatalError()
 }
 return .init(code:code,params:[],data:data)
 }
 var busy = true, denied = false, short = false
 func transaction(_ op: UInt16, params: [UInt32], name: String, timeout: Double) async throws -> PTPIPClient.Response {
 if op == 0x1001 || op >= 0x923B {return remote(op,params)}
 var data = Data()
 if denied { return .init(code:0x200F,params:[],data:data) }
 if busy { busy=false; return .init(code:0x2019,params:[],data:data) }
 switch op {
 case 0x1004: data = ids([0x10001,0x20001])
 case 0x1007: data = ids((params.first == 0x10001 ? Array(UInt32(1)...300) : Array(UInt32(301)...600)) + [0xFFFFC001,0xFFFFC002])
 case 0x1008:
 data = entry(params[0])
 if bigSize>0 { var n=Data(); n.appendLE(bigSize); data.replaceSubrange(8..<12,with:n) }
 case 0x101B, 0x9211:
 guard op==partOp else { return .init(code:partCode,params:[],data:data) }
 parts.append(params)
 data = Data(repeating:7,count:Int(params.last!))
 case 0x100A: data = Data([1,2])
 case 0x1009: data = Data(count:short ? 2:4)
 default: fatalError("Unexpected command")
 }
 return .init(code:0x2001,params:[],data:data)
 }
}
@MainActor final class FakeCCAPI {
 let base = URL(string:"http://camera:8080/ccapi/ver100/")!
 let downloadSession = URLSession.shared
 var model:CameraModel?
 var cardReads = 0
 var legacy = false
 var mixed = false
 func getJSON(_ path:String) async throws -> JSONObject { ["ver100":[["path":"/contents","get":true]]] }
 func getJSON(absolute path:String) async throws -> JSONObject {
 let root = "/ccapi/ver100/contents"
 if mixed && path.contains("/sd2/") && path.contains("order=desc") {throw NSError(domain:"CCAPI",code:400)}
 if legacy {
 if path.hasSuffix("number") {
 if path.contains("type=all") {return ["pagenumber":3]}
 throw NSError(domain:"CCAPI",code:400)
 }
 if path.contains("order=desc") {throw NSError(domain:"CCAPI",code:400)}
 if path.hasSuffix("info") {return ["filesize":400,"lastmodifieddate":"20261222","protect":"enable"]}
 return ["path":[root+"/sd1/F"+String(path.last!)+".JPG","https://example.invalid/ccapi/ver100/contents/other.JPG"]]
 }
 if path == root {return ["path":[root+"/sd1",root+"/sd2"]]}
 if path.hasSuffix("info") {return ["protect":"on","filesize":1024,"datetime":"2026"]}
 if path.hasSuffix("number") && path.contains("DCIM") {return ["pagenumber":2]}
 if path.hasSuffix("number") {return ["pagenumber":0]}
 if path.contains("?page=") {return ["path":[path.components(separatedBy:"?")[0]+"/IMG_\(path.split(separator:"&")[0].last!).CR3"]]}
 return ["path":[path+"/DCIM"]]
 }
''' + section('CanonCCAPITransport','    func listCard','    func cardImage') +section('CanonCCAPITransport','    func cardOriginal','    // MARK: Focus queue')+r'''
}
@main struct Tests {
 @MainActor static func main() async throws {
 let ptp=PTPChannel()
 let reader=PTPCardReader(ptp,model:nil,sony:true)
 let pages=reader.pages()
 var first=try await pages.next()
 precondition(first.files.count==30 && first.more && first.files[0].protected && first.files[0].versioned)
 precondition(first.files[0].storage != first.files[1].storage)
 let sample=first.files[0]
 var all=first.files
 while first.more {first=try await pages.next(); all += first.files}
 precondition(Set(all.map(\.path)).count == 600 && all.count==600)
 precondition((try? SonyCard.ids(Data([2,0,0,0]))) == nil)
 let thumb=try await reader.image(sample,thumbnail:true)
 precondition(thumb.count==2)
 let result=try await reader.original(sample)
 try FileManager.default.removeItem(at:result.0)
 ptp.short=true
 do {_ = try await reader.original(sample);fatalError()} catch {}
 ptp.denied=true
 do {_ = try await reader.pages().next();fatalError()} catch { precondition(error.localizedDescription.contains("200F")) }
 print("PASS PTP: two stores, 600 files, busy retry, excluded virtual handles, properties, bad array, thumbnail, original, short file, denied")
 let wire=PTPChannel()
 let sony=PTPCardReader(wire,model:nil,sony:true)
 let feed=sony.sonyPages(slot:2)
 let start=try await feed.next()
 precondition(start.files.count==101 && !start.more)
 precondition(start.files.first!.name=="DSC00099.JPG" && start.files.last!.name=="DSC00000.ARW")
 let jpg=start.files[99]
 precondition(jpg.protected && jpg.isJPEG && jpg.group == start.files[100].group && start.files[100].isRaw)
 precondition(start.files[98].bytes == 1<<33 && start.files[98].name=="clip.MP4")
 let tail=try await feed.next()
 precondition(tail.files.isEmpty && !tail.more)
 let tiny=try await sony.image(jpg,thumbnail:true)
 let big=try await sony.image(jpg,thumbnail:false)
 precondition(tiny==Data([1]) && big==Data([2]))
 let (location,length)=try await sony.original(jpg)
 let saved=try Data(contentsOf:location)
 precondition(saved.count==4194307 && length==4194307 && wire.chunkSizes==[4194304,0x80000003])
 try FileManager.default.removeItem(at:location)
 let address=try SonyRemoteContents.Address(jpg,session:sony.session)
 let hi=try address.chunk(offset:1<<33,length:3,size:(1<<33)+3)
 precondition(hi==[0x20000,0x02000001,0,2,0x80000003])
 precondition((try? SonyRemoteContents.Address(jpg,session:"stale")) == nil)
 // A new session (dropped link) finds the same file again by time, name and size.
 let again=PTPCardReader(wire,model:nil,sony:true)
 wire.chunkSizes=[]
 wire.seek=UInt64(jpg.stamp.split(separator:"-")[0])!-1
 let (moved,_)=try await again.original(jpg)
 let whole=try Data(contentsOf:moved)
 precondition(whole==saved)
 try FileManager.default.removeItem(at:moved)
 var other=jpg;other.bytes=5
 do {_ = try await again.original(other);fatalError()} catch {precondition(error.localizedDescription.contains("changed"))}
 let old=PTPChannel();old.busy=false;old.bigSize=5_000_000
 let stay=PTPCardReader(old,model:nil,sony:true)
 let found=try await stay.pages().next().files[0]
 for reader in [stay,PTPCardReader(old,model:nil,sony:true)] {
 old.parts=[]
 let (place,_)=try await reader.original(found)
 let got=try Data(contentsOf:place)
 precondition(got.count==5_000_000 && old.parts.count==3 && old.parts[2].count==4)
 precondition(old.parts[2][1]==4_194_304 && old.parts[2][2]==0 && old.parts[2][3]==805_696)
 try FileManager.default.removeItem(at:place)
 }
 print("PASS Sony card: same file after a dropped link, 0x9211 when 0x101B is refused")
 print("PASS Sony V3: upstream Go fixture, 100 items, RAW/JPEG, video, dummy, marks, dedup, 64-bit cursor, preview types, chunks, session")
 for mode in ["none","busy","noSlot","empty","stuck"] {
 wire.remoteMode=mode;wire.remoteCalls.removeAll()
 let next=sony.sonyPages(slot:2)
 do {
 let part=try await next.next()
 if mode=="stuck" { precondition(!part.more && part.note.contains("stalled")) } else {precondition(mode=="empty" && !part.more)}
 } catch {precondition(["none","busy","noSlot"].contains(mode))}
 if mode != "stuck" {precondition(wire.remoteCalls == (mode=="none" ? [0x1001] : [0x1001,0x923b]))}
 }
 // A card of 1,000 shots over several days, listed through the real walker.
 for daily in [false,true] {
 let zone:Int64=8*3_600_000
 let taken:[UInt64]=(0..<1000).map{ (i:Int)->UInt64 in
 let day=UInt64(i/250)*86_400_000, burst=UInt64(i%250/30)*1_000
 return 1_790_000_000_000+day+burst
 }
 let local=taken.map{UInt64(Int64($0)+zone)}
 let dates=daily ? Array(Set(local.map{$0/86_400_000*86_400_000})) : local
 var asked=0
 let walk=SonyNewestFirst(dates:dates) { cursor,_ in
 asked+=1
 let rows=taken.indices.filter{taken[$0]>cursor}.prefix(100)
 var page=SonyRemoteContents.Page()
 page.count=rows.count;page.cursor=rows.last.map{taken[$0]} ?? 0
 page.firstOffset=zone;page.lastOffset=zone
 page.items=rows.map{i in .init(id:UInt32(i),created:taken[i],files:[CardFile(path:"\(i).JPG")])}
 return page
 }!
 let head=try await walk.next()
 precondition(head.first!.name=="999.JPG" && head.count>=30 && asked<=(daily ? 10:4))
 var names=head.map(\.name)
 while !walk.finished {names+=try await walk.next().map(\.name)}
 precondition(names==(0..<1000).reversed().map{"\($0).JPG"})
 }
 print("PASS Sony newest first: 1,000 shots in order, none missing or twice, dates per shot and per day")
 let probe=wire.packets[1]
 for n in 0..<probe.count {
 precondition((try? SonyRemoteContents.decode(Data(probe.prefix(n)),slot:1,session:"x",seen:[])) == nil)
 }
 print("PASS Sony V3: missing ops, busy without retry, absent/empty slot, stalled cursor, all truncated single-record responses")
 let canon=FakeCCAPI()
 let rows=try await canon.pages().first(500)
 precondition(rows.count==4 && Set(rows.map(\.storage)).count==2 && rows.allSatisfy{$0.isRaw && !$0.isJPEG})
 let meta=try await canon.info(rows[0])
 precondition(meta.protected && meta.bytes==1024)
 precondition(CardFile(path:"1.mp4").isJPEG==false && CardFile(path:"x.JPEG").isJPEG)
 print("PASS Canon CCAPI: stores, folders, pages, protection, types")
 canon.mixed=true
 let varied=try await canon.pages().first(500)
 precondition(Set(varied.map(\.path)).count == 4)
 print("PASS Canon V3: mixed sort support across two folders")
 canon.mixed=false
 canon.legacy=true
 let older=try await canon.pages().first(20)
 precondition(older.map(\.name)==["F3.JPG","F2.JPG","F1.JPG"] && older[0].versioned && older[0].protected)
 print("PASS Canon V3: alternate count query, reverse paging, origin, lastmodifieddate, protect")
 var resp=Data()
 resp.appendLE(UInt32(12));resp.appendLE(UInt16(3));resp.appendLE(UInt16(0x2001));resp.appendLE(UInt32(5))
 let payload=Data([1,2,3])
 precondition(USB.response(resp,payload).data==payload && USB.response(payload,resp).ok)
 precondition(!USB.response(Data(),Data()).ok)
 precondition(USB.commandContainer(0x1004, transaction:5,params:[]).count==12)
 print("PASS USB containers: valid in both orders, missing response rejected")
 let file=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
 let bytes=Data((0..<150).map{UInt8($0)})
 do { _ = try await CardChunks.download(to:file,size:150,chunk:50) { o,n in
   if o>0 { throw URLError(.networkConnectionLost) }; return bytes.prefix(n)
 }; fatalError() } catch {}
 let partial=try Data(contentsOf:file)
 precondition(partial.count==50)
 var offsets=[Int64]()
 let done=try await CardChunks.download(to:file,size:150,chunk:50) {o,n in
 offsets.append(o);return bytes.subdata(in:Int(o)..<(Int(o)+n))}
 let final=try Data(contentsOf:done)
 precondition(final==bytes && offsets == [0,50,100])
 try FileManager.default.removeItem(at:done)
 try Data(repeating:0,count:50).write(to:file)
 let replacement=try await CardChunks.download(to:file,size:150,chunk:50) {o,n in bytes.subdata(in:Int(o)..<(Int(o)+n))}
 let fixed=try Data(contentsOf:replacement)
 precondition(fixed==bytes)
 try FileManager.default.removeItem(at:replacement)
 print("PASS chunks: interruption, byte resume, mismatch restart")
 }
}
'''
with TemporaryDirectory() as t:
 p=Path(t)/'Main.swift'
 p.write_text(code)
 subprocess.run(['swiftc','-parse-as-library',str(p),str(root/'Model/JSON.swift'),str(root/'Model/CardCatalog.swift'),str(root/'Link/Cameras/PTPCardReader.swift'),str(root/'Link/Cameras/SonyRemoteContents.swift'),'-o',t+'/tests'],check=True)
 subprocess.run([t+'/tests',str(root.parent/'scripts/fixtures/sony-v3.b64')],check=True)
