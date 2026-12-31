import SwiftUI
import CoreLocation
import AVFoundation
import Foundation

private let aqua = Color(red: 0.41, green: 0.85, blue: 1.0)
private let navy = Color(red: 0.04, green: 0.08, blue: 0.14)
private let panel = Color(red: 0.09, green: 0.16, blue: 0.25)

struct CarPreferences: Codable {
    var limit = 60
    var sound = true
    var plate = ""
    var inspection = ""
    var insurance = ""
    var service = ""
}
struct TripEntry: Codable, Identifiable {
    var id = UUID()
    var date = Date()
    var km: Double
    var seconds: Double
}
struct TravelData: Codable {
    var preferences = CarPreferences()
    var tripKm = 0.0
    var todayKm = 0.0
    var seconds = 0.0
    var day = Date()
    var history: [TripEntry] = []
}

final class DriveModel: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let shared = DriveModel()
    @Published private(set) var position: CLLocation?
    private var spoken: [String:Date] = [:]
    private var greeted = false
    @Published var data = TravelData()
    @Published private(set) var speed: Double?
    @Published private(set) var running = false
    @Published private(set) var status = "GPS chưa bật"
    private let manager = CLLocationManager()
    private let speaker = AVSpeechSynthesizer()
    private var last: CLLocation?
    private var lastWarning = Date.distantPast
    private let key = "tuan.auto.ios.native.v1"

    override init() {
        super.init()
        if let saved = UserDefaults.standard.data(forKey: key),
           let decoded = try? JSONDecoder().decode(TravelData.self, from: saved) { data = decoded }
        checkDay()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.activityType = .automotiveNavigation
        manager.distanceFilter = kCLDistanceFilterNone
    }
    var over: Bool { (speed ?? 0) > Double(data.preferences.limit) }
    var average: Double { data.seconds > 0 ? data.tripKm * 3600 / data.seconds : 0 }
    func persist() {
        if let saved = try? JSONEncoder().encode(data) { UserDefaults.standard.set(saved, forKey: key) }
    }
    func checkDay() {
        if !Calendar.current.isDateInToday(data.day) { data.todayKm = 0; data.day = Date(); persist() }
    }
    func start() {
        checkDay()
        running = true
        last = nil
        status = "Đang chờ GPS…"
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways: manager.startUpdatingLocation()
        case .denied, .restricted: stop("Chưa có quyền vị trí. Mở Cài đặt iPhone để cấp quyền.")
        @unknown default: stop("Không xác định được quyền GPS.")
        }
    }
    func stop(_ message: String = "GPS đã dừng") {
        manager.stopUpdatingLocation()
        CarLink.screen?.pauseGuidance()
        position = nil
        running = false
        speed = nil
        last = nil
        status = message
        persist()
    }
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard running else { return }
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways: manager.startUpdatingLocation()
        case .denied, .restricted: stop("Chưa cấp quyền GPS. Kiểm tra Cài đặt iPhone.")
        default: break
        }
    }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard running else { return }
        speed = nil; last = nil
        if (error as? CLError)?.code == .denied { stop("Chưa cấp quyền vị trí.") }
        else { status = "Không có tín hiệu GPS. Thử ở ngoài trời." }
    }
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard running, let point = locations.last else { return }
        guard point.horizontalAccuracy >= 0, point.horizontalAccuracy <= 25,
              abs(point.timestamp.timeIntervalSinceNow) < 5 else {
            speed = nil; last = nil; status = "Tín hiệu GPS yếu"; return
        }
        checkDay()
        var current: Double? = point.speed >= 0 ? point.speed * 3.6 : nil
        if let prior = last {
            let dt = point.timestamp.timeIntervalSince(prior.timestamp)
            let meters = point.distance(from: prior)
            if dt > 0 && dt <= 30 && meters < dt * 70 {
                if current == nil && meters > max(4, point.horizontalAccuracy / 3) { current = meters / dt * 3.6 }
                if let v = current, v.isFinite, v >= 3, v <= 250, meters > max(3, point.horizontalAccuracy / 4) {
                    data.tripKm += meters / 1000
                    data.todayKm += meters / 1000
                    data.seconds += dt
                    persist()
                }
            }
        }
        last = point
        if !greeted && data.preferences.sound {
            greeted = true
            let name=UserDefaults.standard.string(forKey:"driver") ?? ""
            speak("Xin chào "+name+". Chúc bạn một chuyến đi an toàn.")
        }
        speed = current.flatMap { $0.isFinite && $0 >= 0 && $0 <= 250 ? $0 : nil }
        position = point
        status = over ? "Vượt mốc \(data.preferences.limit) km/h" : "GPS hoạt động · ±\(Int(point.horizontalAccuracy)) m"
        if over && data.preferences.sound && Date().timeIntervalSince(lastWarning) > 15 {
            lastWarning = Date()
            speak("Bạn đang vượt mốc tốc độ \(data.preferences.limit) ki lô mét một giờ")
        }
    }
    func speak(_ message: String, preview: (String,Double,Double)? = nil) {
        if preview == nil {
            guard Date().timeIntervalSince(spoken[message] ?? .distantPast)>10 else{return}
            spoken[message]=Date()
        }
        let utterance = AVSpeechUtterance(string: message)
        let candidates = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("vi") && $0.gender != .male }
        let saved = preview?.0 ?? UserDefaults.standard.string(forKey:"voice")
        utterance.voice = candidates.first { $0.identifier == saved } ?? candidates.first { $0.gender == .female } ?? candidates.first
        let pitch=preview?.2 ?? UserDefaults.standard.double(forKey:"pitch")
        utterance.pitchMultiplier = Float(pitch>0 ? pitch : 1)
        let rate=preview?.1 ?? UserDefaults.standard.double(forKey:"rate")
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * Float(rate>0 ? rate : 1)
        speaker.speak(utterance)
    }
    func resetTrip() {
        if data.tripKm > 0 || data.seconds > 0 {
            data.history.insert(TripEntry(km: data.tripKm, seconds: data.seconds), at: 0)
            data.history = Array(data.history.prefix(50))
        }
        data.tripKm = 0; data.seconds = 0; last = nil; persist()
    }
    func setPreferences(_ p: CarPreferences) { data.preferences = p; persist() }
}

