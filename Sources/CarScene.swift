import CarPlay
import MapKit

// Both displays use the same route, instructions and voice queue.
enum CarLink {
    static weak var bridge: Navigator.Bridge?
    static weak var screen: CarScene?
    static var points = [CLLocationCoordinate2D]()
    static var stop: (() -> Void)?
    static func reset() {
        points.removeAll()
        stop = nil
        screen?.pauseGuidance()
    }
    static func receive(_ args: [Any], stopAction: @escaping () -> Void) {
        guard args.count >= 2, let kind = args[1] as? String else { return }
        func coordinate(_ p: [Double]) -> CLLocationCoordinate2D? {
            guard p.count == 2 else { return nil }
            let c = CLLocationCoordinate2D(latitude: p[0], longitude: p[1])
            return CLLocationCoordinate2DIsValid(c) ? c : nil
        }
        switch kind {
        case "route":
            reset()
            guard args.count == 3, let rows = args[2] as? [[Double]],
                  (2...200000).contains(rows.count) else { return }
            let path = rows.compactMap(coordinate)
            guard path.count == rows.count else { return }
            points = path
            stop = stopAction
        case "step":
            guard args.count == 9, let i = args[2] as? Int, i > 0, i < points.count,
                  let pair = args[3] as? [Double], let head = coordinate(pair),
                  let label = args[4] as? String, let meters = args[5] as? Double,
                  let remaining = args[6] as? Double, let time = args[7] as? Double,
                  let at = args[8] as? Double,
                  [meters,remaining,time,at].allSatisfy({ $0.isFinite && $0 >= 0 }) else { return }
            screen?.update(i, head, label, meters, remaining, time, at)
        case "lost": screen?.pauseGuidance()
        case "clear": reset()
        default: break
        }
    }
}

final class CarScene: UIResponder, CPTemplateApplicationSceneDelegate, MKMapViewDelegate, CPMapTemplateDelegate {
    private let map = MKMapView()
    private let template = CPMapTemplate()
    private var window: CPWindow?
    private var session: CPNavigationSession?
    private var trip: CPTrip?
    private var turn: CPManeuver?
    private var turnAt: Double?
    private var lastPoint: CLLocation?
    private var expiry: Timer?
    private var ready = false
    private var zoom: CLLocationDistance = 750

    func templateApplicationScene(_ scene: CPTemplateApplicationScene, didConnect controller: CPInterfaceController, to window: CPWindow) {
        self.window = window
        let root = UIViewController()
        root.view = map
        map.delegate = self
        map.showsUserLocation = true
        map.showsTraffic = true
        map.userTrackingMode = .followWithHeading
        window.rootViewController = root
        template.mapDelegate = self
        let recent = CPBarButton(title: "Gần đây") { [weak self, weak controller] _ in
            guard let self = self, let controller = controller else { return }
            self.showRecent(controller)
        }
        let dashboard = CPBarButton(title: "Tuấn HUST") { [weak self, weak controller] _ in
            guard let self = self, let controller = controller else { return }
            self.showDashboard(controller)
        }
        template.leadingNavigationBarButtons = [dashboard, recent]
        func button(_ symbol: String, _ action: @escaping (CarScene) -> Void) -> CPMapButton {
            let b = CPMapButton { [weak self] _ in if let self = self { action(self) } }
            b.image = UIImage(systemName: symbol)
            return b
        }
        template.mapButtons = [
            button("plus") { $0.changeZoom(0.6) },
            button("minus") { $0.changeZoom(1.7) },
            button("globe") { $0.map.mapType = $0.map.mapType == .standard ? .hybrid : .standard }
        ]
        controller.setRootTemplate(template, animated: false) { [weak self] ok, _ in
            guard let self = self, self.window != nil, ok else { return }
            self.ready = true
            CarLink.screen = self
        }
    }

    func templateApplicationScene(_ scene: CPTemplateApplicationScene, didDisconnect controller: CPInterfaceController, from window: CPWindow) {
        displayTimer?.invalidate()
        ready = false
        if CarLink.screen === self { CarLink.screen = nil }
        pauseGuidance()
        map.showsUserLocation = false
        map.delegate = nil
        window.rootViewController = nil
        self.window = nil
    }

    private var displayTimer: Timer?

