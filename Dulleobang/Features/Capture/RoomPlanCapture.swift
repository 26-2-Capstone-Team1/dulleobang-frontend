import ARKit
import Combine
import RoomPlan
import SwiftUI

/// LiDAR 기기 전용: RoomPlan 을 "우리 ARSession" 위에서 돌린다 (iOS 17 custom ARSession).
/// → RoomPlan 결과(벽·문·창·가구 + 치수)와 CaptureRecorder 의 프레임/포즈가 같은 월드 좌표계를 공유한다.
///   AI 팀원은 roomplan_structure.json 을 구조 추출의 정답(ground truth)이나 대체값으로 쓸 수 있다.
/// RoomCaptureView 없이 RoomCaptureSession 만 쓴다 (12.04): 카메라 화면은 ARCameraView 가 그리고 (파란 덮개, 흰 그물, 흰 선),
/// RoomPlan 의 안내는 촬영 화면의 짧은 알림으로 띄우며, 끝난 뒤 방 구조는 RoomBuilder 로 만든다
final class RoomPlanController: NSObject, ObservableObject, RoomCaptureSessionDelegate {
    @Published private(set) var result: CapturedRoom?
    @Published private(set) var errorMessage: String?
    private var capture: RoomCaptureSession?
    private var running = false
    private var discardResult = false                            // 화면을 닫아 그만둔 촬영 (방 구조를 만들지 않는다)
    /// 스캔 중 RoomPlan 이 가구 상자를 고칠 때마다 (메인 스레드) → 가구 전체 사진 점검 (CaptureRecorder.updateFurniture)
    var onFurniture: (([FurnitureBox]) -> Void)?
    var onWalls: (([CoverageWall]) -> Void)?                     // 스캔 중 벽 갱신 (벽 · 바닥 커버리지)
    var onArea: ((Double?) -> Void)?                             // 스캔 중 넓이 (촬영 화면 왼쪽 위 '약 12㎡')
    var onOutline: ((RoomPlanExport.Outline) -> Void)?           // 스캔 중 벽, 가구 흰 선 (촬영 화면 카메라가 받는다)
    /// 마지막으로 받은 벽, 가구 선 (끝내기 전 3D 미리보기에 그린다)
    private(set) var latestOutline = RoomPlanExport.Outline()
    var onTip: ((Tip) -> Void)?                                  // RoomPlan 의 촬영 안내 (가운데 위 짧은 알림)

    /// RoomPlan 이 주는 촬영 안내 한 줄
    struct Tip: Equatable {
        let icon: String
        let text: String
    }

    static var isSupported: Bool { RoomCaptureSession.isSupported }

    /// 우리 ARSession 위에 RoomPlan 세션을 만든다 (촬영 화면을 열 때 한 번)
    func attach(_ session: ARSession) {
        guard capture == nil else { return }
        let c = RoomCaptureSession(arSession: session)
        c.delegate = self
        capture = c
    }

    func start() {
        result = nil
        errorMessage = nil
        discardResult = false
        latestOutline = RoomPlanExport.Outline()
        var config = RoomCaptureSession.Configuration()
        config.isCoachingEnabled = true                          // 안내(didProvide)를 받는다
        capture?.run(configuration: config)
        running = true
    }

    /// ARSession 은 멈추지 않고 스캔만 끝낸다 → 방 구조는 didEndWith 에서 RoomBuilder 로 만든다
    func stop() {
        guard running else { return }
        running = false
        capture?.stop(pauseARSession: false)
    }

    /// 촬영을 그만둘 때 (화면 닫기): 스캔을 멈추고 방 구조는 만들지 않는다
    func cancel() {
        onTip = nil
        guard running else { return }
        discardResult = true
        stop()
    }

