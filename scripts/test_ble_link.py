"""Runs the real BLELink.swift against simulated CoreBluetooth objects (no radio, no Xcode project).

    python3 scripts/test_ble_link.py [path/to/BLELink.swift]

Needs swiftc (macOS or Linux). From the owner's GeoPix_Full test kit (TestBLE.py), plus the retry,
lost-pairing and first-request cases. It proves the selection logic, not radio or iOS bonding.
"""
from pathlib import Path
import sys,subprocess,tempfile,os,uuid
src=Path(sys.argv[1]) if len(sys.argv)>1 else Path(__file__).resolve().parent.parent/"GeopixProCapture/Link/BLELink.swift"
s=src.read_text().replace('import CoreBluetooth','import CoreFoundation')
s=s.replace('UserDefaults.standard','testDefaults')
s=s.replace("import Observation","").replace("@Observable","").replace("@ObservationIgnored","")
assert 'linkTimeout: Double = 20' in s
s=s.replace('linkTimeout: Double = 20','linkTimeout: Double = 1')
for a,b in [('firstLinkTimeout: Double = 9','firstLinkTimeout: Double = 1'),('askAgainAfter: Double = 4','askAgainAfter: Double = 0.4')]:
    assert a in s
    s=s.replace(a,b)
fake=r'''
let testDefaults = UserDefaults(suiteName: ProcessInfo.processInfo.environment["GEOPIX_TEST_SUITE"]!)!
let CBCentralManagerOptionRestoreIdentifierKey="a",CBCentralManagerOptionShowPowerAlertKey="b", CBCentralManagerScanOptionAllowDuplicatesKey="c",CBCentralManagerRestoredStatePeripheralsKey="d", CBAdvertisementDataLocalNameKey="e"
struct CBUUID:Equatable {var string:String}
protocol CBPeripheralDelegate {}
protocol CBCentralManagerDelegate {}
struct CBATTError: Error {enum Code{case insufficientAuthentication, insufficientEncryption, insufficientEncryptionKeySize}; var code:Code}
class CBCharacteristic {
    enum Flag {case writeWithoutResponse,write}
    var properties:Set<Flag>=[.writeWithoutResponse,.write]
    var uuid:CBUUID
    var isNotifying=true
    var value:Data?
    init(_ id:CBUUID){uuid=id}
}
class CBService { var uuid:CBUUID; var characteristics:[CBCharacteristic]?; init(_ u:CBUUID,_ c:[CBCharacteristic]){uuid=u;characteristics=c} }
class CBPeripheral {
    enum St{case connected,disconnected,connecting,disconnecting}
    var state=St.disconnected
    var identifier=UUID()
    var name:String?="GEOPIX"
    var delegate:CBPeripheralDelegate?
    var services:[CBService]?
    var canSendWriteWithoutResponse=true
    enum Write{case withResponse,withoutResponse}
    var limit=180
    func maximumWriteValueLength(for:Write)->Int{limit}
    var written=[String]()
    func writeValue(_ d:Data, for c:CBCharacteristic,type:Write){written.append(String(decoding:d,as:UTF8.self))}
    var asked=0
    func discoverServices(_ s:[CBUUID]){asked+=1}
    func discoverCharacteristics(_ c:[CBUUID],for s:CBService){}
    func setNotifyValue(_ b:Bool,for c:CBCharacteristic){}
    func readValue(for c:CBCharacteristic){}
}
class CBCentralManager {
    enum State {case poweredOn,poweredOff,unauthorized,unsupported,unknown}
    var state=State.poweredOn
    var requests=[UUID]()
    var cache=[CBPeripheral]()
    var held=[CBPeripheral]()
    static var instance:CBCentralManager!
    init(delegate:CBCentralManagerDelegate,queue:DispatchQueue,options:[String:Any]){Self.instance=self}
    func retrievePeripherals(withIdentifiers ids:[UUID])->[CBPeripheral]{cache.filter{ids.contains($0.identifier)}}
    func retrieveConnectedPeripherals(withServices:[CBUUID])->[CBPeripheral]{held}
    func scanForPeripherals(withServices:[CBUUID],options:[String:Any]?=nil){}
    func stopScan(){}
    func cancelPeripheralConnection(_ p:CBPeripheral){p.state = .disconnected}
    func connect(_ p:CBPeripheral,options:[String:Any]?){requests.append(p.identifier);p.state = .connecting}
}
'''
test=r'''
@main struct Run {
 @MainActor static func main() async {
 let a=CBPeripheral(), b=CBPeripheral(), c=CBPeripheral()
 func boot(_ cache:[CBPeripheral])->(BLELink,CBCentralManager){
 let x=BLELink(); x.start(); let m=CBCentralManager.instance!; m.cache=cache
 x.centralManagerDidUpdateState(m); return (x,m)
 }
 func seen(_ x:BLELink,_ m:CBCentralManager,_ p:CBPeripheral,_ r:Int){
 x.centralManager(m,didDiscover:p,advertisementData:[:],rssi:NSNumber(value:r))
 }
 func verify(_ x:BLELink,_ m:CBCentralManager,_ p:CBPeripheral,_ name:String, missing:Bool=false, nm:String=""){
 p.state = .connected; x.centralManager(m,didConnect:p)
 let tx=CBCharacteristic(BLELink.txUUID),rx=CBCharacteristic(BLELink.rxUUID),info=CBCharacteristic(BLELink.infoUUID)
 let svc=CBService(BLELink.serviceUUID, missing ? [rx,tx] : [rx,tx,info])
 p.services=[svc]; x.peripheral(p,didDiscoverServices:nil)
 x.peripheral(p,didDiscoverCharacteristicsFor:svc,error:nil)
 if missing{return}
 x.peripheral(p,didUpdateNotificationStateFor:tx,error:nil)
 info.value=Data("{\"proto\":1,\"label\":\"\(name)\",\"nm\":\"\(nm)\",\"fw\":\"2.4.1\"}".utf8)
 x.peripheral(p,didUpdateValueFor:info,error:nil)
 precondition(!x.isOpen)
 for msg in [#"{"t":"st"}"#,#"{"t":"snap","b":2,"st":{}}"#] {
 tx.value=Data([0])+Data(msg.utf8); x.peripheral(p,didUpdateValueFor:tx,error:nil)
 precondition(!x.isOpen)
 }
 tx.value=Data([1])+Data(#"{"t":"snap","#.utf8);x.peripheral(p,didUpdateValueFor:tx,error:nil)
 precondition(!x.isOpen)
 tx.value=Data([0])+Data(#""st":{}}"#.utf8);x.peripheral(p,didUpdateValueFor:tx,error:nil)
 }
 if CommandLine.arguments.count > 1 {
 a.identifier=UUID(uuidString:"ABCA0000-0000-4000-8000-000000000005")!
 if CommandLine.arguments[1]=="save" {
 let (x,m)=boot([a,b]);x.scan();x.connect(a.identifier);verify(x,m,a,"A");x.stopScan()
 precondition(testDefaults.synchronize())
 } else {
 let (x,m)=boot([b,c,a])
 precondition(m.requests == [a.identifier] && x.saved.first?.name=="GEOPIX-A")
 print("PASS separate Swift processes, saved UUID restored despite alternatives earlier in cache")
 }
 return
 }
 let (x,m)=boot([a,b,c]); x.scan()
 seen(x,m,a,-80);seen(x,m,b,-20);seen(x,m,c,-40);seen(x,m,a,-5);seen(x,m,c,-3)
 precondition(x.found.map{$0.id} == [a.identifier,b.identifier,c.identifier] && m.requests.isEmpty)
 print("PASS stable order, no auto pairing on first launch")
 x.connect(a.identifier);verify(x,m,a,"A");x.stopScan()
 precondition(x.isOpen && x.rememberedID==a.identifier)
 a.state = .disconnected
 x.centralManager(m,didDisconnectPeripheral:a,timestamp:0,isReconnecting:false,error:nil)
 precondition(m.requests == [a.identifier,a.identifier])
 verify(x,m,a,"A")
 print("PASS selected A, link loss and reconnect A")
 func rss() -> Int {
   guard let status = try? String(contentsOfFile:"/proc/self/status",encoding:.utf8) else { return 0 } // Linux only
   return Int(status.split(separator:"\n").first{$0.hasPrefix("VmRSS:")}!.split(whereSeparator:{$0.isWhitespace})[1])!
 }
 let chan = a.services![0].characteristics![1]
 var count=0
 let msg = #"{"t":"st","st":{"bs":2,"bh":2,"bsB":"S","me":"A"}}"#
 x.onEvent = { event in
    if case .text(let value) = event { precondition(value==msg); count += 1 }
 }
 func feed(_ bytes:Data) {
   chan.value=bytes
   x.peripheral(a,didUpdateValueFor:chan,error:nil)
 }
 for size in [20,64,180,220] {
   a.limit=size
   for mode in [true,false] {
     a.canSendWriteWithoutResponse=mode
     precondition(x.send(String(repeating:"a",count:min(size,180))))
     precondition(!x.send(String(repeating:"a",count:min(size,180)+1)))
     precondition(!x.send(String(repeating:"ệ",count:61)))
   }
 }
 print("PASS 24 write boundary checks, UTF8, MTU, with/without response")
 let packet = Data(msg.utf8)
 let p1=Data([1])+packet.prefix(12), p2=Data([0])+packet.dropFirst(12)
 feed(p1);feed(Data([3]));feed(Data([0])+packet)
 print("Malformed fragment tail accepted:",count,"expected 0")
 let malformed=count
 feed(Data([0])+packet);precondition(count==malformed+1)
 precondition(malformed==0)
 for _ in 0..<369 { feed(Data([1])+Data(repeating:65,count:178)) }
 feed(Data([0])+packet)
 let bad=count-malformed-1
 print("Oversized fragment tail accepted:",bad,"expected 0")
 feed(Data([0])+packet);precondition(count==malformed+2+bad)
 print(malformed+bad==0 ? "PASS rejected both broken tails" : "FAIL accepted broken tail")
 count=2
 print("Linux RSS KiB at start",rss())
 for j in 1...10 {
   for _ in 0..<10000 {feed(p1);feed(p2)}
   precondition(count==j*10000+2)
   print("Frames",j*10000,"RSS KiB",rss())
 }
 x.onEvent=nil
 for i in 1...100 {
   a.state = .disconnected
   x.centralManager(m,didDisconnectPeripheral:a,timestamp:0,isReconnecting:false,error:nil)
   precondition(!x.isOpen && !x.send(msg) && m.requests.last==a.identifier)
   verify(x,m,a,"A")
   precondition(x.isOpen && x.rememberedID==a.identifier)
   if i%25==0 {print("Reconnect",i,"RSS KiB",rss())}
 }
 precondition(malformed+bad==0)
 print("PASS 100000 joined frames, 100 mock disconnects/reopens")
 x.scan();x.connect(b.identifier);x.stopScan()
 precondition(m.requests.last==a.identifier && x.rememberedID==a.identifier)
 verify(x,m,b,"B");precondition(!x.isOpen && x.rememberedID==a.identifier)
 print("PASS cancel switch and ignore late B")
 verify(x,m,a,"A"); b.state = .disconnected
 x.scan();x.connect(b.identifier);verify(x,m,b,"B");x.stopScan()
 precondition(x.saved.count==2 && x.rememberedID==b.identifier)
 a.state = .disconnected;b.state = .disconnected
 let (y,d)=boot([c,a,b])
 precondition(d.requests == [b.identifier] && y.saved.count == 2)
 print("PASS cold boot with B saved and A/C present")
 b.state = .disconnected
 let (z,e)=boot([])
 seen(z,e,a,-10);seen(z,e,c,-12);precondition(e.requests.isEmpty)
 seen(z,e,b,-94);precondition(e.requests == [b.identifier])
 print("PASS empty retrieval cache, wait for exact B")
 verify(z,e,b,"B",missing:true)
 precondition(!z.isOpen && z.rememberedID==b.identifier)
 print("PASS missing Info cannot open or erase B")
 z.retrySaved();seen(z,e,b,-80);verify(z,e,b,"B")
 precondition(z.isOpen)
 z.forget();precondition(z.rememberedID==nil && z.saved.count==1)
 let (_,t)=boot([a,b]);precondition(t.requests.isEmpty)
 print("PASS forget preferred never silently chooses remaining box")
 testDefaults.removeObject(forKey:"ble.boxes.v1")
 testDefaults.set(a.identifier.uuidString,forKey:"ble.peripheral")
 let (w,v)=boot([b,a])
 precondition(w.saved.count==1 && v.requests == [a.identifier])
 print("PASS migrate legacy single UUID")
 // First request carries the cached schema; a wrong code keeps the box and waits for the user.
 a.written=[]
 w.helloFrame={ #"{"t":"hi","k":"1a2b3c4d"}"# }
 verify(w,v,a,"A")
 precondition(w.isOpen && a.written.first==#"{"t":"hi","k":"1a2b3c4d"}"#)
 print("PASS first request uses the cached schema")
 func drop(_ e:Error?){a.state = .disconnected;w.centralManager(v,didDisconnectPeripheral:a,timestamp:0,isReconnecting:false,error:e)}
 let before=v.requests.count
 drop(NSError(domain:"CBErrorDomain",code:14))
 precondition(!w.isOpen && w.needsAttention && w.pairError==BLELink.bondLostHelp && w.rememberedID==a.identifier)
 try? await Task.sleep(for:.seconds(2.5));w.resumeIfIdle()
 precondition(v.requests.count==before)
 print("PASS box lost the pairing: keeps the choice, no repeated code prompts")
 w.retrySaved();precondition(v.requests.count==before+1 && !w.needsAttention)
 verify(w,v,a,"A",missing:true)
 precondition(!w.isOpen && !w.needsAttention && v.requests.count==before+1)
 try? await Task.sleep(for:.seconds(2.6))
 precondition(v.requests.count==before+2 && v.requests.last==a.identifier)
 print("PASS temporary failure retries the same box by itself")
 drop(nil);precondition(v.requests.count==before+2)
 w.resumeIfIdle();precondition(v.requests.count==before+3)
 verify(w,v,a,"A");precondition(w.isOpen && w.pairError==nil)
 print("PASS early drop waits, foreground reconnects at once")
 // Out of range: iOS holds a pending connect. The Reconnect button must start a new one.
 drop(nil);let pendingAt=v.requests.count
 precondition(a.state == .connecting)
 w.resumeIfIdle();precondition(v.requests.count==pendingAt)
 w.retrySaved();precondition(v.requests.count==pendingAt+1 && v.requests.last==a.identifier)
 print("PASS Reconnect restarts a pending connect")
 // The box connects but its service never answers: retried without the user.
 a.state = .connected;w.centralManager(v,didConnect:a)
 try? await Task.sleep(for:.seconds(3.6))
 precondition(!w.isOpen && !w.needsAttention && v.requests.count==pendingAt+2)
 verify(w,v,a,"A");precondition(w.isOpen)
 print("PASS hung reconnect is dropped and retried by itself")
 // One refusal while coming back is retried, the second one waits for the user.
 func refuse() async {
   a.state = .connected;w.centralManager(v,didConnect:a)
   w.peripheral(a,didDiscoverServices:nil);w.peripheral(a,didDiscoverCharacteristicsFor:a.services![0],error:nil)
   let tx=a.services![0].characteristics![1]
   tx.isNotifying=false
   for _ in 0...3 {w.peripheral(a,didUpdateNotificationStateFor:tx,error:CBATTError(code:.insufficientAuthentication))}
   tx.isNotifying=true
 }
 drop(nil);let refusedAt=v.requests.count
 await refuse();precondition(!w.isOpen && !w.needsAttention)
 try? await Task.sleep(for:.seconds(2.6));precondition(v.requests.count==refusedAt+1)
 await refuse();precondition(w.needsAttention)
 try? await Task.sleep(for:.seconds(4.6));precondition(v.requests.count==refusedAt+1)
 w.retrySaved();verify(w,v,a,"A");precondition(w.isOpen && !w.needsAttention)
 print("PASS one refusal is retried, two wait for the user")
 // Early drops: with the app in the background no timer runs, so iOS must hold the connect at once.
 drop(nil);drop(nil);let early=v.requests.count
 w.enteredBackground();precondition(v.requests.count==early+1)
 drop(nil);precondition(v.requests.count==early+2)
 w.resumeIfIdle();verify(w,v,a,"A");precondition(w.isOpen)
 print("PASS background keeps a pending connect after an early drop")
 // The user's name for the box replaces its letter; a rename while linked is remembered.
 drop(nil);verify(w,v,a,"A",nm:"TNA-01")
 precondition(w.saved.first{$0.id==a.identifier}?.name=="GEOPIX-TNA-01" && w.preferredName=="GEOPIX-TNA-01")
 w.renamed(to:"GEOPIX-TNA-02");precondition(w.preferredName=="GEOPIX-TNA-02")
 drop(nil);verify(w,v,a,"A",nm:"bad");precondition(w.preferredName=="GEOPIX-A")
 print("PASS box name from Info, renamed, fallback to the letter")
 // A saved box renamed since the last link: its name on the air counts, without " REMOTE".
 func air(_ name:String){w.centralManager(v,didDiscover:a,advertisementData:[CBAdvertisementDataLocalNameKey:name],rssi:-50)}
 func savedName()->String?{w.saved.first{$0.id==a.identifier}?.name}
 drop(nil);w.scan();air("GEOPIX-TNA-01 REMOTE")
 precondition(savedName()=="GEOPIX-TNA-01" && w.found.first{$0.id==a.identifier}?.name=="GEOPIX-TNA-01")
 seen(w,v,a,-40);air("Other");precondition(savedName()=="GEOPIX-TNA-01")
 // Held by iOS as a phone remote: the name iOS knows replaces a letter name only.
 a.name="GEOPIX-OLD-09";v.held=[a];w.scan();precondition(savedName()=="GEOPIX-TNA-01")
 air("GEOPIX-B");precondition(savedName()=="GEOPIX-B")
 w.scan();precondition(savedName()=="GEOPIX-OLD-09")
 print("PASS saved name follows the box's Bluetooth name")
 // The box connects and does not even name its services: a new connection after a moment.
 w.stopScan();verify(w,v,a,"A");precondition(w.isOpen)
 var log=[String]();w.onLog={log.append($0)}
 drop(nil);a.state = .connected;w.centralManager(v,didConnect:a)
 let again=v.requests.count
 try? await Task.sleep(for:.seconds(0.6));precondition(a.state == .disconnected && log.contains("Box silent at: services"))
 try? await Task.sleep(for:.seconds(2.1));precondition(v.requests.count==again+1)
 verify(w,v,a,"A");precondition(w.isOpen)
 // Silent later on: asked once more on the same link.
 drop(nil);a.state = .connected;w.centralManager(v,didConnect:a);w.peripheral(a,didDiscoverServices:nil)
 let asked=a.asked
 try? await Task.sleep(for:.seconds(0.6));precondition(a.asked==asked+1 && a.state == .connected)
 verify(w,v,a,"A");precondition(w.isOpen)
 print("PASS a silent box is connected again or asked again")
 // Services changed while the link comes up: found again, and the link opens.
 drop(nil);a.state = .connected;w.centralManager(v,didConnect:a)
 w.peripheral(a,didDiscoverServices:nil)
 let changed=a.asked;w.peripheral(a,didModifyServices:a.services!);precondition(a.asked==changed+1)
 verify(w,v,a,"A");precondition(w.isOpen)
 // While open the link stays usable until the new characteristics arrive.
 w.peripheral(a,didModifyServices:a.services!);precondition(w.isOpen && w.send("{}"))
 w.peripheral(a,didDiscoverServices:nil);w.peripheral(a,didDiscoverCharacteristicsFor:a.services![0],error:nil)
 w.peripheral(a,didUpdateNotificationStateFor:a.services![0].characteristics![1],error:nil)
 precondition(w.isOpen && w.send("{}"))
 print("PASS changed services are read again, an open link stays open")
 // A tap on a saved box that stays silent starts over once by itself; a new box is left alone for its code.
 drop(nil);w.scan();w.connect(a.identifier);a.state = .connected;w.centralManager(v,didConnect:a)
 let taps=v.requests.count
 try? await Task.sleep(for:.seconds(2.4));precondition(v.requests.count==taps+1 && w.connectingID==a.identifier)
 a.state = .connected;w.centralManager(v,didConnect:a)
 try? await Task.sleep(for:.seconds(2.4));precondition(v.requests.count==taps+1 && w.connectingID==a.identifier)
 verify(w,v,a,"A");w.stopScan();precondition(w.isOpen)
 let new=CBPeripheral();v.cache.append(new)
 w.scan();w.connect(new.identifier);new.state = .connected;w.centralManager(v,didConnect:new)
 let alone=new.asked
 try? await Task.sleep(for:.seconds(2.4));precondition(new.asked==alone && w.connectingID==new.identifier && new.state == .connected)
 print("PASS a tap on a silent saved box starts over once, a new box is left alone")
 }
}
'''
name=(Path(__file__).resolve().parent.parent/"GeopixProCapture/Model/BoxName.swift").read_text()
with tempfile.TemporaryDirectory() as d:
 f=Path(d)/'BLE.swift'
 f.write_text(s+fake+name+test)
 subprocess.run(['swiftc','-swift-version','5','-parse-as-library',str(f),'-o',d+'/run'],check=True)
 env=dict(os.environ,GEOPIX_TEST_SUITE="TestGeo-"+str(uuid.uuid4()),HOME=d,XDG_CONFIG_HOME=d)
 subprocess.run([d+'/run'],check=True,env=env)
 env["GEOPIX_TEST_SUITE"]="TestGeo-"+str(uuid.uuid4())
 for mode in ['save','restore']:
    subprocess.run([d+'/run',mode],check=True,env=env)