    private func showDashboard(_ controller: CPInterfaceController) {
        let drive = DriveModel.shared
        let gps = CPListItem(text: "GPS", detailText: drive.status)
        let trip = CPListItem(text: "Chuyến đi", detailText: nil)
        let voice = CPListItem(text: "Giọng đọc", detailText: nil)
        let goodbye = CPListItem(text: "Tạm biệt", detailText: nil)
        trip.isEnabled = false
        let list = CPListTemplate(title: "Tuấn HUST", sections: [CPListSection(items: [gps,trip,voice,goodbye])])
        func refresh() {
            let valid = drive.position.map { abs($0.timestamp.timeIntervalSinceNow) < 5 } ?? false
            let speed = valid ? drive.speed.map { String(Int($0.rounded())) } ?? "—" : "—"
            gps.setText("\(speed) km/h · " + (drive.running ? "Dừng GPS" : "Bật GPS"))
            gps.setDetailText((!valid && drive.speed != nil ? "GPS yếu" : drive.status) + " · Mốc cá nhân \(drive.data.preferences.limit)")
            trip.setText(String(format: "Chuyến đi %.1f km · Hôm nay %.1f km", drive.data.tripKm, drive.data.todayKm))
            trip.setDetailText(String(format: "%d giờ %02d phút · TB %.0f km/h", Int(drive.data.seconds)/3600, Int(drive.data.seconds)/60%60, drive.average))
            voice.setText(drive.data.preferences.sound ? "Tắt giọng đọc" : "Bật giọng đọc")
        }
        gps.handler = { _, done in
            if drive.running { drive.stop() } else { drive.start() }
            done()
        }
        voice.handler = { _, done in
            drive.data.preferences.sound.toggle()
            drive.persist()
            done()
        }
        goodbye.handler = { _, done in
            if drive.data.preferences.sound { drive.speak("Tạm biệt. Hẹn gặp lại bạn trên chuyến đi tiếp theo.") }
            done()
        }
        refresh()
        displayTimer?.invalidate()
        displayTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak list, weak controller] timer in
            guard let list = list, controller?.topTemplate === list else { timer.invalidate(); return }
            refresh()
        }
        controller.pushTemplate(list, animated: true, completion: nil)
    }

    private func showRecent(_ controller: CPInterfaceController) {
        guard let bridge = CarLink.bridge, let web = bridge.web else {
            showPlaces([], controller, "Mở Tuấn Map trên iPhone khi đã đỗ xe")
            return
        }
        web.evaluateJavaScript("JSON.parse(NavHost.recent()).slice(0, 8)") { [weak self, weak controller] result, _ in
            guard let self = self, self.ready, let controller = controller else { return }
            self.showPlaces(result as? [[Any]] ?? [], controller, "Chưa có điểm đến gần đây")
        }
    }

    private func showPlaces(_ places: [[Any]], _ controller: CPInterfaceController, _ empty: String) {
        var items = [CPListItem]()
        for place in places {
            guard place.count == 3, let lat = place[0] as? Double, let lon = place[1] as? Double,
                  let name = place[2] as? String else { continue }
            let item = CPListItem(text: name, detailText: "Dẫn đường")
            item.handler = { [weak controller] _, done in
                defer { done() }
                guard let bridge = CarLink.bridge else { return }
                if !bridge.drive.running { bridge.drive.start() }
                controller?.popToRootTemplate(animated: true, completion: nil)
                bridge.call("carDestination", [lat,lon,name])
            }
            items.append(item)
        }
        if items.isEmpty {
            let info = CPListItem(text: empty, detailText: nil)
            info.isEnabled = false
            items.append(info)
        }
        let list = CPListTemplate(title: "Điểm đến gần đây", sections: [CPListSection(items: items)])
        controller.pushTemplate(list, animated: true, completion: nil)
    }

    private func changeZoom(_ factor: Double) {
        zoom = min(6000,max(160,zoom * factor))
        let camera = map.camera
        camera.centerCoordinateDistance = zoom
        map.setCamera(camera, animated: true)
    }

    func pauseGuidance() {
        expiry?.invalidate()
        expiry = nil
        session?.cancelTrip()
        session = nil
        trip = nil
        turn = nil
        turnAt = nil
        lastPoint = nil
        map.removeOverlays(map.overlays)
    }

    func mapTemplateDidCancelNavigation(_ mapTemplate: CPMapTemplate) {
        session = nil
        CarLink.stop?()
        CarLink.reset()
    }

    func update(_ index: Int, _ head: CLLocationCoordinate2D, _ label: String, _ meters: Double,
                _ remaining: Double, _ seconds: Double, _ at: Double) {
        guard ready, let destination = CarLink.points.last else { return }
        expiry?.invalidate()
        expiry = Timer.scheduledTimer(withTimeInterval: 12, repeats: false) { [weak self] _ in self?.pauseGuidance() }
        let point = CLLocation(latitude: head.latitude, longitude: head.longitude)
        if lastPoint.map({ point.distance(from: $0) >= 3 }) ?? true {
            let rest = [head] + CarLink.points[index...]
            map.removeOverlays(map.overlays)
            map.addOverlay(MKPolyline(coordinates: rest, count: rest.count))
            lastPoint = point
        }
        if session == nil {
            let choice = CPRouteChoice(summaryVariants: ["Tuấn Map"], additionalInformationVariants: ["Dẫn đường"], selectionSummaryVariants: ["Tuấn Map"])
            let item = MKMapItem(placemark: MKPlacemark(coordinate: destination))
            item.name = "Điểm đến"
            let current = CPTrip(origin: .forCurrentLocation(), destination: item, routeChoices: [choice])
            trip = current
            session = template.startNavigationSession(for: current)
        }
        guard let session = session, let trip = trip else { return }
        func estimate(_ m: Double, _ s: Double) -> CPTravelEstimates {
            CPTravelEstimates(distanceRemaining: Measurement(value: m, unit: UnitLength.meters), timeRemaining: s)
        }
        let next = estimate(meters, seconds * min(1,meters / max(remaining,1)))
        if turnAt != at {
            let instruction = CPManeuver()
            instruction.instructionVariants = [label]
            instruction.initialTravelEstimates = next
            turn = instruction
            turnAt = at
            session.upcomingManeuvers = [instruction]
        }
        if let turn = turn { session.updateEstimates(next, for: turn) }
        template.updateEstimates(estimate(remaining,seconds), for: trip)
    }

    func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
        let renderer = MKPolylineRenderer(overlay: overlay)
        renderer.strokeColor = .systemBlue
        renderer.lineWidth = 7
        return renderer
    }
}
