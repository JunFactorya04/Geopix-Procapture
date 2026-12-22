"""Compile USBCardReader with mock ImageCaptureCore callbacks. No device required."""
from pathlib import Path
from tempfile import TemporaryDirectory
import subprocess
app=Path(__file__).resolve().parents[1]/'GeopixProCapture'
cameras=app/'Link/Cameras'
ptp=(cameras/'PTPIP.swift').read_text()
mock=r'''import Foundation
enum PTPError: Error { case timeout(String) }
enum ICDownloadOption { case downloadsDirectoryURL,saveAsFilename,overwrite }
struct CGImage {}
class ICDevice {}
protocol ICCameraDeviceDelegate: AnyObject {}
class ICCameraItem {
 var parentFolder: ICCameraFolder?
 var name:String?
}
class ICCameraFolder: ICCameraItem {}
class ICCameraDevice: ICDevice {
 var hasOpenSession=false
 var delegate: ICCameraDeviceDelegate?
 var uuidString:String?="USB-MOCK"
 var name:String?="Test"
 var mediaFiles:[ICCameraItem]?=[]
 func requestOpenSession(options:Any?, completion:(Error?)->Void){
  hasOpenSession=true
  (delegate as? USBCardReader)?.deviceDidBecomeReady(withCompleteContentCatalog:self)
  completion(nil)
 }
 func requestCloseSession(options:Any?, completion:(Error?)->Void){
  hasOpenSession=false
  completion(nil)
 }
}
class ICCameraFile: ICCameraItem {
 var exifCreationDate:Date?=Date()
 var fileCreationDate:Date?=nil
 var isLocked=true
 var ptpObjectHandle:UInt32=1
 var bytes=Data()
 var fileSize:Int64 { Int64(bytes.count) }
 var blockFails=false
 func requestReadData(atOffset o:Int64,length n:Int64, completion:(Data?,Error?)->Void) {
  if blockFails {completion(nil, URLError(.unsupportedURL));return}
  completion(bytes.subdata(in:Int(o)..<Int(o+n)),nil)
 }
 func requestThumbnailData(options:Any?,completion:(Data?,Error?)->Void){ completion(Data([1,2]),nil) }
 func requestDownload(options:[ICDownloadOption:Any],completion:(String?,Error?)->Void) -> Int {
  let url=(options[.downloadsDirectoryURL] as! URL).appendingPathComponent(name!)
  do { try bytes.write(to:url);completion(name,nil) } catch {completion(nil,error)}
  return 1
 }
}
enum MediaFile { static let rawExtensions=["ARW","CR3"];static let videoExtensions=["MOV"] }
enum CameraLog { static func add(_ s:String) {} }
actor CardCache {
 static let shared=CardCache()
 func url(_ key:String,ext:String)throws->URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }
}
''' + ptp[ptp.index('func withTimeout<'):ptp.index('// MARK: - Little-endian helpers')] + (cameras/'USBCardReader.swift').read_text().replace('import ImageCaptureCore','')
mock+=r'''
@main struct USBTests {
 static func main() async throws {
   let device=ICCameraDevice()
   let reader=USBCardReader(device:device)
   let sd1=ICCameraFolder(), sd2=ICCameraFolder()
   sd1.name="Slot 1";sd2.name="Slot 2"
   let a=ICCameraFile(), b=ICCameraFile(),c=ICCameraFile()
   a.name="A.ARW"; b.name="A.ARW"; c.name="B.CR3"
   a.parentFolder=sd1;b.parentFolder=sd2;c.parentFolder=sd2
   a.bytes=Data(repeating:1,count:3000000)
   b.bytes=Data(repeating:2,count:800)
   c.bytes=Data(repeating:3,count:3000000);c.blockFails=true
   b.ptpObjectHandle=2;c.ptpObjectHandle=3
   device.mediaFiles=[a,b,c]
   let files=try await reader.list(limit:Int.max)
   precondition(files.count==3 && Set(files.map(\.group)).count==3)
   let other=USBCardReader(device:device)
   do { _=try await other.list(limit:10);fatalError() } catch {}
   for file in files {
     let t=try await reader.thumbnail(file)
     precondition(t==Data([1,2]) && file.protected)
     let (url,n)=try await reader.original(file)
     let saved=try Data(contentsOf:url)
     precondition(n==Int64(saved.count) && saved==(file.name=="B.CR3" ? c.bytes : file.storage=="Slot 1" ? a.bytes:b.bytes))
     try FileManager.default.removeItem(at:url)
   }
   reader.didRemove(device)
   do { _=try await reader.original(files[0]);fatalError() } catch {}
   reader.close()
   precondition(!device.hasOpenSession)
   print("PASS USB catalog: two slots, identical filenames, session conflict, thumbnail, block read, whole file, fallback, removal and close")
 }
}
'''
with TemporaryDirectory() as folder:
 p=Path(folder)/'Test.swift'
 p.write_text(mock)
 subprocess.run(['swiftc','-parse-as-library',str(p),str(app/'Model/CardCatalog.swift'),'-o',folder+'/run'],check=True)
 subprocess.run([folder+'/run'],check=True)