@main
struct TuanHUSTiOSApp: App {
    @StateObject private var drive = DriveModel.shared
    var body: some Scene {
        WindowGroup { CarDashboard(model: drive).preferredColorScheme(.dark) }
    }
}

struct CarDashboard: View {
    @AppStorage("dashboardTheme") private var theme = 0
    @ViewBuilder private var backdrop: some View {
        switch theme {
        case 1:
            GeometryReader { geo in
                Image("tet_hust").resizable().scaledToFill().frame(width:geo.size.width,height:geo.size.height).clipped()
            }
        case 2: LinearGradient(colors:[navy,Color(red:0.02,green:0.4,blue:0.47)],startPoint:.topLeading,endPoint:.bottomTrailing)
        case 3: LinearGradient(colors:[Color(red:0.54,green:0.19,blue:0.1),navy],startPoint:.top,endPoint:.bottom)
        default: navy
        }
    }
    @ObservedObject var model: DriveModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var showSettings = false
    @State private var showReset = false
    @State private var resumeGPS=false
    @State private var mapOpen=false
    @State private var mapFull=false
    @State private var ratio:CGFloat=0.4
    @AppStorage("dial") private var dial = 0
    private let columns = [GridItem(.flexible()), GridItem(.flexible())]
    var body: some View {
        VStack(spacing:0) {
            if mapOpen {
                HStack {
                    Button("Đồng hồ"){mapOpen=false;mapFull=false}
                    Spacer()
                    Button(model.running ? "Dừng GPS":"Bật GPS"){if model.running {model.stop()} else {model.start()}}
                    Spacer()
                    Button(mapFull ? "Chia đôi":"Toàn màn"){mapFull.toggle()}
                }.font(.subheadline.bold()).padding(.horizontal,12).frame(height:40)
            }
            GeometryReader { geo in
                let wide=geo.size.width>geo.size.height
                let part=mapFull ? CGFloat.zero : ratio
                ZStack(alignment:.topLeading){
                    dashboard.frame(width:mapOpen && wide ? geo.size.width*part : geo.size.width,
                        height:mapOpen && !wide ? geo.size.height*part : geo.size.height)
                        .clipped().opacity(mapFull ? 0:1).allowsHitTesting(!mapFull)
                    if mapOpen {
                        Navigator(drive:model)
                            .frame(width:wide ? geo.size.width*(1-part):geo.size.width,
                                   height:wide ? geo.size.height:geo.size.height*(1-part))
                            .offset(x:wide ? geo.size.width*part:0,y:wide ? 0:geo.size.height*part)
                        if !mapFull {
                            Capsule().fill(aqua).frame(width:wide ? 5:54,height:wide ? 54:5).padding(10).contentShape(Rectangle())
                                .position(x:wide ? geo.size.width*part:geo.size.width/2,y:wide ? geo.size.height/2:geo.size.height*part)
                                .gesture(DragGesture(coordinateSpace:.named("panels")).onChanged { value in
                                    let v=wide ? value.location.x/geo.size.width:value.location.y/geo.size.height
                                    ratio=min(0.62,max(0.28,v))
                                })
                        }
                    }
                }.coordinateSpace(name:"panels")
            }
        }.background(backdrop.ignoresSafeArea()).tint(aqua)
    }
    private var dashboard:some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Tuấn Auto").font(.title2.bold())
                        Text("CarDash · iOS 2.9.39").font(.caption).foregroundColor(.secondary)
                    }
                    Spacer()
                    TimelineView(.periodic(from: Date(), by: 1)) { context in
                        Text(context.date, style: .time).font(.title3.monospacedDigit())
                    }
                    Button { showSettings = true } label: { Image(systemName: "gearshape.fill").font(.title2).padding(8) }
                }
                if !mapOpen {
                    Button {
                        if !model.running {model.start()}
                        mapOpen=true
                    } label: { Label("Tuấn Map · Tìm đường",systemImage:"location.fill").font(.headline).frame(maxWidth:.infinity) }
                    .buttonStyle(.borderedProminent).controlSize(.large).tint(aqua).foregroundColor(navy)
                }
                VStack(spacing: 14) {
                    ZStack {
                        let accent = [aqua,Color.green,Color.orange,Color.cyan,Color.yellow,Color.mint,Color.pink,Color.indigo][dial % 8]
                        Circle().trim(from: 0, to: 0.75).stroke(panel.opacity(0.9), style: StrokeStyle(lineWidth: 19, lineCap: .round)).rotationEffect(.degrees(135))
                        Circle().trim(from: 0, to: CGFloat(min((model.speed ?? 0) / 160, 1) * 0.75)).stroke(model.over ? Color.red : accent, style: StrokeStyle(lineWidth: 19, lineCap: .round)).rotationEffect(.degrees(135))
                        if dial>=2 {
                            ForEach(0..<33,id: \.self) { tick in
                                Rectangle().fill(accent).frame(width:tick%4==0 ? 3:1,height:tick%4==0 ? 12:6)
                                    .offset(y:-92).rotationEffect(.degrees(-135+Double(tick)*270/32))
                            }
                        }
                        if dial%2==1 {
                            Capsule().fill(accent).frame(width:5,height:33).offset(y:-86)
                                .rotationEffect(.degrees(-135+min(1,(model.speed ?? 0)/160)*270))
                        }
                        VStack(spacing: 5) {
                            Text(model.speed.map { String(Int($0.rounded())) } ?? "--")
                                .font(.system(size: 76, weight: .heavy, design: .rounded)).monospacedDigit().foregroundColor(model.over ? .red : .white)
                            Text("KM/H").font(.caption.bold()).tracking(3).foregroundColor(.secondary)
                            Text("\(model.data.preferences.limit)").font(.headline.bold()).foregroundColor(.black)
                                .frame(width: 44, height: 44).background(Color.white).clipShape(Circle()).overlay(Circle().stroke(Color.red, lineWidth: 4))
                        }
                    }.frame(width: 212, height: 212).frame(maxWidth: .infinity)
                    .contentShape(Rectangle()).onTapGesture{dial=(dial+1)%8}
                    Text("Mốc cá nhân · Chạm để đổi mặt").font(.caption2).foregroundColor(.secondary)
                    Text(model.status).font(.footnote).foregroundColor(model.over ? .red : .secondary).multilineTextAlignment(.center)
                    HStack {
                        Button { model.running ? model.stop() : model.start() } label: {
                            Text(model.running ? "Dừng GPS" : "Bật GPS / bắt đầu").bold().frame(maxWidth: .infinity)
                        }.buttonStyle(.borderedProminent).tint(model.running ? .red : aqua).foregroundColor(navy).controlSize(.large)
                        Button { model.speak("Tuấn Auto, chúc bạn một chuyến đi an toàn") } label: { Image(systemName: "speaker.wave.2.fill").padding(8) }.buttonStyle(.bordered).tint(aqua)
                    }
                    LazyVGrid(columns: columns, spacing: 9) {
                        metric("CHUYẾN ĐI", String(format: "%.2f km", model.data.tripKm))
                        metric("HÔM NAY", String(format: "%.2f km", model.data.todayKm))
                        metric("THỜI GIAN LÁI", duration(model.data.seconds))
                        metric("TỐC ĐỘ TB", String(format: "%.0f km/h", model.average))
                    }
                    Button("Lưu & đặt lại chuyến đi") { showReset = true }.font(.footnote.bold()).foregroundColor(aqua)
                    Button("Tạm biệt"){model.speak("Tạm biệt. Hẹn gặp lại bạn trên chuyến đi tiếp theo.")}.foregroundColor(aqua)
                    Text("Mốc tốc độ do bạn nhập. Không thay thế đồng hồ xe hoặc biển báo. GPS chỉ ghi khi app đang mở.").font(.caption2).foregroundColor(.secondary)
                }.padding(16).background(RoundedRectangle(cornerRadius: 22).fill(panel.opacity(theme == 0 ? 1 : 0.73)))
                VStack(alignment: .leading, spacing: 12) {
                    Text("Ứng dụng nhanh").font(.headline)
                    HStack(spacing: 8) {
                        mapTile("Apple Maps", "map.fill", "https://maps.apple.com/")
                        mapTile("Google Maps", "location.fill", "https://maps.google.com/")
                        mapTile("Waze", "arrow.triangle.turn.up.right.diamond.fill", "https://www.waze.com/live-map/")
                    }
                    HStack(spacing:8) {
                        mapTile("YouTube","play.rectangle.fill","https://m.youtube.com/")
                        mapTile("TikTok","music.note","https://www.tiktok.com/")
                        mapTile("VTVgo","tv","https://vtvgo.vn/")
                    }
                }.padding(16).background(RoundedRectangle(cornerRadius: 20).fill(panel.opacity(theme == 0 ? 1 : 0.73)))
                VStack(alignment: .leading, spacing: 10) {
                    HStack { Text("Thông tin xe").font(.headline); Spacer(); Button("Cài đặt") { showSettings = true }.font(.footnote.bold()).foregroundColor(aqua) }
                    info("Biển số", model.data.preferences.plate.isEmpty ? "Chưa thiết lập" : model.data.preferences.plate)
                    info("Đăng kiểm", due(model.data.preferences.inspection))
                    info("Bảo hiểm", due(model.data.preferences.insurance))
                    info("Bảo dưỡng", due(model.data.preferences.service))
                }.padding(16).background(RoundedRectangle(cornerRadius: 20).fill(panel.opacity(theme == 0 ? 1 : 0.73)))
                VStack(alignment: .leading, spacing: 8) {
                    Text("Nhật ký chuyến đi").font(.headline)
                    if model.data.history.isEmpty { Text("Chưa có chuyến đi được lưu.").font(.footnote).foregroundColor(.secondary) }
                    ForEach(model.data.history.prefix(12)) { trip in
                        HStack { Text(trip.date, style: .date).font(.caption); Spacer(); Text(String(format: "%.2f km", trip.km)).bold(); Text(duration(trip.seconds)).font(.caption) }
                        Divider()
                    }
                }.padding(16).background(RoundedRectangle(cornerRadius: 20).fill(panel.opacity(theme == 0 ? 1 : 0.73)))
                Text("CarPlay thử nghiệm · cần quyền của Apple. Không thao tác khi đang lái xe.").font(.caption2).foregroundColor(.secondary).frame(maxWidth: .infinity)
            }.padding(16).frame(maxWidth: 700).frame(maxWidth: .infinity)
        }.background(backdrop.ignoresSafeArea()).tint(aqua)
        .sheet(isPresented: $showSettings) { CarSettings(preferences: model.data.preferences) { model.setPreferences($0) } }
        .alert("Lưu và đặt lại chuyến đi?", isPresented: $showReset) {
            Button("Hủy", role: .cancel) {}
            Button("Lưu chuyến đi") { model.resetTrip() }
        } message: { Text("Số km hôm nay vẫn được giữ.") }
        .onChange(of: scenePhase) { phase in
            if phase == .background && CarLink.screen == nil && model.running { resumeGPS=true;model.stop("GPS đã dừng khi rời ứng dụng") }
            if phase == .active { model.checkDay();if resumeGPS {resumeGPS=false;model.start()} }
        }
    }
    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.caption2.bold()).foregroundColor(.secondary)
            Text(value).font(.title3.bold()).monospacedDigit().minimumScaleFactor(0.6).lineLimit(1)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(12).background(RoundedRectangle(cornerRadius: 12).fill(navy))
    }
    private func mapTile(_ title: String, _ symbol: String, _ url: String) -> some View {
        Link(destination: URL(string: url)!) {
            VStack(spacing: 8) { Image(systemName: symbol).font(.title2).foregroundColor(aqua); Text(title).font(.caption2.bold()).lineLimit(1).minimumScaleFactor(0.7).foregroundColor(.white) }
                .frame(maxWidth: .infinity).padding(.vertical, 13).background(RoundedRectangle(cornerRadius: 12).fill(navy))
        }
    }
    private func info(_ label: String, _ value: String) -> some View {
        HStack { Text(label).font(.subheadline); Spacer(); Text(value).font(.caption).foregroundColor(.yellow).multilineTextAlignment(.trailing) }
    }
}