    /// 후처리된 CapturedRoom 을 최대 timeout 초 기다린다
    @MainActor func waitForResult(timeout: Double = 45) async -> CapturedRoom? {
        let deadline = Date().addingTimeInterval(timeout)
        while result == nil && errorMessage == nil && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(200))
        }
        return result
    }

    /// RoomPlan 은 시작할 때 우리 세션을 자기 설정으로 다시 돌린다. 그 설정에 LiDAR 그물(.mesh)이나 깊이가 없으면 더해서 다시 돌린다
    /// (추적과 좌표계는 그대로). Apple 개발자 포럼에서 Polycam 개발자가 쓴 방법처럼 RoomPlan 의 didStart 뒤에 돌린다.
    /// 그물은 촬영 화면의 흰 그물과 파란 덮개에, 깊이는 프레임마다 저장하는 LiDAR 깊이에 쓴다. RoomPlan 설정에 이미 있던 깊이 종류
    /// (smoothedSceneDepth)는 바꾸지 않는다 (AI 가 받는 깊이가 그대로)
    private func addMeshAndDepth() {
        guard running, let ar = capture?.arSession,
              let config = ar.configuration?.copy() as? ARWorldTrackingConfiguration else { return }
        var added: [String] = []
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh), !config.sceneReconstruction.contains(.mesh) {
            config.sceneReconstruction.insert(.mesh)
            added.append("mesh")
        }
        if !config.frameSemantics.contains(.sceneDepth), !config.frameSemantics.contains(.smoothedSceneDepth),
           ARWorldTrackingConfiguration.supportsFrameSemantics(.smoothedSceneDepth) {
            config.frameSemantics.insert(.smoothedSceneDepth)
            added.append("smoothedSceneDepth")
        }
        #if DEBUG
        print("[RoomPlan] 시작 설정에 더함: \(added.isEmpty ? "없음" : added.joined(separator: ", "))")
        #endif
        if !added.isEmpty { ar.run(config) }
    }

    /// RoomPlan 안내 → 촬영 화면 문구 (normal 은 안내 없음)
    static func tip(for instruction: RoomCaptureSession.Instruction) -> Tip? {
        switch instruction {
        case .moveCloseToWall: return Tip(icon: "figure.walk", text: "벽에 조금 더 가까이 가 주세요")
        case .moveAwayFromWall: return Tip(icon: "figure.walk", text: "벽에서 조금 물러나 주세요")
        case .slowDown: return Tip(icon: "tortoise", text: "천천히 움직여 주세요")
        case .turnOnLight: return Tip(icon: "lightbulb", text: "어두워요. 불을 켜 주세요")
        case .lowTexture: return Tip(icon: "viewfinder", text: "무늬 없는 면만 보여요. 가구나 모서리가 함께 보이게 비춰 주세요")
        case .normal: return nil
        @unknown default: return nil
        }
    }

    // MARK: RoomCaptureSessionDelegate

    func captureSession(_ session: RoomCaptureSession, didStartWith configuration: RoomCaptureSession.Configuration) {
        DispatchQueue.main.async { [weak self] in self?.addMeshAndDepth() }
    }

    func captureSession(_ session: RoomCaptureSession, didUpdate room: CapturedRoom) {
        let boxes = RoomPlanExport.furniture(from: room)
        let walls = RoomPlanExport.coverageWalls(from: room)
        let area = RoomPlanExport.area(from: room)
        let outline = RoomPlanExport.outline(from: room)
        DispatchQueue.main.async { [weak self] in
            self?.onFurniture?(boxes)
            self?.onWalls?(walls)
            self?.onArea?(area)
            self?.latestOutline = outline
            self?.onOutline?(outline)
        }
    }

    func captureSession(_ session: RoomCaptureSession, didProvide instruction: RoomCaptureSession.Instruction) {
        guard let tip = Self.tip(for: instruction) else { return }
        DispatchQueue.main.async { [weak self] in self?.onTip?(tip) }
    }

    func captureSession(_ session: RoomCaptureSession, didEndWith data: CapturedRoomData, error: Error?) {
        let ended = error?.localizedDescription
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.running = false
            guard !self.discardResult else { return }
            do {
                self.result = try await RoomBuilder(options: [.beautifyObjects]).capturedRoom(from: data)
            } catch {
                self.errorMessage = ended ?? error.localizedDescription
            }
        }
    }
}

