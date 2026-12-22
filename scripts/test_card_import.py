"""Offline Media tests without UIKit. The digest stand-in compares exact fixture bytes."""
from pathlib import Path
import tempfile, subprocess
root=Path(__file__).resolve().parents[1]/'GeopixProCapture/Model'
lib=(root/'MediaLibrary.swift').read_text()
imp=(root/'MediaImport.swift').read_text()
src='''import Foundation
struct PhotoRecipe:Hashable,Codable {}
enum CardCache {static func key(_ s:String)->String{s}}
enum CameraLog {static func add(_ s:String){}}
enum MediaError:Error {case empty,mismatch}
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
''' + lib[lib.index('    func contains('):lib.index('\n    }',lib.index('    func contains('))+6] + '\n'+lib[lib.index('    func add(fileAt'):lib.index('    /// Size and SHA-256')] +lib[lib.index('    nonisolated static func stem'):lib.index('    // MARK: Transfer strip')] + '}\n'+ imp[imp.index('extension MediaLibrary'):imp.index('    /// Photos picked')] + r'''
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
 print("PASS Media: duplicate names across slots, reject short original, pending retry, RAW/JPEG grouping, skip imported files")
 }
}
'''
with tempfile.TemporaryDirectory() as t:
 p=Path(t)/'Test.swift'
 p.write_text(src)
 subprocess.run(['swiftc','-parse-as-library',str(p),str(root/'CardCatalog.swift'),'-o',t+'/run'],check=True)
 subprocess.run([t+'/run'],check=True)
