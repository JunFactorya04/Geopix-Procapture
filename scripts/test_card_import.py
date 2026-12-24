"""Offline Media tests without UIKit. The digest stand-in compares exact fixture bytes."""
from pathlib import Path
import tempfile, subprocess
root=Path(__file__).resolve().parents[1]/'GeopixProCapture/Model'
lib=(root/'MediaLibrary.swift').read_text()
imp=(root/'MediaImport.swift').read_text()
log=(root/'TimelapseLog.swift').read_text()
def block(text,start):
 """From start to the closing brace at the same indent."""
 i=text.index(start)
 indent=start[:len(start)-len(start.lstrip())]
 end='\n'+indent+'}\n'
 return text[i:text.index(end,i)+len(end)]
src='''import Foundation
struct PhotoRecipe:Hashable,Codable {}
enum CardCache {static func key(_ s:String)->String{s}}
enum CameraLog {static func add(_ s:String){}}
enum MediaError:Error {case empty,mismatch}
enum EditError:Error {case unreadable}
/// Stands in for the 4K copy: "4K" and the first byte of the original.
enum PhotoProxy {
 static let videoPixels=3840
 static func make(from file:URL,raw:Bool,to out:URL,pixels:Int)->Bool? {
 guard file.pathExtension.uppercased()==(raw ? "ARW":"JPG"), let data=try? Data(contentsOf:file), let first=data.first,
 (try? (Data("4K".utf8)+[first]).write(to:out)) != nil else {return nil}
 return true
 }
}
''' + block(log,'extension CardFile') + 'enum TimelapseOriginals {\n' + block(log,'    static func pick(') + '''}
''' + lib[lib.index('struct MediaFile'):lib.index('/// A batch')] + imp[imp.index('struct CardSource'):imp.index('    @MainActor\n    static func camera')] + '''
}
struct MediaTransfer { var finished = false }
@MainActor final class MediaLibrary {
 var shots:[MediaShot]=[]
 var transfer:MediaTransfer?
 let folder=FileManager.default.temporaryDirectory
 func save(){}
 func beginTransfer(_ text:String,total:Int){transfer=MediaTransfer()}
 func updateTransfer(done:Int,failed:Int,bytesPerSecond:Double){}
 func endTransfer(message:String?){transfer=nil}
 func saveToPhotos(_ shot:MediaShot)async throws{}
 nonisolated static func digest(_ url:URL)throws->(Int64,String){
 let data=try Data(contentsOf:url)
 return (Int64(data.count),data.base64EncodedString())
 }
''' + lib[lib.index('    func contains('):lib.index('\n    }',lib.index('    func contains('))+6] + '\n'+lib[lib.index('    func add(fileAt'):lib.index('    /// Size and SHA-256')] +lib[lib.index('    nonisolated static func stem'):lib.index('    // MARK: Transfer strip')] + '}\n'+ imp[imp.index('/// Waiting for a camera'):imp.index('extension MediaLibrary')] + imp[imp.index('extension MediaLibrary'):imp.index('    /// Photos picked')] + r'''
}
@main struct Tests {
 @MainActor static func main() async throws {
 let lib=MediaLibrary()
 let files=[("SD1","DSC.JPG"),("SD1","DSC.ARW"),("SD2","DSC.JPG")].map{
 CardFile(path:$0.0+"/"+$0.1,storage:$0.0,folder:"100",bytes:2,stamp:"t")
 }
 var first=true
 let source=CardSource(id:UUID().uuidString,camera:"cam",detail:"",list:{_ in files},thumbnail:{_ in Data()},original:{ f in
 let url=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
 let count=(first && f.isRaw) ? 1:2
 try Data(repeating:f.storage=="SD1" ? 1:2,count:count).write(to:url)
 return (url,2)
 })
 defer {
 for f in lib.shots.flatMap(\.files){try? FileManager.default.removeItem(at:lib.folder.appendingPathComponent(f.storedName))}
 UserDefaults.standard.removeObject(forKey:source.queueKey)
 }
 let pager=source.pages()
 let batch=try await pager.next()
 precondition(batch.files.count==3)
 lib.importCard(files,from:source,alsoToPhotos:false)
 while lib.isImporting {await Task.yield()}
 precondition(source.pending.count==1 && lib.shots.count==2)
 first=false
 lib.importCard(files,from:source,alsoToPhotos:false)
 while lib.isImporting {await Task.yield()}
 precondition(source.pending.isEmpty && lib.shots.count==2 && lib.shots.flatMap(\.files).count==3)
 precondition(lib.shots.contains{$0.hasRaw && $0.hasJPEG})
 // The link drops in the middle of the second file and comes back as a new session.
 var link="a", asked:[String]=[]
 let more=["A.ARW","B.ARW","C.ARW"].map{CardFile(path:"SD1/"+$0,storage:"SD1",folder:"100",bytes:2,stamp:"u")}
 var dropping=CardSource(id:UUID().uuidString,camera:"cam",detail:"",list:{_ in more},thumbnail:{_ in Data()},original:{ f in
 asked.append(f.name+link)
 if f.name=="B.ARW" && link=="a" {
 link=""
 Task { @MainActor in try? await Task.sleep(for:.milliseconds(500)); link="b" }
 throw URLError(.networkConnectionLost)
 }
 let url=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
 try Data(f.name.utf8.prefix(2)).write(to:url)
 return (url,2)
 })
 dropping.link={link}
 dropping.recovers=true
 let before=lib.shots.count
 lib.importCard(more,from:dropping,alsoToPhotos:false)
 while lib.isImporting {try await Task.sleep(for:.milliseconds(20))}
 precondition(asked==["A.ARWa","B.ARWa","B.ARWb","C.ARWb"] && dropping.pending.isEmpty && lib.shots.count==before+3)
 UserDefaults.standard.removeObject(forKey:dropping.queueKey)
 // Gone for good: waits once, not once per file. A link that never dropped: a short wait only.
 link=""
 var wait=LinkWait(notice:0.3,patience:0.5)
 let began=Date()
 for _ in 0..<5 { let back=await wait.newLink(dropping,after:"b"); precondition(!back) }
 precondition(Date().timeIntervalSince(began)<1.5)
 link="b"
 var same=LinkWait(notice:0.3,patience:60)
 let back=await same.newLink(dropping,after:"b")
 precondition(!back)
 // For a video: one 4K copy per shot, the JPEG when there is one, videos as they are, nothing twice.
 var fetched:[String]=[]
 let run=["V1.ARW","V1.JPG","V2.ARW","V3.MP4"].map{CardFile(path:"SD1/"+$0,storage:"SD1",folder:"100",bytes:2,stamp:"v")}
 let video=CardSource(id:UUID().uuidString,camera:"cam",detail:"",list:{_ in run},thumbnail:{_ in Data()},original:{ f in
 fetched.append(f.name)
 let url=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
 try Data(f.name.utf8.suffix(5).prefix(2)).write(to:url)
 return (url,2)
 })
 let old=Set(lib.shots.map(\.id))
 for _ in 0..<2 {
 lib.importCard(run,from:video,alsoToPhotos:false,forVideo:true)
 while lib.isImporting {await Task.yield()}
 }
 let made=lib.shots.filter{!old.contains($0.id)}.flatMap(\.files)
 precondition(fetched.sorted()==["V1.JPG","V2.ARW","V3.MP4"] && video.pending.isEmpty)
 precondition(made.map(\.name).sorted()==["V1.JPG","V2.JPG","V3.MP4"] && made.map(\.bytes).sorted()==[2,3,3])
 UserDefaults.standard.removeObject(forKey:video.queueKey)
 print("PASS Media: 4K copies for a video, one per shot, not fetched twice")
 print("PASS Media: import goes on after a dropped link, gives up once when it stays away")
 print("PASS Media: duplicate names across slots, reject short original, pending retry, RAW/JPEG grouping, skip imported files")
 }
}
'''
with tempfile.TemporaryDirectory() as t:
 p=Path(t)/'Test.swift'
 p.write_text(src)
 subprocess.run(['swiftc','-parse-as-library',str(p),str(root/'CardCatalog.swift'),'-o',t+'/run'],check=True)
 subprocess.run([t+'/run'],check=True)