/// CapturedRoom → zip 에 넣을 파일들
enum RoomPlanExport {
    static func files(from room: CapturedRoom) -> [String: Data] {
        var files: [String: Data] = [:]
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let raw = try? JSONEncoder().encode(room) { files["roomplan.json"] = raw }            // Apple 원본 형식
        if let s = try? enc.encode(structure(from: room)) { files["roomplan_structure.json"] = s } // 우리 API 형식
        let usdz = FileManager.default.temporaryDirectory.appendingPathComponent("roomplan-\(UUID().uuidString).usdz")
        if (try? room.export(to: usdz)) != nil, let d = try? Data(contentsOf: usdz) {
            files["roomplan.usdz"] = d
            try? FileManager.default.removeItem(at: usdz)
        }
        return files
    }

    /// 가구 상자 (가구 전체 사진 점검용). 스캔 중 결과 · 최종 결과 모두 같은 변환
    static func furniture(from room: CapturedRoom) -> [FurnitureBox] {
        room.objects.map { o in
            FurnitureBox(id: o.identifier.uuidString, category: String(describing: o.category),
                         transform: o.transform, dimensions: o.dimensions)
        }
    }

    /// 벽 · 바닥 커버리지용 벽 (스캔 중 결과 · 최종 결과 같은 변환)
    static func coverageWalls(from room: CapturedRoom) -> [CoverageWall] {
        room.walls.map { s in
            CoverageWall(id: s.identifier.uuidString, transform: s.transform, width: s.dimensions.x, height: s.dimensions.y)
        }
    }

    /// 벽 → 바닥에서 본 선분 (x, z). 방 구조 파일과 스캔 중 넓이에 같이 쓴다
    static func wallSegments(from room: CapturedRoom) -> [Wall] {
        room.walls.map { s in
            let c = s.transform.columns.3.xyz, ux = s.transform.columns.0.xyz, half = s.dimensions.x / 2
            return Wall(id: s.identifier.uuidString,
                        from: [Double(c.x - ux.x * half), Double(c.z - ux.z * half)],
                        to: [Double(c.x + ux.x * half), Double(c.z + ux.z * half)],
                        height: Double(s.dimensions.y))
        }
    }

    /// 스캔 중 넓이 (㎡): 지금까지 찾은 벽으로 잰다 (Room.footprint, 벽이 닫힌 고리면 그 다각형). 벽이 셋 미만이면 nil
    static func area(from room: CapturedRoom) -> Double? {
        guard room.walls.count >= 3 else { return nil }
        return Room.footprint(of: wallSegments(from: room))?.area
    }

    /// 스캔 중 화면에 그릴 흰 선 (월드 좌표, 점 두 개씩 한 선). 벽, 문, 창, 뚫린 곳은 네 변이고 가구는 상자 모서리 열둘이다.
    /// 가구 선은 가까이서 화면을 가리지 않게 더 가늘게 그린다 (12.04 녹화에서 책상, 의자 상자가 굵어 화면을 덮었다)
    struct Outline: Equatable {
        var walls: [SIMD3<Float>] = []
        var objects: [SIMD3<Float>] = []
        var isEmpty: Bool { walls.isEmpty && objects.isEmpty }
    }

    static func outline(from room: CapturedRoom) -> Outline {
        var out = Outline()
        for s in room.walls + room.doors + room.windows + room.openings {
            out.walls += rectangleEdges(s.transform, width: s.dimensions.x, height: s.dimensions.y)
        }
        for o in room.objects { out.objects += boxEdges(o.transform, size: o.dimensions) }
        return out
    }

    /// 가운데가 transform 인 width × height 직사각형의 네 변 (로컬 x 가 가로, y 가 세로). 점 두 개씩 한 변
    static func rectangleEdges(_ t: simd_float4x4, width: Float, height: Float) -> [SIMD3<Float>] {
        let c = t.columns.3.xyz, x = t.columns.0.xyz * (width / 2), y = t.columns.1.xyz * (height / 2)
        func corner(_ sx: Float, _ sy: Float) -> SIMD3<Float> {
            var p = c
            p += x * sx
            p += y * sy
            return p
        }
        let a = corner(-1, -1), b = corner(1, -1), d = corner(1, 1), e = corner(-1, 1)
        return [a, b, b, d, d, e, e, a]
    }