func duration(_ seconds: Double) -> String {
    let minutes = Int(max(0, seconds) / 60)
    return String(format: "%02d:%02d", minutes / 60, minutes % 60)
}
func parsedDate(_ text: String) -> Date? {
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; f.isLenient = false
    if let date = f.date(from: text), f.string(from: date) == text { return date }; return nil
}
func due(_ text: String) -> String {
    guard let date = parsedDate(text) else { return "Chưa thiết lập" }
    let cal = Calendar.current
    let days = cal.dateComponents([.day], from: cal.startOfDay(for: Date()), to: cal.startOfDay(for: date)).day ?? 0
    return text + (days < 0 ? " · Quá \(-days) ngày" : days == 0 ? " · Hôm nay" : " · Còn \(days) ngày")
}

struct CarSettings: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: CarPreferences
    @State private var invalidDate = false
    @State private var driver = UserDefaults.standard.string(forKey:"driver") ?? ""
    @State private var pitch = UserDefaults.standard.object(forKey:"pitch") as? Double ?? 1.0
    @State private var rate = UserDefaults.standard.object(forKey:"rate") as? Double ?? 1.0
    @State private var theme = UserDefaults.standard.integer(forKey:"dashboardTheme")
    @State private var voice = UserDefaults.standard.string(forKey:"voice").flatMap { AVSpeechSynthesisVoice(identifier:$0)?.gender == .male ? nil : $0 } ?? ""
    @State private var tolerance = UserDefaults.standard.integer(forKey:"tolerance")
    let onSave: (CarPreferences) -> Void
    init(preferences: CarPreferences, onSave: @escaping (CarPreferences) -> Void) { _draft = State(initialValue: preferences); self.onSave = onSave }
    var body: some View {
        NavigationView {
            Form {
                Section("Giao diện") {
                    Picker("Chủ đề", selection:$theme) {
                        Text("Xanh đêm").tag(0)
                        Text("Tết đoàn viên").tag(1)
                        Text("Biển san hô").tag(2)
                        Text("Hoàng hôn").tag(3)
                    }
                }
                Section("Tốc độ") {
                    Stepper("Mốc: \(draft.limit) km/h", value: $draft.limit, in: 10...160, step: 5)
                    Toggle("Cảnh báo giọng nói", isOn: $draft.sound)
                }
                Section("Tuấn Map") {
                    Stepper("Ngưỡng nhắc vượt biển: +\(tolerance) km/h",value:$tolerance,in:0...15)
                    Text("Vị trí được dùng để tải dữ liệu OpenStreetMap. Khi bấm Đi, điểm đầu và đích được gửi đến Valhalla. Biển báo chỉ hiện khi có dữ liệu.").font(.caption)
                }
                Section("Giọng nói") {
                    Picker("Giọng Việt",selection:$voice) {
                        Text("Hệ thống").tag("")
                        ForEach(AVSpeechSynthesisVoice.speechVoices().filter{$0.language.hasPrefix("vi") && $0.gender != .male},id:\.identifier){ v in Text(v.name).tag(v.identifier) }
                    }
                    Text("Tốc độ đọc \(Int((rate*100).rounded()))%")
                    Slider(value:$rate,in:0.6...1.4,step:0.05)
                    Text("Cao độ \(Int((pitch*100).rounded()))%")
                    Slider(value:$pitch,in:0.85...1.15,step:0.01)
                    Button("Thử giọng nhẹ, rõ chữ") {
                        rate=0.92
                        pitch=0.97
                        DriveModel.shared.speak("Xin kính chào quý khách. Xe đã đến điểm dừng.",preview:(voice,0.92,0.97))
                    }
                    Button("Nghe thử giọng đang chỉnh") {
                        DriveModel.shared.speak("Xin kính chào quý khách. Xe đã đến điểm dừng.",preview:(voice,rate,pitch))
                    }
                }
                Section("Xe") {
                    TextField("Tên tài xế",text:$driver)
                    TextField("Biển số", text: $draft.plate)
                    TextField("Đăng kiểm: YYYY-MM-DD", text: $draft.inspection)
                    TextField("Bảo hiểm: YYYY-MM-DD", text: $draft.insurance)
                    TextField("Bảo dưỡng: YYYY-MM-DD", text: $draft.service)
                    Text("Ngày tháng theo năm-tháng-ngày, ví dụ 2027-01-20. Để trống nếu chưa có thông tin.").font(.caption).foregroundColor(.secondary)
                }
            }.navigationTitle("Cài đặt").toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Hủy") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu") {
                        let dates = [draft.inspection, draft.insurance, draft.service]
                        if dates.contains(where: { !$0.isEmpty && parsedDate($0) == nil }) { invalidDate = true; return }
                        let u=UserDefaults.standard
                        u.set(driver,forKey:"driver");u.set(rate,forKey:"rate");u.set(pitch,forKey:"pitch")
                        u.set(theme,forKey:"dashboardTheme");u.set(voice,forKey:"voice");u.set(tolerance,forKey:"tolerance")
                        onSave(draft); dismiss()
                    }.font(.headline)
                }
            }.alert("Ngày không hợp lệ", isPresented: $invalidDate) { Button("OK", role: .cancel) {} } message: { Text("Nhập ngày theo định dạng YYYY-MM-DD.") }
        }.navigationViewStyle(.stack)
    }
}
