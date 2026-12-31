import SwiftUI
import WebKit
import MapKit
import Speech
import AVFoundation

struct Navigator: UIViewRepresentable {
    @ObservedObject var drive: DriveModel
    func makeCoordinator() -> Bridge { Bridge(drive) }
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let bridge = context.coordinator
        config.userContentController.add(bridge, name: "car")
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = bridge
        bridge.web = view
        view.scrollView.isScrollEnabled = false
        if let url = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "nav") {
            view.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
        return view
    }
    func updateUIView(_ view: WKWebView, context: Context) { context.coordinator.update() }
    static func dismantleUIView(_ view: WKWebView, coordinator: Bridge) {
        view.configuration.userContentController.removeScriptMessageHandler(forName:"car")
        coordinator.cancel()
        if CarLink.bridge === coordinator { CarLink.bridge = nil }
        coordinator.search?.cancel()
        CarLink.reset()
    }
    final class Bridge: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        let drive: DriveModel
        weak var web: WKWebView?
        var ready = false
        var last = Date.distantPast
        var search: MKLocalSearch?
        var engine: AVAudioEngine?
        var task: SFSpeechRecognitionTask?
        var generation = 0
        var listening = false
        let recognizer = SFSpeechRecognizer(locale: Locale(identifier:"vi-VN"))
        init(_ drive: DriveModel) { self.drive = drive }
        func call(_ name:String,_ args:[Any]) {
            guard ready, JSONSerialization.isValidJSONObject(args),
                  let data = try? JSONSerialization.data(withJSONObject:args),
                  let text = String(data:data,encoding:.utf8) else { return }
            web?.evaluateJavaScript("window."+name+".apply(null,"+text+")",completionHandler:nil)
        }
        func webView(_ webView:WKWebView,didFinish navigation:WKNavigation!) { ready=true;CarLink.bridge=self;update() }
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            decisionHandler(action.request.url?.isFileURL == true ? .allow : .cancel)
        }
        func update() {
            guard ready,drive.running,let p=drive.position,p.timestamp>last else { return }
            last=p.timestamp
            let age=max(0,-p.timestamp.timeIntervalSinceNow*1000)
            let vel: Any = drive.speed.map { $0 as Any } ?? NSNull()
            let course: Any = p.course >= 0 && p.speed > 1.7 ? p.course as Any : NSNull()
            call("receiveGPS",[p.coordinate.latitude,p.coordinate.longitude,p.horizontalAccuracy,age,vel,course,UserDefaults.standard.integer(forKey:"tolerance")])
        }
        func userContentController(_ userContentController:WKUserContentController,didReceive message:WKScriptMessage) {
            guard message.frameInfo.isMainFrame,web?.url?.isFileURL==true,
                  let a=message.body as? [Any],let op=a.first as? String else {return}
            switch op {
            case "carMap": CarLink.receive(a) { [weak self] in self?.call("stopTrip",[]) }
            case "mic": if listening {cancel();call("addressState",["cancel",""])} else {listen()}
            case "stop": cancel()
            case "say":
                if let t=a.last as? String,drive.data.preferences.sound,!listening {drive.speak(String(t.prefix(200)))}
            case "traffic":
                if let text=a.last as? String,let url=URL(string:text),url.scheme=="https",url.host=="www.google.com" {UIApplication.shared.open(url)}
            case "find":
                guard a.count==3,let id=a[1] as? Int,let q=a[2] as? String else{return}
                search?.cancel()
                let request=MKLocalSearch.Request()
                request.naturalLanguageQuery=String(q.prefix(160))
                if let p=drive.position {request.region=MKCoordinateRegion(center:p.coordinate,latitudinalMeters:50000,longitudinalMeters:50000)}
                func perform(_ scoped: Bool) {
                    let active = MKLocalSearch(request:request)
                    search=active
                    active.start { [weak self, weak active] result,_ in
                    guard let self = self, let active = active, self.search === active else { return }
                    if scoped && (result?.mapItems.isEmpty ?? true) {
                        request.region=MKCoordinateRegion()
                        perform(false)
                        return
                    }
                    let rows:[[Any]]=(result?.mapItems ?? []).prefix(8).map { item in
                        let p=item.placemark
                        return [p.coordinate.latitude,p.coordinate.longitude,p.title ?? item.name ?? q]
                    }
                    self.call("reply",[id,rows])
                    self.search=nil
                    }
                }
                perform(drive.position != nil)
            case "fetch":
                guard a.count==3,let id=a[1] as? Int,let str=a[2] as? String,let url=URL(string:str),
                      url.scheme=="https",["valhalla1.openstreetmap.de","overpass-api.de"].contains(url.host ?? "") else{return}
                var req=URLRequest(url:url,timeoutInterval:16)
                if url.host=="valhalla1.openstreetmap.de" {
                    req.setValue("com.tuanhust.cardash",forHTTPHeaderField:"X-Client-Id")
                }
                req.setValue("TuanAuto-iOS/2.9.38 (https://github.com/atuannguyen189-it/Tuanhustauto89)",forHTTPHeaderField:"User-Agent")
                URLSession.shared.dataTask(with:req){ [weak self] data,res,_ in
                    var obj:Any=NSNull()
                    if let d=data,d.count<8000000,(res as? HTTPURLResponse)?.statusCode==200,let parsed=try? JSONSerialization.jsonObject(with:d) {obj=parsed}
                    DispatchQueue.main.async {self?.call("networkReply",[id,obj])}
                }.resume()
            default: break
            }
        }
        func cancel() {
            generation+=1;listening=false
            task?.cancel();task=nil
            if let engine=engine {
                engine.stop();engine.inputNode.removeTap(onBus:0);self.engine=nil
                try? AVAudioSession.sharedInstance().setActive(false,options:.notifyOthersOnDeactivation)
            }
        }
        func fail(){cancel();call("addressState",["error","Kiểm tra quyền micro và nhận dạng giọng nói"])}
        func listen() {
            listening=true;generation+=1
            let id=generation
            call("addressState",["start",""])
            SFSpeechRecognizer.requestAuthorization { [weak self] auth in
                DispatchQueue.main.async {
                    guard let self=self,self.generation==id else{return}
                    guard auth == .authorized else {self.fail();return}
                    AVAudioSession.sharedInstance().requestRecordPermission { [weak self] ok in
                        DispatchQueue.main.async {
                            guard let self=self,self.generation==id else{return}
                            if ok {self.record(id)} else {self.fail()}
                        }
                    }
                }
            }
        }
        func record(_ id:Int){
            guard let r=recognizer,r.isAvailable else{fail();return}
            do {
                let audio=AVAudioSession.sharedInstance()
                try audio.setCategory(.playAndRecord,mode:.default,options:[.defaultToSpeaker,.allowBluetooth])
                try audio.setActive(true)
                let e=AVAudioEngine(),request=SFSpeechAudioBufferRecognitionRequest()
                let input=e.inputNode,format=input.outputFormat(forBus:0)
                guard format.sampleRate>0,format.channelCount>0 else{try? audio.setActive(false);fail();return}
                input.installTap(onBus:0,bufferSize:1024,format:format){buffer,_ in request.append(buffer)}
                engine=e
                task=r.recognitionTask(with:request){[weak self] result,error in
                    DispatchQueue.main.async {
                        guard let self=self,self.generation==id else{return}
                        if let result=result {
                            let text=result.bestTranscription.formattedString
                            if result.isFinal {self.cancel();self.call("addressState",["result",text]);return}
                            self.call("addressState",["partial",text])
                        }
                        if error != nil {self.fail()}
                    }
                }
                try e.start()
                DispatchQueue.main.asyncAfter(deadline:.now()+7){[weak self] in
                    guard let self=self,self.generation==id else{return}
                    self.engine?.stop();request.endAudio()
                }
                DispatchQueue.main.asyncAfter(deadline:.now()+11){[weak self] in
                    guard let self=self,self.generation==id else{return}
                    self.cancel();self.call("addressState",["error","Chưa nghe rõ địa chỉ"])
                }
            } catch {fail()}
        }
    }
}