    /// 가운데가 transform 인 상자(로컬 축 크기 size)의 모서리 열둘. 점 두 개씩 한 모서리
    static func boxEdges(_ t: simd_float4x4, size: SIMD3<Float>) -> [SIMD3<Float>] {
        let c = t.columns.3.xyz
        let x = t.columns.0.xyz * (size.x / 2), y = t.columns.1.xyz * (size.y / 2), z = t.columns.2.xyz * (size.z / 2)
        func corner(_ sx: Float, _ sy: Float, _ sz: Float) -> SIMD3<Float> {
            var p = c
            p += x * sx
            p += y * sy
            p += z * sz
            return p
        }
        let corners = [corner(-1, -1, -1), corner(1, -1, -1), corner(1, -1, 1), corner(-1, -1, 1),
                       corner(-1, 1, -1), corner(1, 1, -1), corner(1, 1, 1), corner(-1, 1, 1)]
        let edges = [(0, 1), (1, 2), (2, 3), (3, 0), (4, 5), (5, 6), (6, 7), (7, 4), (0, 4), (1, 5), (2, 6), (3, 7)]
        return edges.flatMap { [corners[$0.0], corners[$0.1]] }
    }

    /// GET /listings/{id}/space 의 roomGeometry + objects 와 같은 스키마로 변환
    struct Structure: Codable {
        var roomGeometry: RoomGeometry
        var roomDimensions: RoomDimensions
        var objects: [SceneObject]
    }

    static func structure(from room: CapturedRoom) -> Structure {
        let walls = wallSegments(from: room)
        func opening(_ s: CapturedRoom.Surface, _ type: String) -> Opening {
            Opening(id: s.identifier.uuidString, type: type, position: vec(s.transform.columns.3.xyz),
                    rotation: Rotation(yaw: yawDeg(s.transform)),
                    dimensions: Dimensions(width: Double(s.dimensions.x), height: Double(s.dimensions.y),
                                           depth: max(Double(s.dimensions.z), 0.1)))
        }
        let floorY = room.walls.map { Double($0.transform.columns.3.y - $0.dimensions.y / 2) }.min() ?? 0
        let ceilingH = room.walls.map { Double($0.dimensions.y) }.max() ?? 2.4
        let xs = walls.flatMap { [$0.from[0], $0.to[0]] }, zs = walls.flatMap { [$0.from[1], $0.to[1]] }
        let minX = xs.min() ?? -2, maxX = xs.max() ?? 2, minZ = zs.min() ?? -2, maxZ = zs.max() ?? 2
        let geometry = RoomGeometry(floorHeight: floorY, ceilingHeight: ceilingH, walls: walls,
                                    doors: room.doors.map { opening($0, "door") },
                                    windows: room.windows.map { opening($0, "window") },
                                    boundingBox: BoundingBox(min: Vec3(x: minX, y: floorY, z: minZ),
                                                             max: Vec3(x: maxX, y: floorY + ceilingH, z: maxZ)))
        let objects: [SceneObject] = room.objects.map { o in
            SceneObject(objectId: o.identifier.uuidString, category: String(describing: o.category),
                        position: vec(o.transform.columns.3.xyz), rotation: Rotation(yaw: yawDeg(o.transform)),
                        dimensions: Dimensions(width: Double(o.dimensions.x), height: Double(o.dimensions.y),
                                               depth: Double(o.dimensions.z)),
                        ownershipType: nil)
        }
        // 방 크기는 벽으로 잰다 (축에 맞춘 범위는 방이 비스듬하면 실제보다 크다, 11.19)
        let f = Room.footprint(of: walls)
        return Structure(roomGeometry: geometry,
                         roomDimensions: RoomDimensions(width: f?.width ?? maxX - minX, depth: f?.depth ?? maxZ - minZ, height: ceilingH,
                                                        area: f?.area ?? (maxX - minX) * (maxZ - minZ)),
                         objects: objects)
    }

    private static func vec(_ v: SIMD3<Float>) -> Vec3 { Vec3(x: Double(v.x), y: Double(v.y), z: Double(v.z)) }

    /// 로컬 x 축 = (cos yaw, -sin yaw) 규약 (CollisionChecker 와 동일)
    private static func yawDeg(_ t: simd_float4x4) -> Double {
        let ux = t.columns.0
        return Double(atan2(-ux.z, ux.x)) * 180 / .pi
    }
}
