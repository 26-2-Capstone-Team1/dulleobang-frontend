import Combine
import Foundation
import UIKit

/// walk = 1인칭(방 안에서 둘러보기), overview = 평면뷰(위에서 내려다보기, 기울여 입체로도 볼 수 있음)
enum ViewMode: String { case walk, overview }

/// 1인칭 조작 설정 (설정 › 3D 둘러보기 · 1인칭 화면 오른쪽 눈높이 바). 뷰어(JS) DV.setWalkOptions 의 인자
struct WalkOptions: Encodable {
    var scheme: String          // "A" = 드래그 둘러보기 · 두 손가락 걷기, "B" = 왼쪽 조이스틱 · 오른쪽 둘러보기
    var eyeHeight: Double       // 발밑 바닥 위 눈높이 (m)
    var eyeBar = true           // 1인칭에서 오른쪽 눈높이 바 자리의 터치를 뷰어가 바로 넘겨준다 (앱이 바를 그린다)
    static let schemeKey = "walkScheme", eyeKey = "walkEyeHeight"
    static var current: WalkOptions {
        let d = UserDefaults.standard
        return WalkOptions(scheme: d.string(forKey: schemeKey) == "B" ? "B" : "A",
                           eyeHeight: (d.object(forKey: eyeKey) as? Double) ?? EyeHeightSlider.defaultHeight)
    }
}

/// 매물 3D 공간에 배치한 내 가구 하나
struct PlacedItem: Identifiable {
    let furniture: Furniture
    var x: Double
    var z: Double
    var yaw: Double
    /// 바닥에서 가구 밑면까지의 높이(m). 0 = 바닥에 놓임. 벽 선반 · 책상 위 스탠드처럼 띄워 놓을 때 (높이 축, 12.03)
    var elevation: Double = 0
    /// 이 가구를 받친 가구(내가 놓은 가구 · 기존 가구)의 id. nil = 바닥에 있거나 띄워 둔 것 (AI 팀 요청 9, 12.03)
    var supportedBy: String? = nil
    var collisions: [CollisionInfo] = []

    var id: String { furniture.furnitureId }
    var ok: Bool { collisions.isEmpty }
    var dims: Dimensions { furniture.dimensions ?? Dimensions(width: 1, height: 1, depth: 1) }
    var rect: Rect2D { .furniture(x: x, z: z, yaw: yaw, dims: dims) }
    /// 이 가구가 차지하는 높이 구간 (바닥 기준이 아니라 방 좌표의 y)
    func yRange(floorY: Double) -> ClosedRange<Double> { (floorY + elevation)...(floorY + elevation + dims.height) }
}

// JS 로 넘기는 페이로드 (viewer.js 의 DV.loadScene / DV.addFurniture 인자)
struct RoomPayload: Encodable {
    let floorY: Double, ceilingY: Double
    let bboxMin: Vec3, bboxMax: Vec3
    let walls: [Wall], doors: [Opening], windows: [Opening]
    let hasGeometry: Bool                       // false 면 뷰어가 방 메시 크기에서 범위를 잡는다
    init(_ r: Room) {
        floorY = r.floorY; ceilingY = r.ceilingY; bboxMin = r.bboxMin; bboxMax = r.bboxMax
        walls = r.walls; doors = r.doors; windows = r.windows
        hasGeometry = r.hasGeometry
    }
}

struct ScenePayload: Encodable {
    let meshUrl: String?                        // 방 메시 (room.glb · 면이 있는 PLY · OBJ). 있으면 이것을 그린다
    let objectModels: [String: String]          // objectId → 방과 따로 온 가구 GLB 주소 (‘가구 빼 보기’는 이 모델만 숨긴다)
    let splatUrl: String?
    let pointsUrl: String?
    let room: RoomPayload
    let objects: [SceneObject]
    let removed: [String]
    let sceneRemoved: [String]                  // 장면 파일에서 이미 빠져 있는 가구 (서버가 가구를 빼고 만든 입주 예상 PLY) → 뷰어가 다시 가리지 않는다
    let glass: [GlassPane]                      // 서버가 찾은 투명 유리 → 뷰어가 반투명 유리 상자로 그린다
    let mirrors: [MirrorPlane]                  // 거울 → 뷰어가 평면 반사로 그린다 (AI 팀 12.03)
    /// 이 장면의 표 (load 의 장면 번호). 뷰어가 이 장면의 이벤트(loaded · bounds · meshFailed · error · progress)에 붙여 돌려주고,
    /// 앞 장면에서 늦게 온 것은 ViewerController 가 버린다. nil = 표 없음 (파일 미리보기: 거르지 않는다)
    var token: Int? = nil
}

struct FurniturePayload: Encodable {
    let id: String, url: String                 // url == "box" 이면 GLB 없이 종류(kind)에 맞는 단순 모형을 그린다
    let dims: Dimensions
    let x: Double, z: Double, yaw: Double
    let elevation: Double                       // 바닥에서 밑면까지 (m)
    let label: String
    let kind: String?
}

/// 가구마다 방 안에서 그 가구를 비춘 작은 그림 (objectId → 그림, 노란 상자가 그 가구).
/// 같은 종류가 둘 이상이면(수납장 2개) 가구 구분 · 가구 빼기 목록에서 이름만으로는 어느 것인지 몰라서 붙인다 (11.19).
/// 뷰어(DV.objectShots)가 장면을 연 뒤 찍어 보내고, 장면을 다시 열면 지운다
@MainActor
final class ObjectShots: ObservableObject {
    @Published private(set) var images: [String: UIImage] = [:]
    private var takingSince: Date?

    /// 찍어 달라고 한 뒤 아직 안 왔다 (8초가 지나면 다시 부탁할 수 있다)
    var isTaking: Bool {
        get { takingSince.map { Date().timeIntervalSince($0) < 8 } ?? false }
        set { takingSince = newValue ? Date() : nil }
    }

    func reset() {
        images = [:]
        takingSince = nil
    }

    /// data:image/jpeg;base64,… → 그림
    func set(_ urls: [String: String]) {
        var out: [String: UIImage] = [:]
        for (id, url) in urls {
            guard let comma = url.firstIndex(of: ","),
                  let data = Data(base64Encoded: String(url[url.index(after: comma)...])),
                  let image = UIImage(data: data) else { continue }
            out[id] = image
        }
        images = out
        takingSince = nil
    }
}

/// 3D 탐색 + 입주 상태 + 가구 배치 화면의 상태와 규칙. 충돌 판정은 여기서(CollisionChecker) 하고 JS 는 색만 칠한다.
@MainActor
final class SpaceViewerModel: ObservableObject {
    enum RoomStateKind: Equatable { case current, movein(String) }     // movein(roomStateId)

    let listingId: String
    @Published private(set) var stateKind: RoomStateKind
    @Published var mode: ViewMode = .walk { didSet { viewer.call("setMode", mode.rawValue) } }
    @Published var overlay = true { didSet { viewer.call("setOverlay", overlay) } }
    @Published private(set) var loading: String? = "불러오는 중"
    @Published private(set) var eyeAdjusting = false       // 눈높이 바를 만지는 중 (바를 진하게)
    @Published private(set) var progress: Double?
    @Published var error: String?
    @Published var toast: String?
    /// 다른 기기에서 먼저 저장한 배치가 있어 저장이 막힘(412) → "덮어쓰기" 확인을 띄운다
    @Published var confirmOverwrite = false
    @Published private(set) var placed: [PlacedItem] = []
    @Published private(set) var selectedId: String?
    @Published private(set) var objects: [SceneObject] = []
    @Published private(set) var dimensionsText = ""
    /// 입주 상태를 만들 때 서버에 그대로 돌려보내는 기준 버전 (그 사이 바뀌면 409)
    private(set) var spaceVersion: Int?
    private(set) var objectsVersion: Int?
    /// 서버에서 마지막으로 받은 공간 버전 (장면을 못 열었어도). 화면이 "입주 예상 보기" 대상을 고를 때 쓴다 —
    /// spaceVersion 은 화면에 연 장면의 것이라 다시 촬영된 뒤 새 장면을 못 열면 옛 버전으로 남는다
    @Published private(set) var latestSpaceVersion: Int?
    /// 지금 화면에서 빠져 있는 가구 (입주 예상 상태일 때)
    private var removedIds: [String] = []
    /// ‘가구 빼 보기’에서 고른 가구 (서버에 만들기 전 미리보기). 창을 닫아도 3D 와 충돌 판정에서 계속 빼 두고,
    /// 다시 열면 고른 그대로 보인다. nil = 아직 안 골랐다. 지금 모습 ↔ 입주 예상을 바꾸면 버린다
    @Published private(set) var previewRemovedIds: [String]?
    /// 지금 3D 에서 빠져 있는 가구: 미리 빼 본 것, 없으면 보고 있는 입주 예상에서 빠진 것 (지금 모습이면 없음)
    var currentRemovedIds: [String] { previewRemovedIds ?? removedIds }
    /// 열려다 실패한 입주 상태 (만들기 실패 · 삭제됨 · 내 것이 아님). 화면이 "입주 예상 보기" 대상을 다시 찾는 신호
    @Published private(set) var unavailableRoomStateId: String?
    private var loadGeneration = 0
    /// 이 기기에서 못 연 방 메시 (읽기 실패 · 뷰어가 죽음). 이 화면에서는 다음 판 → 점구름(3DGS) 순서로 연다
    private var failedMeshes: Set<String> = []
    /// 지금 연 방 메시 (메시가 아니면 nil) · 그것을 못 열면 다음에 열 방 메시 · 메시 대신 열 점구름(3DGS)이 있는가
    private var openedMesh: String?
    private var nextMesh: String?
    private var hasPointsFallback = false
    /// 뷰어가 죽은 횟수 (점구름으로도 계속 죽으면 다시 열지 않고 알린다)
    private var crashCount = 0
    /// 불러오는 중에 또 불려도 옮겨 갈 가구 배치를 잃지 않게 잠시 보관 (다 다시 놓을 때까지 저장을 막는다: canSave)
    @Published private var pendingCarry: [PlacedItem]?
    /// 배치에는 있지만 3D 에 놓지 못한 가구 (되살리거나 다시 놓을 때 모델 · 가구 정보를 받지 못함: 네트워크 등).
    /// 화면에 없어도 저장할 때 그대로 넣어 서버의 배치에서 지워지지 않게 한다. 같은 가구를 다시 놓으면 빠지고,
    /// 저장된 배치를 처음부터 다시 되살릴 때(keepPlaced 아님) 비운다. 받침(놓인 가구)을 옮기면 같이 옮겨 가고(carryStack),
    /// 받침을 빼거나 받침이 없어지면 떨어진다(dropHeld · settleHeld)
    private var held: [Placement] = []
    /// held 가구 중 가구 정보(치수)를 아는 것 (다시 놓다 · 되살리다 모델을 못 받은 것): 그 자리를 새 가구의 빈자리 찾기와
    /// 충돌 판정에서 피한다 (화면에는 없지만 저장 때 그 자리에 들어간다)
    private var heldItems: [String: PlacedItem] = [:]
    private var heldGhosts: [PlacedItem] {
        held.compactMap { h in placed.contains { $0.id == h.furnitureId } ? nil : heldItems[h.furnitureId] }
    }

    let viewer = ViewerController()
    /// 가구 사진 (가구 구분 · 가구 빼기 목록)
    let shots = ObjectShots()
    private var shotsWanted = false
    private(set) var room: Room?
    private var names: [String: String] = [:]
    /// 가구 이름. 같은 이름이 둘 이상이면 번호를 붙인다 (수납장 1 · 수납장 2, 3D 라벨과 같음)
    var objectNames: [String: String] { Fmt.objectNames(objects) }
    private var initialPlacements: [Placement]?
    /// 저장하는 높이의 기준 바닥: 서버가 준 바닥 높이(floorHeight, 없으면 0). 뷰어가 방 메시에서 잡은 바닥(.bounds)은
    /// 장면을 열 때마다 늦게 오거나 달라질 수 있어서, Placement.position.y = baseFloorY + 띄운 높이로 저장 · 복원한다
    /// (매물 비교가 만든 배치도 같은 기준: y = floorHeight → 바닥)
    private var baseFloorY: Double = 0
    /// 뷰어에 loadScene 을 보낸 장면 번호: 가구는 그 장면이 보내진 뒤에만 뷰어에 넣는다 (먼저 넣으면 장면 정리가 지운다)
    private var sceneSentGeneration = -1
    /// 장면을 보내기 전에 실패한 장면 번호 (그 장면을 기다리던 가구는 버린다)
    private var failedGeneration = -1
    /// 뷰어에 장면이 하나라도 떠 있는가 (다시 열기가 실패해도 앞 장면은 화면에 남아 쓸 수 있다)
    private var hasScene = false
    /// 이번 되살리기에서 이미 다룬 저장 배치 (이어서 되살릴 때 건너뛴다: 그 사이 사용자가 뺀 가구가 되살아나지 않게)
    private var restoreHandled: Set<String> = []
    /// 사용자가 끌거나 돌렸는데 중력을 미룬 가구 (장면을 다시 여는 중 앞 장면에서 끌었다(moveCarried) · 받침이 아직 안 돌아왔다).
    /// 미룬 중력을 보는 settleOrphans 가 이 가구는 '사용자가 옮긴 것'으로 본다: 3D 에 없는 받침(held) 위라도 떨어진다
    private var movedWhileDeferred: Set<String> = []
    /// 끌기 한 번(final 전까지) 동안 실제로 자리가 바뀐 가구. 손가락을 움직이지 않은 탭도 뷰어는 final 을 보내므로
    /// 그것은 '옮긴 것'으로 치지 않는다 (탭만으로 3D 에 없는 받침 위의 가구가 떨어지지 않게)
    private var gestureMoved: Set<String> = []
    /// 저장된 배치를 아직 다 되살리지 못했다 (되살리는 중에 장면을 다시 열면 다음 장면이 이어서 되살린다)
    /// (저장 버튼은 이 동안 막는다: 일부만 되살린 목록으로 서버의 배치를 덮어쓰지 않게)
    @Published private(set) var restorePending = false
    /// 되살리는 저장 배치의 가구 id (목록을 받은 뒤에만, 못 받았으면 nil). 받침이 '아직 안 돌아왔다'고 보는 것은 이 목록에 있을 때뿐:
    /// 목록을 못 받은 채로는(저장은 막힌 채) 중력이 그대로 돈다 (사용자가 놓았다 뺀 받침 위의 가구가 떠 있지 않게)
    private var restoreIds: Set<String>?
    /// 방 구조가 없는 매물: 뷰어가 방 메시에서 바닥 · 천장을 잡았는가 (그 전의 천장은 어림값이라 띄운 높이를 깎지 않는다)
    private var boundsAdopted = false
    /// 가구 목록이 없는 장면: 뷰어가 방 메시에서 찾은 가구 윗면(.scanSurfaces)을 아직 안 알려 줬다. 그동안 그 윗면(scan-…)에 얹혀 있던
    /// 가구는 떨어뜨리지 않는다 (장면을 다시 열면 윗면 id 가 다시 정해진다: 알려 오면 같은 높이의 윗면에 다시 얹거나 떨어뜨린다)
    private var scanPending = false
    /// 방 메시에서 찾은 가구 윗면의 이름 (고른 가구 카드 · 겹침 문구)
    private static let scannedName = "기존 가구"

    init(listingId: String, state: RoomStateKind = .current, initialPlacements: [Placement]? = nil) {
        self.listingId = listingId
        self.stateKind = state
        self.initialPlacements = initialPlacements
        viewer.onEvent = { [weak self] ev in self?.handle(ev) }
    }

    var selected: PlacedItem? { placed.first { $0.id == selectedId } }
    /// 저장할 수 있는가: 저장된 배치를 다 되살렸고(restorePending) 장면을 다시 열며 가져가는 가구도 다 다시 놓았다(pendingCarry).
    /// 그 사이에 저장하면 일부만 놓인 목록으로 서버의 배치를 덮어쓴다. 3D 에 못 놓았지만 배치에 남은 가구(held)만 있어도 저장한다
    var canSave: Bool { !(placed.isEmpty && held.isEmpty) && !restorePending && pendingCarry == nil }
    var isMovein: Bool { if case .movein = stateKind { return true } else { return false } }
    func describe(_ item: PlacedItem) -> String { CollisionChecker.describe(item.collisions, names: names) }

    /// 고른 가구 카드의 높이 줄. 다른 가구 위에 얹힌 가구는 무엇 위인지 쓴다
    /// (12.04: 침대 위에 얹은 책상이 '바닥에서 90cm 띄움'으로 보여 공중에 띄운 것처럼 읽혔다)
    func heightText(_ item: PlacedItem) -> String {
        Self.heightText(elevation: item.elevation, supportName: item.supportedBy.map { names[$0] ?? "가구" })
    }

    nonisolated static func heightText(elevation: Double, supportName: String?) -> String {
        if elevation < 0.005 { return "바닥에 놓음" }
        if let supportName { return "\(supportName) 위에 얹음" }
        return "바닥에서 \(Int((elevation * 100).rounded()))cm 띄움"
    }

    /// 1인칭 눈높이 바의 최대값: 천장 − 0.15 m (방 높이를 모르면 2.4 m 천장으로 본다)
    var eyeHeightMax: Double { room.map { max(0.5, $0.ceilingY - $0.floorY - 0.15) } ?? 2.25 }

    /// 현재 시점의 처음 카메라 위치로 되돌린다 ("초기화")
    func resetView() { viewer.call("resetView") }

    // MARK: - 로딩

    /// keepPlaced: 입주 예상 ↔ 현재 모습을 오갈 때 저장 안 한 가구 배치를 그대로 가져간다.
    /// 불러오는 도중 다시 불리면(버튼을 연달아 누름) 나중 것만 반영한다
    /// revert: 새 장면을 보내기 전에 실패하고 앞 장면이 화면에 남아 있을 때, 바로(가구를 이어 되살리기 전에) 부른다 —
    /// 부른 쪽이 바꿔 둔 상태(입주 예상 · 미리 빼 본 가구)를 화면의 장면 것으로 되돌린다
    @discardableResult
    func load(keepPlaced: Bool = false, revert: (() -> Void)? = nil) async -> LoadOutcome {
        loadGeneration += 1
        let generation = loadGeneration
        func isStale() -> Bool { generation != loadGeneration }

        loading = "공간 정보 불러오는 중"
        progress = nil
        // 가져갈 가구: 화면에 있는 것 + 앞 장면이 아직 다시 놓지 못한 것 (다시 놓는 중에 또 다시 열어도 잃지 않게)
        let carried: [PlacedItem]? = keepPlaced
            ? placed + (pendingCarry ?? []).filter { c in !placed.contains { $0.id == c.id } } : nil
        // 화면의 장면에 그려진 가구: 배치 목록에 있는 것 (앞 load 가 다시 놓던 중이라 pendingCarry 에만 있는 것은 아직 안 그려졌다).
        // 장면을 보내기 전에 실패해 앞 장면이 남으면 이것만 바로 배치 목록에 되돌리고 나머지는 그 장면에 마저 놓는다 (catch)
        let drawn = Set(placed.map(\.id))
        pendingCarry = carried
        if !keepPlaced {
            restorePending = true
            restoreHandled = []
            restoreIds = nil
            movedWhileDeferred = []
            held = []                               // 서버의 배치를 처음부터 다시 되살린다 (저장했으면 그 가구도 서버 목록에 있다)
            heldItems = [:]
        }
        // 끌던 가구는 이제 pendingCarry 에 있다: 다시 열기 전에 이미 옮긴 것은 다시 놓은 뒤의 중력이 옮긴 것으로 보게 넘긴다
        // (손가락을 떼는 final 은 움직임 없이 올 수 있다. 다시 연 뒤에 옮긴 것은 moveCarried 가 적는다)
        if keepPlaced { movedWhileDeferred.formUnion(gestureMoved) }
        placed = []
        gestureMoved = []
        selectedId = nil
        var fellBackToCurrent = false               // 볼 수 없는 입주 상태라 현재 모습으로 연다 (장면을 보내기 전에 실패해도 쓴다)
        do {
            let space = try await ListingAPI.space(listingId)
            if isStale() { return .stale }
            latestSpaceVersion = space.spaceVersion     // 장면을 못 열어도 입주 예상 목록은 이 버전으로 고른다 (unavailableRoomStateId 보다 먼저)
            var room = Room(space: space)
            // 방 메시는 폰용 KTX2 판 → 대체판(48 MB) 순서로 열어 본다 (AI 팀 11.20). 모두 못 열면 점구름
            var meshes = space.phoneMeshCandidates, splat = space.threeDgsUri, points = space.pointsUri
            var removed: [String] = []
            var roomStateFiles: Set<String> = []     // 서버가 이 입주 상태를 위해 가구를 빼고 새로 만든 장면 · 점 파일
            if case .movein(let rsId) = stateKind {
                let rs = await readyRoomState(rsId, currentSpaceVersion: space.spaceVersion)
                if isStale() { return .stale }
                if let rs {
                    room = room.applying(rs)
                    removed = rs.removedObjectIds
                    if let scene = rs.sceneUri {            // 서버가 가구를 뺀 장면을 따로 만들어 준 경우 (메시일 수도, 3DGS 일 수도)
                        if SceneAsset.isMesh(scene) { meshes = [scene] + meshes.filter { $0 != scene } } else { splat = scene; meshes = [] }
                        roomStateFiles.insert(scene)
                    }
                    if let p = rs.pointsUri {               // 백엔드: 입주 예상 = 고른 가구를 빼고 새로 만든 PLY (11.19)
                        points = p
                        roomStateFiles.insert(p)
                    }
                } else {
                    fellBackToCurrent = true        // 못 만들었거나 볼 수 없는 입주 상태 → 현재 모습으로 연다 (장면을 보낼 때 바꾼다)
                    unavailableRoomStateId = rsId
                }
            }
            let hasPoints = splat != nil || points != nil
            let (mesh, next) = Self.pickMesh(meshes, failed: failedMeshes, hasPoints: hasPoints)
            let meshDropped = mesh == nil && !meshes.isEmpty      // 이 기기에서 메시가 모두 안 열렸다 → 점구름(가구도 점 안에 있다)으로

            let prog: @Sendable (Double) -> Void = { [weak self] p in Task { @MainActor in self?.progress = p } }
            var meshURL: String?, splatURL: String?, pointsURL: String?
            // 실제로 여는 파일이 서버가 가구를 빼고 만든 것이면, 뺀 가구 자리를 뷰어가 다시 가리지 않게 알려 준다
            let sceneRemoved = (mesh ?? splat ?? points).map { roomStateFiles.contains($0) } == true ? removed : []
            if let m = mesh {
                loading = "3D 데이터 내려받는 중"
                meshURL = try await AssetCache.viewerURL(for: m, defaultExt: "glb", progress: prog)
            } else if let s = splat {
                loading = "3D 데이터 내려받는 중"
                splatURL = try await AssetCache.viewerURL(for: s, defaultExt: "ply", progress: prog)
            } else if let p = points {
                loading = "3D 데이터 내려받는 중"
                pointsURL = try await AssetCache.viewerURL(for: p, defaultExt: "ply", progress: prog)
            } else if room.walls.isEmpty {
                throw ViewerError("이 매물은 아직 3D 데이터가 없습니다")
            }
            if isStale() { return .stale }
            // 방 메시도 스캔 파일도 없으면 뷰어가 벽 · 문 · 창 · 가구 정보로 단순한 3D 모형을 그린다
            // (데모 데이터 · RoomPlan 구조만 있는 매물)

            // 방과 따로 온 가구 GLB. 하나를 못 받아도 방은 연다 (그 가구만 안 보인다).
            // 메시를 못 열어 점구름으로 여는 중이면 받지 않는다 (가구가 점 안에 들어 있고, 메모리를 아낀다)
            var objectModels: [String: String] = [:]
            let modeled = meshDropped ? [SceneObject]() : space.objects.filter { $0.modelUri != nil }
            for (i, o) in modeled.enumerated() {
                guard let uri = o.modelUri else { continue }
                loading = "가구 모델 내려받는 중 (\(i + 1)/\(modeled.count))"
                progress = nil
                if let url = try? await AssetCache.viewerURL(for: uri, defaultExt: "glb") { objectModels[o.objectId] = url }
                if isStale() { return .stale }
            }

            // 거울: 응답에 없고 mirror.json 주소만 있으면 받아 온다. 못 받아도 방은 연다
            var mirrors = space.mirrors
            if mirrors.isEmpty, let uri = space.mirrorUri, let data = try? await AssetCache.data(for: uri) {
                mirrors = MirrorPlane.list(from: data)
            }
            if isStale() { return .stale }

            loading = "3D 뷰어 준비 중"
            progress = nil
            let ready = await viewer.waitUntilReady()
            if isStale() { return .stale }
            guard ready else { throw ViewerError("3D 뷰어를 시작하지 못했습니다 (인터넷 연결 확인)") }
            // 여기서부터 새 장면: 방 정보를 바꾼다. 그 전에 실패하면(내려받기 · 뷰어 준비) 화면에 남은 앞 장면의 것을 그대로 둔다 —
            // 높이 · 받침 · 중력 · 저장 버전은 화면의 장면으로 잰다 (구조 없는 방에서 새 장면의 임시 바닥으로 재면 가구가 기존 가구 속에)
            // 내려받는 동안 가구 구분을 저장해 refreshSpaceInfo 가 더 새 구분을 받았으면 그것을 쓴다 (같은 촬영본일 때)
            let newerObjects = space.spaceVersion == spaceVersion && (objectsVersion ?? .min) > (space.objectsVersion ?? .min)
            let objs = newerObjects ? objects : space.objects
            if newerObjects { room.objects = objs.filter { o in room.objects.contains { $0.objectId == o.objectId } } }
            spaceVersion = space.spaceVersion
            if !newerObjects { objectsVersion = space.objectsVersion }
            if fellBackToCurrent { stateKind = .current }
            openedMesh = mesh
            nextMesh = next
            hasPointsFallback = hasPoints
            baseFloorY = room.floorY
            boundsAdopted = false
            removedIds = removed
            objects = objs
            // 미리 빼 본 가구는 장면을 다시 열어도(메시 대체판 · 점구름으로 바꿔 열 때 등) 계속 빼 둔다 (내려받는 동안 바꿨으면 바꾼 것)
            if let ids = previewRemovedIds {
                let keep = ids.filter { id in objs.contains { $0.objectId == id && $0.canRemove } }
                previewRemovedIds = keep
                room.objects = objs.filter { !keep.contains($0.objectId) }
            }
            self.room = room
            names = Fmt.objectNames(objs)
            scanPending = objs.isEmpty                  // 가구 목록이 없으면 뷰어가 방 메시에서 가구 윗면을 찾아 알려 준다 (.scanSurfaces)
            shots.reset()                               // 장면을 새로 여니 가구 사진도 새로 찍는다
            dimensionsText = Self.dimensionsText(space.roomDimensions, room)
            viewer.call("setWalkOptions", WalkOptions.current)
            viewer.sceneToken = generation              // 이제부터 앞 장면에서 늦게 온 장면 이벤트(meshFailed 등)는 버린다
            viewer.call("loadScene", ScenePayload(meshUrl: meshURL, objectModels: objectModels,
                                                  splatUrl: splatURL, pointsUrl: pointsURL, room: RoomPayload(room),
                                                  objects: objs, removed: previewRemovedIds ?? removed,
                                                  sceneRemoved: sceneRemoved,
                                                  glass: room.glass, mirrors: mirrors, token: generation))
            viewer.call("setMode", mode.rawValue)
            viewer.call("setOverlay", overlay)
            sceneSentGeneration = generation
            hasScene = true
            if let carried {
                let current = await placeCarried(carried, generation: generation, isStale: isStale)
                if !current { return .stale }
            }
            if isStale() { return .stale }
            // 다시 놓는 사이 장면이 죽었으면(.meshFailed · .crashed): 남은 가구는 placeCarried 가 배치 목록에 그대로 두었다.
            // 저장된 배치 되살리기도 끝난 것으로 치지 않는다 (restorePending 이 저장을 계속 막고, 다음 장면이 이어서 되살린다)
            if sceneSentGeneration != generation {
                recheckAll()
                return .sent
            }
            // 처음 열 때, 또는 저장된 배치를 되살리다 장면을 다시 연 경우 (이미 놓인 가구는 add 가 건너뛴다)
            if restorePending {
                await restorePlacements(isStale: isStale)
            } else {
                settleOrphans()                         // 다른 입주 상태로 다시 열어 받친 기존 가구가 없어졌으면 떨어진다
                recheckAll()
            }
        } catch {
            if isStale() { return .stale }
            // 앞 장면이 화면에 남아 있으면 기다리던 가구는 그 장면에 넣는다. 장면이 없으면 버린다
            if hasScene { sceneSentGeneration = generation } else { failedGeneration = generation }
            // 가져가던 가구는 지금 목록의 것으로: 내려받는 동안 화면의 앞 장면에서 끈 자리(moveCarried)까지 (화면과 같은 자리)
            let back = pendingCarry ?? []
            // 앞 load 가 다시 놓던 중이라 화면의 장면에 아직 안 그려진 가구(drawn 에 없음)는 배치 목록에 바로 넣지 않고 아래에서 그 장면에
            // 마저 놓는다 (배치 목록에만 넣으면 화면에 없는 가구가 생긴다: 고를 수도 옮길 수도 없이 충돌 판정에만 걸린다)
            let redo = hasScene ? back.filter { !drawn.contains($0.id) } : []
            pendingCarry = redo.isEmpty ? nil : redo
            if carried != nil {
                placed = back.filter { c in !redo.contains { $0.id == c.id } }  // 씬을 못 바꿨으니 화면에 남은 가구를 계속 다룰 수 있게
            }
            // (새 장면은 뷰어에 가지 않았다: loadScene 앞에서만 실패하고, 방 정보는 loadScene 때 바뀌니 화면의 앞 장면 것 그대로)
            if hasScene {
                revert?()
            } else if fellBackToCurrent {
                // 화면에 장면이 없는데 볼 수 없는 입주 상태라 현재 모습으로 열려던 참이었다: 입주 예상 배지 · 버튼이 남지 않게
                stateKind = .current
            }
            // (화면에 장면이 없으면 되살리던 배치는 다음에 방을 열 때 이어서: 저장이 막힌 까닭을 적는다)
            self.error = error.userMessage + (hasScene ? "" : restoreNote)
            loading = nil
            if !redo.isEmpty {
                let current = await placeCarried(redo, generation: generation, isStale: isStale)
                if !current { return .stale }
            }
            if carried != nil && hasScene {
                // 다시 여는 동안 화면의 장면이 방 메시에서 바닥 · 천장을 잡았으면(.bounds: 그때는 배치 목록이 비어 있었다) 가져온 가구도 맞춘다
                if boundsAdopted {
                    fitToBounds()
                } else {
                    // 끈 가구가 받침에서 벗어났으면 떨어진다 · 마저 놓은 가구의 받침도 본다 (되살리는 중이면 아래 restorePlacements 끝에서)
                    settleOrphans()
                    recheckAll()
                }
            }
            // 저장된 배치를 되살리던 중이었으면 화면에 남은 앞 장면에서 이어서 (이미 놓인 것은 건너뛴다)
            if hasScene && restorePending { await restorePlacements(isStale: isStale) }
            return isStale() ? .stale : .failed
        }
        return .sent
    }

    /// 가져가는 가구를 장면 generation 에 order 차례로 다시 놓는다. 자리는 지금 목록(pendingCarry)의 것이고(그 사이 화면의 앞 장면에서
    /// 끈 자리 · 먼저 놓인 받침을 따라 옮긴 자리), 그 사이 사용자가 뺀 가구는 건너뛴다 (앞 load 의 가구 추가가 새 장면에 먼저 놓아 사용자가 뺄 수 있다).
    /// 다 다시 놓지 못한 가구는 버리지 않는다: 다시 놓는 사이 장면이 죽었으면(.meshFailed · .crashed) 배치 목록에 그대로 두어 저장해도
    /// 빠지지 않고 다시 열 때(대체 파일 · 상태 바꾸기) 다시 놓고, 장면은 살아 있는데 놓지 못했으면(모델을 못 받음) held 로 남겨
    /// 저장 때 그대로 넣는다. 나중 load 에 밀렸으면 false (남은 것은 그 load 가 pendingCarry 에서 가져갔다)
    private func placeCarried(_ order: [PlacedItem], generation: Int, isStale: () -> Bool) async -> Bool {
        for c in order {
            if isStale() { return false }
            if sceneSentGeneration != generation { break }      // 장면이 죽었다: 남은 것은 아래에서 배치 목록에 되돌린다
            guard let p = pendingCarry?.first(where: { $0.id == c.id }) else { continue }
            await add(p.furniture, x: p.x, z: p.z, yaw: p.yaw, elevation: p.elevation, supportedBy: p.supportedBy)
        }
        if isStale() { return false }
        // pendingCarry 에서 고른다: 다시 놓는 사이 사용자가 뺀 가구는 removeSelected 가 거기서도 지웠으니 되살아나지 않는다
        let unplaced = (pendingCarry ?? []).filter { c in !placed.contains { $0.id == c.id } }
        pendingCarry = nil
        if sceneSentGeneration != generation {
            placed += unplaced
        } else if !unplaced.isEmpty {
            for c in unplaced { hold(placement(c), item: c) }
            toast = "가구 \(unplaced.count)개를 3D 에 다시 놓지 못했습니다. 저장해도 배치에서 빠지지 않습니다"
        }
        return true
    }

    /// load() 의 결과: 새 장면을 뷰어에 보냈다 · 보내기 전에 실패했다 (앞 장면이 남아 있으면 그대로) · 나중 load 에 밀렸다
    enum LoadOutcome { case sent, failed, stale }

    /// 장면이 죽어(다시 열 판 없음) 저장된 배치를 일부만 되살렸을 때 오류 뒤에 붙인다 (놓인 가구가 있는데 저장 버튼이 막힌 까닭)
    private static let restoreLaterNote = "\n저장된 가구 배치는 방을 다시 열면 이어서 불러옵니다. 그 전에는 저장할 수 없습니다."
    /// 오류 뒤에 붙일 restoreLaterNote: 되살리기가 덜 끝났고, 놓인 가구나 다시 놓던 가구(아직 pendingCarry 에만 있다)가 있을 때
    private var restoreNote: String {
        restorePending && (!placed.isEmpty || !(pendingCarry ?? []).isEmpty) ? Self.restoreLaterNote : ""
    }
    /// 화면에 쓸 장면이 없어 고른 가구를 놓지 못했을 때
    private static let cannotPlaceNote = "3D 방을 열지 못해 가구를 놓을 수 없습니다. 방을 다시 열어 주세요"

    /// 열 방 메시 고르기: 이 기기에서 안 열린 판은 건너뛴다. 모두 안 열렸으면 nil(점구름으로),
    /// 점구름도 없으면 마지막 판을 다시 열어 본다. next = 이것을 못 열면 다음에 열 판
    nonisolated static func pickMesh(_ candidates: [String], failed: Set<String>, hasPoints: Bool) -> (mesh: String?, next: String?) {
        let usable = candidates.filter { !failed.contains($0) }
        return (usable.first ?? (hasPoints ? nil : candidates.last), usable.count > 1 ? usable[1] : nil)
    }

    private func restorePlacements(isStale: () -> Bool) async {
        let list: [Placement]
        if let initialPlacements {
            list = initialPlacements                // (다 되살린 뒤에 지운다: 중간에 장면을 다시 열면 다음 장면이 다시 쓴다)
        } else {
            do {
                list = try await ListingAPI.placements(listingId)
            } catch let e as APIError where e.status == 404 {
                list = []                           // 저장된 배치가 없다
            } catch {
                // 저장된 배치를 받지 못했다 (네트워크 등): 되살리기를 끝난 것으로 치지 않는다. 빈 목록으로 끝내면 저장이 서버의 배치를
                // 지운다. 저장은 막힌 채로 두고 다음에 장면을 열 때(상태 바꾸기 · 화면 다시 열기) 다시 받는다
                if !isStale() {
                    toast = "저장된 가구 배치를 불러오지 못했습니다. 방을 다시 열면 다시 불러오고, 그 전에는 저장할 수 없습니다"
                    // 목록을 못 받은 채로도 중력은 돈다 (restoreIds 가 nil 이라 미룰 받침이 없다): 다시 연 장면에서 받침이
                    // 없어진 가구(다른 입주 상태로 빠진 기존 가구 위)가 떠 있지 않게
                    if sceneSentGeneration == loadGeneration {
                        settleOrphans()
                        recheckAll()
                    }
                }
                return
            }
        }
        restoreIds = Set(list.map(\.furnitureId))       // 이 목록에 있는 받침만 '아직 안 돌아왔다'고 본다 (settleIfResting)
        // 장면이 죽으면(.meshFailed · .crashed: sceneSentGeneration = -1) 거기서 멈추고 끝난 것으로 치지 않는다: 저장 버튼을 계속 막아
        // 일부만 되살린 목록으로 서버의 배치를 덮어쓰지 않게 하고, 다음에 여는 장면이 이어서 되살린다
        // 놓지 못한 가구(일시적 오류 · 모델 없음)는 배치에서 빼지 않는다(held): 일부만 되살린 목록으로 저장해 서버에서 지우지 않게
        var missed = 0
        for p in list where !restoreHandled.contains(p.furnitureId) {
            if isStale() || sceneSentGeneration != loadGeneration { return }
            let f: Furniture
            do {
                f = try await FurnitureAPI.get(p.furnitureId)
            } catch let e as APIError where [403, 404, 410].contains(e.status) {
                restoreHandled.insert(p.furnitureId)    // 지워졌거나 볼 수 없는 가구: 배치에서 뺀다
                continue
            } catch {
                if isStale() || sceneSentGeneration != loadGeneration { return }   // 장면이 죽었으면 다음 장면이 이어서
                restoreHandled.insert(p.furnitureId)    // 네트워크 등: 놓지 못해도 배치에는 남긴다
                hold(p)
                missed += 1
                continue
            }
            if isStale() { return }
            // position.y 는 가구 밑면 높이 = 기준 바닥(baseFloorY) + 띄운 높이. 예전 저장(바닥 높이)은 0 이하 → 바닥
            let lift = max(0, p.position.y - baseFloorY)
            await add(f, x: p.position.x, z: p.position.z, yaw: p.rotation.yaw, elevation: lift,
                      supportedBy: lift < 0.005 ? nil : p.supportedBy)
            if placed.contains(where: { $0.id == p.furnitureId }) {
                restoreHandled.insert(p.furnitureId)
            } else if !isStale() && sceneSentGeneration == loadGeneration {
                restoreHandled.insert(p.furnitureId)    // 장면은 살아 있는데 놓지 못했다 (모델을 못 받음 · 모델 없음)
                hold(p, item: f.dimensions == nil ? nil
                        : PlacedItem(furniture: f, x: p.position.x, z: p.position.z, yaw: p.rotation.yaw, elevation: lift,
                                     supportedBy: lift < 0.005 ? nil : p.supportedBy))
                missed += 1
            }
        }
        if isStale() || sceneSentGeneration != loadGeneration { return }
        if missed > 0 { toast = "저장된 가구 \(missed)개를 3D 에 불러오지 못했습니다. 저장해도 배치에서 빠지지 않습니다" }
        restorePending = false
        initialPlacements = nil
        settleOrphans()                                 // 받친 가구가 지워져 빠졌으면(404 · 403 · 410) 위의 것은 떨어진다
                                                        // (3D 에 못 놓았지만 배치에 남은 받침(held) 위의 것은 그 높이에 둔다)
        recheckAll()
    }

    private static func dimensionsText(_ d: RoomDimensions?, _ r: Room) -> String {
        let f = r.footprint                                     // 벽으로 잰 크기가 있으면 그것 (서버 값은 축에 맞춘 범위일 수 있다)
        let w = f?.width ?? d?.width ?? r.width, dp = f?.depth ?? d?.depth ?? r.depth, h = d?.height ?? (r.ceilingY - r.floorY)
        let area = f?.area ?? d?.area ?? w * dp
        return String(format: "%.2f × %.2f m, 층고 %.2f m, ", w, dp, h) + Fmt.area(area)
    }

    // MARK: - 이벤트

    private func handle(_ ev: ViewerEvent) {
        switch ev {
        case .ready: break
        case .loaded:
            loading = nil
            progress = nil
            if shotsWanted {
                shotsWanted = false
                requestShots()
            }
        case .objectShots(let urls): shots.set(urls)
        case .progress(let v): progress = v
        case .error(let m): error = m; loading = nil
        case .meshFailed(let m):
            // 뷰어가 이 메시를 못 열었다: 화면에 쓸 장면이 없다 (.crashed 와 같이, 다시 열기가 실패해도 빈 뷰어에 가구를 되살리지 않게)
            let newest = sceneSentGeneration == loadGeneration      // 죽은 장면이 가장 새 장면이다 (더 새 장면을 여는 중이 아니다)
            hasScene = false
            sceneSentGeneration = -1
            if let cur = openedMesh, nextMesh != nil || hasPointsFallback {
                // (장면을 기다리던 가구 추가 · 되살리기는 아래에서 다시 여는 장면을 기다린다)
                failedMeshes.insert(cur)
                toast = nextMesh != nil ? "3D 방을 열지 못해 가벼운 파일로 다시 엽니다" : "3D 방을 열지 못해 점으로 된 3D 로 엽니다"
                // 가구를 다시 놓는 중이면(아직 배치 목록에 없고 pendingCarry 에만 있다) 그것도 가져간다: 저장 안 한 배치를 서버 것으로 바꾸지 않게
                // 3D 에 못 놓았지만 배치에 남은 가구(held)만 있어도: 처음부터 다시 되살리면 held 를 비워 그 가구를 잃는다
                Task { await load(keepPlaced: !placed.isEmpty || pendingCarry != nil || !held.isEmpty) }
            } else {
                // 다시 열 판이 없다: 되살리던 배치는 끝난 것으로 치지 않고(저장도 막힌 채) 방을 다시 열 때 이어서 되살린다.
                // 장면을 기다리던 가구 추가는 끝낸다. 더 새 장면을 여는 중이면 그것을 기다리게 둔다 (그 load 가 실패하면 거기서 끝낸다)
                if newest { failedGeneration = loadGeneration }
                error = "3D 방을 열지 못했습니다" + (m.isEmpty ? "" : " (\(m))") + restoreNote
                loading = nil
            }
        case .crashed:
            // 뷰어가 메모리 부족 등으로 죽었다가 다시 떴다 (화면은 비어 있음).
            // 메시였으면 다음 판(폰용 KTX2 → 48 MB 대체판) → 점구름 순서로, 아니면 같은 장면으로 한 번 더 연다
            crashCount += 1
            // 화면의 장면은 없어졌다: 다시 열기가 실패해도 '앞 장면이 남아 있다'고 보고 빈 뷰어에 가구를 되살리지 않게.
            // 장면을 기다리던 가구 추가(add)는 죽은 장면에 넣지 않고 다시 여는 장면을 기다린다
            let newest = sceneSentGeneration == loadGeneration
            hasScene = false
            sceneSentGeneration = -1
            if let cur = openedMesh, nextMesh != nil || hasPointsFallback {
                failedMeshes.insert(cur)
                toast = nextMesh != nil ? "3D 방이 이 기기에서 열기에 너무 커서 가벼운 파일로 다시 엽니다"
                                        : "3D 방이 이 기기에서 열기에 너무 커서 점으로 된 3D 로 다시 엽니다"
            } else if crashCount >= 2 {
                if newest { failedGeneration = loadGeneration }     // 다시 열지 않는다: 기다리던 가구 추가를 끝낸다 (.meshFailed 와 같이)
                error = "3D 뷰어가 계속 멈춥니다. 이 기기에서 열기에는 3D 파일이 너무 큰 것 같아요." + restoreNote
                loading = nil
                return
            } else {
                toast = "3D 뷰어가 멈춰서 다시 엽니다"
            }
            // 놓아 둔 가구(다시 놓는 중인 것, 3D 에 못 놓았지만 배치에 남은 것 포함)가 있으면 그대로, 없으면 저장된 배치를 다시 받는다
            Task { await load(keepPlaced: !placed.isEmpty || pendingCarry != nil || !held.isEmpty) }
        case .select(let id): selectedId = id
        case .mode(let m):                          // 뷰어에서 두 번 탭으로 바꿈 (뷰어는 이미 바뀌어 있다)
            if let v = ViewMode(rawValue: m), v != mode { mode = v }
        case .eye(let phase, let fraction): eyeTouch(fraction, phase: phase)
        case .furnitureLoaded: pushStates()
        case .scanSurfaces(let list):
            // 가구 목록이 없는 방 메시에서 뷰어가 찾은 가구 윗면: 내 가구를 얹을 받침이자 부딪히는 기존 가구 (사용자 12.04: 데모 방의
            // 스캔된 침대 위에 얹을 수 없었고 내 가구가 그 침대를 뚫고 지나갔다). 장면 표로 걸러 온 화면의 장면 것이다
            scanPending = false
            guard var r = room else { return }
            r.scanned = list.compactMap { $0.object(floorY: r.floorY) }
            room = r
            for o in r.scanned { names[o.objectId] = Self.scannedName }
            linkScanSupports()                          // 높이만 가지고 되살아난 가구를 그 윗면에 다시 얹는다
            settleOrphans()                             // 미뤄 둔 받침(다시 연 장면의 옛 윗면 id)을 같은 높이의 윗면으로 바꾸거나 떨어뜨린다
            recheckAll()
        case .bounds(let lo, let hi):
            // 서버가 방 구조를 안 준 방: 뷰어가 방 메시 크기에서 잡은 범위로 바닥 · 천장 · 가구를 놓을 수 있는 범위를 정한다.
            // 이 이벤트는 화면에 떠 있는 장면의 것이고(앞 장면의 것은 ViewerController 가 표로 버린다) room 도 그 장면의 것이다.
            // 더 새 장면을 여는 중이어도 받는다: 그것이 장면을 보내기 전에 실패하면 이 장면이 남고, 보내면 새 방으로 다시 정한다
            guard var r = room, !r.hasGeometry else { return }
            r.bboxMin = lo
            r.bboxMax = hi
            r.floorY = lo.y
            r.ceilingY = hi.y
            room = r
            boundsAdopted = true
            dimensionsText = Self.dimensionsText(nil, r)
            fitToBounds()
        case .transform(let id, let x, let z, let yaw, let final):
            guard let i = placed.firstIndex(where: { $0.id == id }) else {
                moveCarried(id, x: x, z: z, yaw: yaw)       // 장면을 다시 여는 중: 화면에 남은 앞 장면에서 끌었다
                if final { gestureMoved.remove(id) }
                return
            }
            let old = placed[i]
            placed[i].x = x
            placed[i].z = z
            placed[i].yaw = Self.normalize(yaw)
            if Self.spotChanged(old, placed[i]) { gestureMoved.insert(id) }
            carryDependents(of: old, to: placed[i])     // 위에 얹힌 가구도 같이 끌린다
            if final {
                // 놓으면 중력: 받쳐 줄 윗면이 없으면 떨어진다. 실제로 옮겼을 때만 '사용자가 옮긴 것'(탭은 아님)
                settleIfResting(i, moved: gestureMoved.remove(id) != nil)
            }
            recheckAll()
        }
    }

    /// 뷰어가 방 메시에서 바닥 · 천장을 잡은 뒤(.bounds) 놓인 가구를 그 방에 맞춘다 (같은 방에 다시 불러도 그대로다)
    private func fitToBounds() {
        guard let r = room else { return }
        // 띄운 높이는 바닥에서 잰 값이라 그대로 둔다 (뷰어도 가구를 새 바닥 + 띄운 높이로 옮긴다). 천장이 낮아졌으면 그 아래로:
        // 맨 아래 가구(내 가구에 얹히지 않은 것)마다 위에 얹힌 것까지 함께 내린다
        let ids = Set(placed.map(\.id))
        // 기존 가구 위에 얹힌 가구: 기존 가구 높이는 절대 좌표라 새 바닥에서 다시 잰다 (뷰어는 가구를 바닥 차이만큼만 옮겼다)
        // (천장에 맞춰 깎지 않는다: 깎으면 받침 위가 아니게 되어 settleOrphans 가 바닥으로 떨어뜨린다. 천장을 넘는 것은 아래에서 띄운다)
        for i in placed.indices {
            guard let s = placed[i].supportedBy, !ids.contains(s),
                  let o = r.object(s) else { continue }
            setElevation(i, o.position.y + o.dimensions.height / 2 - r.floorY, supportedBy: s, clampToCeiling: false)
        }
        // 3D 에 못 놓았지만 배치에 남은 가구(held) 중 기존 가구 위의 것도 새 바닥에서 다시 잰다 (위에 얹힌 가구도 같이)
        for f in held.map(\.furnitureId) where !ids.contains(f) {
            guard let k = held.firstIndex(where: { $0.furnitureId == f }), let s = held[k].supportedBy, !ids.contains(s),
                  let o = r.object(s) else { continue }
            setHeldElevation(k, o.position.y + o.dimensions.height / 2 - r.floorY, supportedBy: s)
        }
        // 띄운 가구 · 바닥 가구(받침 없음)는 위에 얹힌 것까지 천장 아래로 함께 내린다
        for i in placed.indices where placed[i].supportedBy == nil {
            setElevation(i, placed[i].elevation, supportedBy: nil)
        }
        // 천장을 모를 때 띄운 것이 천장을 넘으면 천장 아래로 (낮은 것부터). 받침 위의 가구는 받침 위에 둔다: 내리면 받침 속에 박히고
        // 떨어뜨리면 받침을 뚫는다 (천장을 모를 때 쌓은 드문 경우라 천장에 조금 걸려도 받침 위가 낫다)
        for id in placed.sorted(by: { $0.elevation < $1.elevation }).map(\.id) {
            guard let k = placed.firstIndex(where: { $0.id == id }), placed[k].supportedBy == nil else { continue }
            let top = maxElevation(placed[k].dims)
            if placed[k].elevation > top + 0.0001 { setElevation(k, top, supportedBy: nil) }
        }
        settleOrphans()
        recheckAll()
    }

    // MARK: - 눈높이 바

    /// 뷰어가 알려 준 눈높이 바 위의 손가락 (0 = 아래 ~ 1 = 위). 바 눈금대로 눈높이를 정해 기기에 남기고(@AppStorage 가 바를 다시 그림)
    /// 뷰어에 보낸다. 앱이 3D 위에 그린 바는 실기기에서 터치를 못 받아서 뷰어가 그 자리 터치를 대신 넘겨준다 (11.20)
    func eyeTouch(_ fraction: Double, phase: String) {
        guard phase == "began" || phase == "moved" else {
            eyeAdjusting = false
            return
        }
        eyeAdjusting = true
        let h = EyeHeightSlider.snapped(EyeHeightSlider.height(at: fraction, top: eyeHeightMax))
        let d = UserDefaults.standard
        let old = (d.object(forKey: WalkOptions.eyeKey) as? Double) ?? EyeHeightSlider.defaultHeight
        guard abs(h - old) > 0.0001 else { return }
        if h == EyeHeightSlider.defaultHeight { UISelectionFeedbackGenerator().selectionChanged() }   // 기본값에 붙을 때 톡
        d.set(h, forKey: WalkOptions.eyeKey)
        viewer.call("setEyeHeight", h)
    }

    // MARK: - 가구 배치

    func addFurniture(_ f: Furniture) async {
        // 공간 로딩 대기. 장면을 다시 여는 중이면 새 방이 정해질 때까지 (나가는 방의 벽 · 가구로 빈자리를 찾지 않게).
        // 처음 열기가 장면을 보내기 전에 실패했으면(방 없음, sceneDead) 기다리지 않는다 (오류 창을 닫은 뒤 고르면 끝없이 기다렸다)
        while ((room == nil && !sceneDead) || (sceneSentGeneration != loadGeneration && failedGeneration != loadGeneration)) && error == nil {
            if Task.isCancelled { return }
            try? await Task.sleep(for: .milliseconds(200))
        }
        guard let room else {
            if sceneDead { toast = Self.cannotPlaceNote }
            return
        }
        guard let dims = f.dimensions, f.modelUri != nil else { error = "\(f.label) 의 3D 모델이 아직 준비되지 않았습니다"; return }
        guard !placed.contains(where: { $0.id == f.id }) else { toast = "이미 배치한 가구입니다"; return }
        if mode == .walk { mode = .overview }       // 가구는 위에서 보며 옮기는 게 편하다
        if let h = held.first(where: { $0.furnitureId == f.id }) {
            // 배치에는 있지만 3D 에 못 놓았던 가구(held)를 다시 고르면 그 자리(저장될 자리)에 놓는다: 그 위에 얹혀 그 높이에서
            // 기다리던 가구가 그대로 받쳐진다. 그 사이 그 가구의 받침이 없어졌으면 떨어지고, 위의 가구는 받침을 다시 찾는다
            await add(f, x: h.position.x, z: h.position.z, yaw: h.rotation.yaw,
                      elevation: max(0, h.position.y - baseFloorY), supportedBy: h.supportedBy)
            settleOrphans()
            recheckAll()
        } else {
            // (장면을 다시 여는 중이면 아직 다시 놓지 않은 가구도, 3D 에 못 놓았지만 배치에 남은 가구도 피해서)
            let pend = (pendingCarry ?? []).filter { c in !placed.contains { $0.id == c.id } }
            let others = (placed + pend + heldGhosts).map { (id: $0.id, rect: $0.rect) }
            if let fit = CollisionChecker.autoFit(dims, room: room, others: others) {
                await add(f, x: fit.x, z: fit.z, yaw: fit.yaw)
            } else {
                toast = "들어갈 빈자리를 찾지 못해 방 가운데에 놓았습니다"
                await add(f, x: room.center.x, z: room.center.z, yaw: 0)
            }
        }
        // 화면에 장면이 없어 놓지 못했다 (add 는 말없이 끝난다): 아무 일도 없이 끝나지 않게 알린다.
        // (장면이 죽은 뒤 다시 여는 중이면 add 가 새 장면을 기다려 놓으므로 여기 오지 않는다: 그때는 failedGeneration 을 두지 않는다)
        if sceneDead, !placed.contains(where: { $0.id == f.id }) {
            toast = Self.cannotPlaceNote
        }
    }

    /// 화면에 쓸 장면이 없고 다시 여는 중도 아니다: 뷰어가 방을 못 열었거나 죽었는데(.meshFailed · .crashed) 다시 열 판이 없었다,
    /// 또는 앞 장면 없이 장면을 보내기 전에 실패했다. 상태를 바꾸거나 화면을 다시 열기 전에는 가구를 놓을 수 없다
    private var sceneDead: Bool { failedGeneration == loadGeneration && sceneSentGeneration != loadGeneration }

    private func add(_ f: Furniture, x: Double, z: Double, yaw: Double, elevation: Double = 0, supportedBy: String? = nil) async {
        guard let uri = f.modelUri, let dims = f.dimensions else { return }
        do {
            let url: String
            if uri == MockBackend.boxModel {
                url = uri                                   // GLB 없이 치수대로 그린다 (데모 가구)
            } else {
                url = try await AssetCache.viewerURL(for: uri, defaultExt: "glb")
            }
            // 지금 장면이 뷰어에 보내진 뒤에 넣는다 (장면을 여는 중에 고른 가구 · 앞 장면에서 되살리던 가구도 지금 장면으로)
            while sceneSentGeneration != loadGeneration && failedGeneration != loadGeneration {
                if Task.isCancelled { return }
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard sceneSentGeneration == loadGeneration else { return }
            // 같은 가구가 두 번 들어가지 않게: 내려받는 동안 같은 가구를 또 고르거나, 저장된 배치를 되살리는 중에 고른 경우
            guard !placed.contains(where: { $0.id == f.id }) else { return }
            // 자리는 내려받은 뒤의 것으로: 3D 에 못 놓았던 가구(held)나 다시 놓기를 기다리던 가구(pendingCarry)는 내려받는 동안
            // 받침을 따라 옮겨졌을 수 있다(carryStack · moveCarried). 부를 때 넘긴 자리로 놓으면 받침의 옛 자리에 놓여 떨어진다
            var x = x, z = z, yaw = yaw, elevation = elevation, supportedBy = supportedBy
            if let h = held.first(where: { $0.furnitureId == f.id }) {
                x = h.position.x
                z = h.position.z
                yaw = h.rotation.yaw
                elevation = max(0, h.position.y - baseFloorY)
                supportedBy = elevation < 0.005 ? nil : h.supportedBy
            } else if let p = pendingCarry?.first(where: { $0.id == f.id }) {
                x = p.x
                z = p.z
                yaw = p.yaw
                elevation = p.elevation
                supportedBy = p.supportedBy
            }
            names[f.id] = f.label
            // 받침 위에 놓을 가구는 받침 윗면 높이 그대로(천장에 깎지 않는다: 깎으면 받침 속에 박힌다. .bounds 와 같은 규칙).
            // 구조 없는 방에서 이미 바닥을 잡았으면 기존 가구 받침은 그 윗면에서 다시 잰다 (저장 때와 바닥이 조금 다를 수 있다)
            var want = elevation
            if let s = supportedBy, elevation >= 0.005, let r = room, !r.hasGeometry, boundsAdopted,
               let o = r.object(s) {
                want = o.position.y + o.dimensions.height / 2 - r.floorY
            } else if let s = supportedBy, elevation >= 0.005, let r = room,
                      let j = placed.firstIndex(where: { $0.id == s }) {
                // 이미 놓인 가구 위: 그 가구의 지금 윗면 (그 가구가 다시 재어져 올라갔으면 같이)
                want = placed[j].yRange(floorY: r.floorY).upperBound - r.floorY
            }
            let lift = supportedBy != nil && want >= 0.005 ? max(0, want) : clampElevation(want, dims: dims)
            let on = lift < 0.005 ? nil : supportedBy
            placed.append(PlacedItem(furniture: f, x: x, z: z, yaw: yaw, elevation: lift, supportedBy: on))
            if on == nil { linkScanSupports() }         // 방 메시의 가구 윗면 높이에 떠 있으면 그 위에 얹힌 것 (높이만 가지고 되살린 가구)
            held.removeAll { $0.furnitureId == f.id }           // 3D 에 못 놓았던 가구를 다시 놓았다
            heldItems[f.id] = nil
            viewer.call("addFurniture", FurniturePayload(id: f.id, url: url, dims: dims, x: x, z: z, yaw: yaw,
                                                         elevation: lift, label: f.label, kind: f.category))
            // 먼저 돌아와 이 가구 위에 얹힌 가구는 이 가구가 다시 잰 높이만큼 같이 (저장 높이 그대로면 받침 속 · 위에 뜬다)
            carryDependents(of: PlacedItem(furniture: f, x: x, z: z, yaw: yaw, elevation: elevation, supportedBy: supportedBy),
                            to: placed[placed.count - 1])
            recheckAll()
        } catch {
            self.error = "가구 모델을 내려받지 못했습니다. \(error.userMessage)"
        }
    }

    func rotateSelected(by delta: Double) {
        guard let id = selectedId, let i = placed.firstIndex(where: { $0.id == id }) else { return }
        let step = AppConfig.shared.snapYawDeg
        let old = placed[i]
        placed[i].yaw = Self.normalize(((placed[i].yaw + delta) / step).rounded() * step)
        send(i)
        carryDependents(of: old, to: placed[i])
        settleIfResting(i, moved: true)
        recheckAll()
    }

    // MARK: - 높이 (y축) · 얹기 · 중력

    /// 높이 버튼 한 번에 움직이는 양 (m)
    static let elevationStep = 0.05

    /// 고른 가구를 위아래로 (delta m, + 가 위). 바닥 아래로 · 천장 위로는 못 간다(위에 얹힌 가구까지). 5 cm 눈금에 맞추되,
    /// 반 눈금(2.5 cm) 안에 받쳐 줄 윗면이 있으면 거기에 내려앉아 얹힌 것으로 본다 (책상 0.74 m: 0.80 에서 ↓ → 0.74).
    /// 그 밖의 높이는 띄운 것: 벽 선반처럼 끌어도 그 높이
    func raiseSelected(by delta: Double) {
        guard let id = selectedId, let i = placed.firstIndex(where: { $0.id == id }) else { return }
        let step = Self.elevationStep
        let cur = placed[i].elevation
        // 내릴 때는 천장 제한이 지금 높이보다 아래로 끌어내리지 않는다 (천장에 걸린 채 받침 위에 있던 가구가 한 번에 받침 속으로)
        let down = delta < 0
        let cap = down ? max(stackCeiling(i), cur) : stackCeiling(i)
        let v = min(max(0, ((cur + delta) / step).rounded() * step), cap)
        let on = stackLevels(i, ceiling: !down)
            .filter { abs($0.elevation - v) <= step / 2 + 1e-6 && abs($0.elevation - cur) > 0.005 }
            .min { abs($0.elevation - v) < abs($1.elevation - v) }
        setElevation(i, on?.elevation ?? v, supportedBy: on?.id, clampToCeiling: !down)
        recheckAll()
    }

    /// 고른 가구를 바닥에 내려놓는다
    func dropSelectedToFloor() {
        guard let id = selectedId, let i = placed.firstIndex(where: { $0.id == id }) else { return }
        setElevation(i, 0, supportedBy: nil)
        recheckAll()
    }

    /// 고른 가구를 그 아래에 있는 가구 윗면에 얹는다 (책상 위 스탠드). 윗면이 여럿이면(선반 위 · 책상 위)
    /// 누를 때마다 지금보다 한 단 높은 곳으로, 맨 위 다음은 다시 가장 낮은 곳으로
    func stackSelected() {
        guard let id = selectedId, let i = placed.firstIndex(where: { $0.id == id }) else { return }
        let levels = stackLevels(i)
        guard let next = levels.first(where: { $0.elevation > placed[i].elevation + 0.005 }) ?? levels.first else { return }
        setElevation(i, next.elevation, supportedBy: next.id)
        recheckAll()
    }

    /// 얹을 곳이 있고, 지금 그 자리 하나에만 있는 게 아닐 때
    var canStackSelected: Bool {
        guard let id = selectedId, let i = placed.firstIndex(where: { $0.id == id }) else { return false }
        let levels = stackLevels(i)
        return !(levels.isEmpty || (levels.count == 1 && abs(levels[0].elevation - placed[i].elevation) < 0.005))
    }

    /// 가구 i 를 얹을 수 있는 윗면들 (높이 = 바닥에서 밑면까지, m). 천장에 닿지 않는 것만.
    /// 가구 i 와 그 위에 얹힌 가구들은 윗면 · 걸림 후보에서 뺀다 (함께 움직이므로)
    /// ceiling false: 천장 검사 없이 (중력 · 받침 확인: 천장을 모를 때 쌓여 천장에 조금 걸린 가구도 받침 위로 본다)
    private func stackLevels(_ i: Int, clearance: Bool = true, ceiling: Bool = true) -> [(elevation: Double, id: String)] {
        guard let room else { return [] }
        let skip = Set(dependents(of: placed[i].id)).union([i])
        let rest = placed.indices.filter { !skip.contains($0) }
        let others = rest.map { (id: placed[$0].id, rect: placed[$0].rect) }
        let othersY = Dictionary(rest.map { (placed[$0].id, placed[$0].yRange(floorY: room.floorY)) },
                                 uniquingKeysWith: { a, _ in a })
        let top = ceiling ? stackCeiling(i) : .infinity
        return CollisionChecker.supports(placed[i].rect, height: placed[i].dims.height, room: room, others: others, othersY: othersY,
                                         clearance: clearance)
            .map { (elevation: $0.top - room.floorY, id: $0.id) }
            .filter { $0.elevation > 0.005 && $0.elevation <= top + 0.0001 }
    }

    /// 중력 (AI 팀 요청 9): 얹혀 있던(또는 바닥에 있던) 가구를 끌어 놓거나 돌리면, 지금 밑면 높이 아래에서 받쳐 줄
    /// 가장 높은 윗면(바닥 넓이 80 % 이상 · 위로 가구 높이만큼 빈 곳)에 내려앉고, 없으면 바닥에. 아래로만 떨어진다:
    /// 바닥의 의자를 책상 밑으로 끌어도 책상 위로 올라가지 않는다 (올리기는 얹기 버튼). 띄워 둔 가구(벽 선반)는 그대로
    /// moved: 사용자가 그 가구를 직접 끌거나 돌렸다 (3D 에 없는 받침(held) 위라도 보이는 윗면 · 바닥으로 떨어진다)
    private func settleIfResting(_ i: Int, moved: Bool = false) {
        guard placed[i].supportedBy != nil || placed[i].elevation < 0.005 else { return }
        // 저장된 배치를 되살리는 중(가구가 하나씩 돌아오는 중)에 받침이 아직 안 돌아왔으면(되살릴 목록에 있고 아직 안 다룸) 그대로 둔다:
        // 끝날 때의 settleOrphans 가 본다 (안 그러면 먼저 돌아온 위 가구를 만지기만 해도 영영 떨어진다).
        // 이미 돌아왔다가 뺀 받침(restoreHandled)은 다시 오지 않으니 바로 떨어진다. 3D 에 못 놓았지만 배치에 남은 받침(held)
        // 위의 것은 다른 가구 때문에 다시 볼 때만 그대로 둔다 (그 받침은 저장된 배치에 있다. 그 가구 자체를 옮기면 떨어진다).
        // 방 메시에서 찾은 가구 윗면(scan-…) 위의 것은 다시 연 장면의 뷰어가 윗면을 알려 줄 때까지(scanPending) 그대로 둔다
        if let s = placed[i].supportedBy, !placed.contains(where: { $0.id == s }),
           room?.object(s) == nil,
           (restorePending && (restoreIds?.contains(s) ?? false) && !restoreHandled.contains(s))
            || (pendingCarry?.contains { $0.id == s } ?? false)
            || (!moved && held.contains(where: { $0.furnitureId == s }))
            || (scanPending && ScanSurface.isScan(s)) {
            // 사용자가 옮겼는데 받침이 아직 안 돌아와 미룬다: 끝날 때의 settleOrphans 가 옮긴 것으로 본다
            // (그 받침이 결국 held 로 남아도 떨어진다)
            if moved { movedWhileDeferred.insert(placed[i].id) }
            return
        }
        let bottom = placed[i].elevation
        let on = stackLevels(i, clearance: false, ceiling: false).last { $0.elevation <= bottom + 0.01 }
        setElevation(i, on?.elevation ?? 0, supportedBy: on?.id, clampToCeiling: false)   // 아래로만 가니 천장에 깎지 않는다
    }

    /// 고른 가구를 더 올릴 수 있는가 (천장 아래) · 내릴 수 있는가 (바닥 위)
    var canRaiseSelected: Bool {
        guard let id = selectedId, let i = placed.firstIndex(where: { $0.id == id }) else { return false }
        return placed[i].elevation < stackCeiling(i) - 0.001
    }
    var canLowerSelected: Bool { selected.map { $0.elevation > 0.001 } ?? false }

    /// 가구 i 의 높이를 바꾸고(위에 얹힌 가구도 같이), 무엇에 얹혔는지 적는다 (바닥이면 nil). recheckAll 은 부르는 쪽이
    /// clampToCeiling false: 천장 검사 없이 (.bounds 에서 다시 잰 받침 높이로 옮길 때. 천장을 넘는 것은 그다음에 띄운다)
    private func setElevation(_ i: Int, _ value: Double, supportedBy: String?, clampToCeiling: Bool = true) {
        let v = clampToCeiling ? min(max(0, value), stackCeiling(i)) : max(0, value)
        placed[i].supportedBy = v < 0.005 ? nil : supportedBy
        guard abs(v - placed[i].elevation) > 0.0001 else { return }
        let old = placed[i]
        placed[i].elevation = v
        send(i)
        carryDependents(of: old, to: placed[i])
    }

    /// 가구 i 를 띄울 수 있는 가장 높은 곳: 자기와 그 위에 얹힌 가구들이 모두 천장 아래.
    /// 방 구조가 없는 매물에서 뷰어가 아직 천장을 못 잡았으면 끝없이 (.bounds 때 한 번 맞춘다)
    private func stackCeiling(_ i: Int) -> Double {
        if room?.hasGeometry == false && !boundsAdopted { return .infinity }
        var top = maxElevation(placed[i].dims)
        for j in dependents(of: placed[i].id) {
            top = min(top, maxElevation(placed[j].dims) - (placed[j].elevation - placed[i].elevation))
        }
        // 위에 얹힌 held 가구 중 치수를 아는 것도 (같이 올라간다: carryStack)
        for f in stackIds(on: placed[i].id) where !placed.contains(where: { $0.id == f }) {
            guard held.contains(where: { $0.furnitureId == f }), let g = heldItems[f] else { continue }
            top = min(top, maxElevation(g.dims) - (g.elevation - placed[i].elevation))
        }
        return max(0, top)
    }

    /// 얹혀 있다고 적힌 가구가 정말 그 높이의 윗면 위에 있는지 본다. 받침이 없어졌거나(가구 빼 보기로 숨긴 기존 가구,
    /// 지워져 되살리지 않은 가구 · 사용자가 뺀 가구) 자리를 옮겼으면(되살리는 동안 먼저 돌아온 책상을 옮김) 아래로 떨어지고
    /// (3D 에 못 놓았지만 배치에 남은 받침(held) 위의 것은 그대로), 같은 높이의 다른 윗면 위면
    /// 그것을 받침으로 적는다. 저장된 배치를 되살리거나 장면을 다시 여는 중(가구가 하나씩 돌아오는 중)에는 하지 않는다 —
    /// 끝날 때 한 번 한다. 낮은 가구부터 (떨어진 받침이 위의 것을 데리고 간 뒤에 위의 것을 본다). held 가구도 본다 (settleHeld)
    private func settleOrphans() {
        // 방 구조가 없는 매물은 뷰어가 방 메시에서 바닥을 잡을 때(.bounds)까지 기다린다: 기존 가구 높이는 절대 좌표라
        // 임시 바닥(0)으로 재면 틀린다. .bounds 에서 다시 부른다
        // 되살리는 중(목록을 받아 가구가 하나씩 돌아오는 중)이면 끝날 때 한 번. 목록을 못 받았으면(저장은 막힌 채) 그대로 한다
        guard let room, !(restorePending && restoreIds != nil), pendingCarry == nil, room.hasGeometry || boundsAdopted else { return }
        for k in placed.indices.sorted(by: { placed[$0].elevation < placed[$1].elevation }) {
            guard placed[k].supportedBy != nil else { continue }
            if let on = stackLevels(k, clearance: false, ceiling: false).first(where: { abs($0.elevation - placed[k].elevation) < 0.01 }) {
                placed[k].supportedBy = on.id
            } else {
                // 중력을 미루는 동안 사용자가 옮긴 가구는 옮긴 것으로 (3D 에 없는 받침(held) 위라도 떨어진다)
                settleIfResting(k, moved: movedWhileDeferred.contains(placed[k].id))
            }
        }
        movedWhileDeferred = []                         // 미룬 중력을 다 봤다 (이 guard 를 지나면 미룰 까닭이 없다)
        settleHeld()
    }

    /// 받침 없이 떠 있는 가구가 방 메시에서 찾은 가구 윗면 바로 위(1 cm 안, 바닥 넓이 80 % 이상)에 있으면 그 위에 얹힌 것으로 적는다.
    /// 그 윗면의 id 는 장면을 열 때마다 새로 정해져 저장하지 않으므로(ScanSurface.storable), 되살린 가구는 높이만 가지고 돌아와 여기서 다시 얹힌다
    private func linkScanSupports() {
        guard let room, !room.scanned.isEmpty else { return }
        for i in placed.indices where placed[i].supportedBy == nil && placed[i].elevation >= 0.005 {
            if let on = stackLevels(i, clearance: false, ceiling: false)
                .first(where: { ScanSurface.isScan($0.id) && abs($0.elevation - placed[i].elevation) < 0.01 }) {
                placed[i].supportedBy = on.id
            }
        }
    }

    /// 3D 에 못 놓았지만 배치에 남은 가구(held)도 받침을 본다: 받침이 없어졌거나(지워져 되살리지 않은 가구 · 빼 본 기존 가구 ·
    /// 입주 상태로 없어진 기존 가구) 그 높이에 없으면 떨어진다 (저장 때 공중에 뜬 채 받침 id 를 달고 들어가지 않게).
    /// held 위의 held 는 그대로 둔다 (둘 다 3D 에 없다). 낮은 것부터. settleOrphans 끝에서 (같은 때에만) 부른다
    private func settleHeld() {
        guard let room else { return }
        for f in held.sorted(by: { $0.position.y < $1.position.y }).map(\.furnitureId) {
            guard let k = held.firstIndex(where: { $0.furnitureId == f }), let s = held[k].supportedBy,
                  !placed.contains(where: { $0.id == f }) else { continue }
            if !placed.contains(where: { $0.id == s }) && held.contains(where: { $0.furnitureId == s }) { continue }
            if heldItems[f] == nil {
                // 치수를 모른다: 받침 윗면이 그 높이에 있으면 그대로 (자리는 받침과 같이 옮겨 왔다: carryStack)
                let e = max(0, held[k].position.y - baseFloorY)
                let top: Double? = placed.first(where: { $0.id == s }).map { $0.yRange(floorY: room.floorY).upperBound - room.floorY }
                    ?? room.object(s).map { $0.position.y + $0.dimensions.height / 2 - room.floorY }
                if let top, abs(top - e) < 0.01 { continue }
            }
            dropHeld(k)                     // 치수를 알면 그 높이(1 cm 안)의 윗면을 다시 찾는다: 있으면 그대로 그 위
        }
    }

    /// held 가구 k 를 받쳐 줄 곳으로 내린다 (settleIfResting 과 같이 아래로만): 치수를 알면 지금 밑면 높이 아래에서 받쳐 줄 가장 높은
    /// 윗면(놓인 가구 · 기존 가구, 1 cm 안은 그 높이)으로, 모르면 바닥으로. 위에 얹힌 가구(놓인 것 · held)도 같이 내린다
    private func dropHeld(_ k: Int) {
        guard let room else { return }
        let f = held[k].furnitureId
        let e = max(0, held[k].position.y - baseFloorY)
        var to = 0.0, on: String? = nil
        if let g = heldItems[f] {
            let skip = Set(stackIds(on: f))
            let rest = placed.filter { !skip.contains($0.id) }
            let othersY = Dictionary(rest.map { ($0.id, $0.yRange(floorY: room.floorY)) }, uniquingKeysWith: { a, _ in a })
            let below = CollisionChecker.supports(g.rect, height: g.dims.height, room: room,
                                                  others: rest.map { (id: $0.id, rect: $0.rect) }, othersY: othersY, clearance: false)
                .map { (elevation: $0.top - room.floorY, id: $0.id) }
                .last { $0.elevation > 0.005 && $0.elevation <= e + 0.01 }
            if let below {
                to = below.elevation
                on = below.id
            }
        }
        setHeldElevation(k, to, supportedBy: on)
    }

    /// held 가구 k 의 띄운 높이를 바꾸고(위에 얹힌 가구도 같이: carryStack) 무엇에 얹혔는지 적는다 (바닥이면 nil)
    private func setHeldElevation(_ k: Int, _ value: Double, supportedBy: String?) {
        let f = held[k].furnitureId, p = held[k].position, yaw = held[k].rotation.yaw
        let e = max(0, p.y - baseFloorY), v = max(0, value)
        let on = v < 0.005 ? nil : supportedBy
        held[k].supportedBy = on
        held[k].position.y = baseFloorY + v
        heldItems[f]?.elevation = v
        heldItems[f]?.supportedBy = on
        carryStack(on: f, from: (x: p.x, z: p.z, yaw: yaw, elevation: e), to: (x: p.x, z: p.z, yaw: yaw, elevation: v))
    }

    /// 가구 id 위에 얹힌 가구들의 id (위의 위까지, 자기 자신은 빼고). 놓인 가구(placed)뿐 아니라
    /// 다시 놓기를 기다리는 가구(pendingCarry)와
    /// 3D 에 못 놓았지만 배치에 남은 가구(held)도 받침 · 얹힌 가구로 본다 (같은 가구가 여러 목록에 있으면 placed → pendingCarry → held 의 것)
    private func stackIds(on id: String) -> [String] {
        var above: [String: [String]] = [:], listed: Set<String> = []
        var all: [(id: String, on: String?)] = placed.map { (id: $0.id, on: $0.supportedBy) }
        all += (pendingCarry ?? []).map { (id: $0.id, on: $0.supportedBy) }
        all += held.map { (id: $0.furnitureId, on: $0.supportedBy) }
        for e in all where listed.insert(e.id).inserted {
            if let s = e.on { above[s, default: []].append(e.id) }
        }
        var found: [String] = [], seen: Set<String> = [id], queue = [id]
        while let cur = queue.popLast() {
            for f in above[cur] ?? [] where seen.insert(f).inserted {
                found.append(f)
                queue.append(f)
            }
        }
        return found
    }

    /// 가구 id 위에 얹힌 놓인 가구들 (placed 의 번호, 위의 위까지, 자기 자신은 빼고. 놓이지 않은 가구를 거쳐 얹힌 것도)
    private func dependents(of id: String) -> [Int] {
        stackIds(on: id).compactMap { f in placed.firstIndex { $0.id == f } }
    }

    /// 가구 하나의 자리: 바닥 위 x · z (m), 돌림 (도), 띄운 높이 (m)
    private typealias Spot = (x: Double, z: Double, yaw: Double, elevation: Double)

    /// 받친 가구가 old → new 로 옮겨지면(끌기 · 돌리기 · 높이) 그 위에 얹힌 가구들도 같이: 받친 가구 가운데를 축으로
    /// 같은 만큼 돌리고 옮기고, 같은 만큼 올리거나 내린다
    private func carryDependents(of old: PlacedItem, to new: PlacedItem) {
        carryStack(on: new.id, from: (x: old.x, z: old.z, yaw: old.yaw, elevation: old.elevation),
                   to: (x: new.x, z: new.z, yaw: new.yaw, elevation: new.elevation))
    }

    /// 장면을 다시 여는 중(keepPlaced, 새 장면을 보내기 전)에 화면에 남은 앞 장면에서 가구를 끌었다: 그 가구는 다시 놓기를 기다리는
    /// 목록(pendingCarry)에만 있다. 그 자리로 적고 위에 얹힌 것도 같이 옮긴다 — 새 장면에는 그 자리로 다시 놓고, 장면을 못 바꾸면(load 의
    /// catch) 그 자리로 되돌린다 (안 그러면 끈 자리가 버려져 화면과 다른 자리가 저장된다). 중력은 다시 놓은 뒤에 본다 (settleOrphans)
    private func moveCarried(_ id: String, x: Double, z: Double, yaw: Double) {
        guard let i = pendingCarry?.firstIndex(where: { $0.id == id }), let old = pendingCarry?[i] else { return }
        let new: Spot = (x: x, z: z, yaw: Self.normalize(yaw), elevation: old.elevation)
        pendingCarry?[i].x = new.x
        pendingCarry?[i].z = new.z
        pendingCarry?[i].yaw = new.yaw
        // 다시 놓은 뒤의 중력(settleOrphans)이 이 가구는 사용자가 옮긴 것으로 본다 (3D 에 없는 받침 위라도 떨어진다)
        if let now = pendingCarry?[i], Self.spotChanged(old, now) { movedWhileDeferred.insert(id) }
        carryStack(on: id, from: (x: old.x, z: old.z, yaw: old.yaw, elevation: old.elevation), to: new)
    }

    /// 끌기 · 돌리기로 자리가 바뀌었는가 (0.1 mm · 0.01° 넘게)
    private static func spotChanged(_ a: PlacedItem, _ b: PlacedItem) -> Bool {
        abs(a.x - b.x) > 1e-4 || abs(a.z - b.z) > 1e-4 || abs(normalize(a.yaw - b.yaw)) > 0.01
    }

    /// carryDependents 의 본체 (받침 id 의 자리 old → new). 놓인 가구는 뷰어에도 보낸다.
    /// 다시 놓기를 기다리는 가구(pendingCarry)는 적어 둔 자리를 옮겨 그 자리로 다시 놓이게 한다.
    /// 3D 에 못 놓았지만 배치에 남은 가구(held)는 적어 둔 자리를 옮겨 저장할 때 받침 위 그 자리로 들어가게 한다
    /// (안 그러면 받침이 옮겨 간 뒤 공중에 뜬 채 저장된다).
    private func carryStack(on id: String, from old: Spot, to new: Spot) {
        let dYaw = new.yaw - old.yaw, dy = new.elevation - old.elevation
        guard abs(new.x - old.x) > 1e-6 || abs(new.z - old.z) > 1e-6 || abs(dYaw) > 1e-6 || abs(dy) > 1e-6 else { return }
        let r = dYaw * .pi / 180, c = cos(r), s = sin(r)
        // Rect2D 와 같은 돌림 (로컬 x 축 = (cos, -sin)): (dx, dz) → (dx c + dz s, -dx s + dz c)
        func moved(_ x: Double, _ z: Double, _ yaw: Double, _ elevation: Double) -> Spot {
            let dx = x - old.x, dz = z - old.z
            return (x: new.x + dx * c + dz * s, z: new.z - dx * s + dz * c, yaw: Self.normalize(yaw + dYaw),
                    elevation: max(0, elevation + dy))
        }
        for f in stackIds(on: id) {
            if let j = placed.firstIndex(where: { $0.id == f }) {
                let m = moved(placed[j].x, placed[j].z, placed[j].yaw, placed[j].elevation)
                placed[j].x = m.x
                placed[j].z = m.z
                placed[j].yaw = m.yaw
                placed[j].elevation = m.elevation
                send(j)
            } else if let j = pendingCarry?.firstIndex(where: { $0.id == f }), let p = pendingCarry?[j] {
                let m = moved(p.x, p.z, p.yaw, p.elevation)
                pendingCarry?[j].x = m.x
                pendingCarry?[j].z = m.z
                pendingCarry?[j].yaw = m.yaw
                pendingCarry?[j].elevation = m.elevation
                // 화면에 남은 앞 장면에 아직 있으면 거기서도 옮긴다 (새 장면에 없는 가구면 뷰어가 무시한다)
                viewer.call("setFurnitureTransform", f, m.x, m.z, m.yaw, m.elevation)
            } else if let k = held.firstIndex(where: { $0.furnitureId == f }) {
                let p = held[k].position
                let m = moved(p.x, p.z, held[k].rotation.yaw, max(0, p.y - baseFloorY))
                held[k].position = Vec3(x: m.x, y: baseFloorY + m.elevation, z: m.z)
                held[k].rotation.yaw = m.yaw
                heldItems[f]?.x = m.x
                heldItems[f]?.z = m.z
                heldItems[f]?.yaw = m.yaw
                heldItems[f]?.elevation = m.elevation
            }
        }
    }

    private func send(_ i: Int) {
        viewer.call("setFurnitureTransform", placed[i].id, placed[i].x, placed[i].z, placed[i].yaw, placed[i].elevation)
    }

    /// 띄울 수 있는 가장 높은 곳: 천장 − 가구 높이 (방 높이를 모르면 2.4 m 천장)
    private func maxElevation(_ dims: Dimensions) -> Double {
        let h = room.map { $0.ceilingY - $0.floorY } ?? 2.4
        return max(0, h - dims.height)
    }

    private func clampElevation(_ v: Double, dims: Dimensions) -> Double {
        // 방 구조가 없는 매물에서 뷰어가 아직 천장을 못 잡았으면 어림 천장(2.4 m)으로 깎지 않는다 (.bounds 때 한 번 맞춘다)
        if room?.hasGeometry == false && !boundsAdopted { return max(0, v) }
        return min(max(0, v), maxElevation(dims))
    }

    /// 고른 가구를 뺀다. 그 위에 얹혀 있던 가구는 아래로 떨어진다 (다른 윗면이나 바닥으로)
    func removeSelected() {
        guard let id = selectedId else { return }
        placed.removeAll { $0.id == id }
        pendingCarry?.removeAll { $0.id == id }     // 다시 놓는 중에 뺐으면 장면이 죽어도 되돌리지 않는다
        // 저장된 배치를 되살리는 중이면 이 가구는 되살리지 않는다 (먼저 골라 놓았다 뺀 가구가 되살아나거나, 받지 못해 held 로 저장되지 않게).
        // 받침으로도 '아직 안 돌아온 것'이 아니다: 그 위의 가구는 바로 떨어진다
        restoreHandled.insert(id)
        held.removeAll { $0.furnitureId == id }
        heldItems[id] = nil
        gestureMoved.remove(id)                     // 끌던 중에 뺐으면 final 이 오지 않는다 (다시 놓은 뒤의 탭이 옮긴 것으로 잡히지 않게)
        movedWhileDeferred.remove(id)
        viewer.call("removeFurniture", id)
        selectedId = nil
        for k in placed.indices where placed[k].supportedBy == id { settleIfResting(k) }
        // 3D 에 못 놓았지만 배치에 남은 가구(held) 중 이 가구 위에 있던 것도 떨어진다 (저장 때 공중에 뜬 채 들어가지 않게)
        for f in held.filter({ $0.supportedBy == id }).map(\.furnitureId) {
            if let k = held.firstIndex(where: { $0.furnitureId == f }), !placed.contains(where: { $0.id == f }) { dropHeld(k) }
        }
        recheckAll()
    }

    func save(overwrite: Bool = false) async {
        guard !restorePending else {
            toast = "저장된 배치를 불러오는 중입니다. 다 불러온 뒤에 저장해 주세요"
            return
        }
        guard pendingCarry == nil else {            // 장면을 다시 열며 가구를 다시 놓는 중: 일부만 놓인 목록이다
            toast = "가구를 다시 놓는 중입니다. 다 놓은 뒤에 저장해 주세요"
            return
        }
        // 3D 에 못 놓았지만 배치에 남은 가구(held)도 그대로 넣는다. 방 메시에서 찾은 가구 윗면 받침은 id 를 빼고 높이만 저장한다
        let list = (placed.map { placement($0) } + held.filter { h in !placed.contains { $0.id == h.furnitureId } })
            .map { p -> Placement in
                var q = p
                q.supportedBy = ScanSurface.storable(p.supportedBy)
                return q
            }
        do {
            _ = try await ListingAPI.savePlacements(listingId, list, overwrite: overwrite)
            toast = "배치를 저장했습니다"
        } catch let e as APIError where e.status == 412 {
            // 다른 기기에서 먼저 저장함 (버전이 달라짐): 조용히 덮어쓰지 않고 물어본다
            confirmOverwrite = true
        } catch {
            self.error = error.userMessage
        }
    }

    /// 저장할 배치 하나. position.y = 가구 밑면 높이 (기준 바닥 + 띄운 높이)
    private func placement(_ p: PlacedItem) -> Placement {
        Placement(furnitureId: p.id, position: Vec3(x: p.x, y: baseFloorY + p.elevation, z: p.z), rotation: Rotation(yaw: p.yaw),
                  isPlaceable: p.ok, collisions: p.collisions, supportedBy: p.supportedBy)
    }

    /// 3D 에 놓지 못한 가구를 배치에 남긴다 (저장 때 그대로 넣는다). 이미 놓인 가구는 빼고, 같은 가구는 새것으로.
    /// item: 가구 정보를 알면 그 자리 (빈자리 찾기 · 충돌 판정에서 피한다)
    private func hold(_ p: Placement, item: PlacedItem? = nil) {
        guard !placed.contains(where: { $0.id == p.furnitureId }) else { return }
        held.removeAll { $0.furnitureId == p.furnitureId }
        held.append(p)
        heldItems[p.furnitureId] = item
        if let item { names[item.id] = item.furniture.label }
    }

    private func recheckAll() {
        guard let room else { return }
        // 3D 에 못 놓았지만 배치에 남은 가구(held) 중 치수를 아는 것도 부딪히는 상대로 (저장 때 그 자리에 들어간다)
        let ghosts = heldGhosts
        for i in placed.indices {
            let rest = placed.indices.filter { $0 != i }.map { placed[$0] } + ghosts
            let others = rest.map { (id: $0.id, rect: $0.rect) }
            let othersY = Dictionary(rest.map { ($0.id, $0.yRange(floorY: room.floorY)) },
                                     uniquingKeysWith: { a, _ in a })   // (같은 id 가 둘이어도 멈추지 않게)
            let yr = placed[i].yRange(floorY: room.floorY)
            // 높이가 겹치는 것끼리만 부딪힌다: 벽 선반은 그 아래 책상 · 침대와, 책상 위 스탠드는 책상과 겹치지 않는다
            placed[i].collisions = CollisionChecker.check(placed[i].rect, topY: yr.upperBound, room: room, others: others,
                                                          yRange: yr, othersY: othersY)
        }
        pushStates()
    }

    private func pushStates() {
        for p in placed { viewer.call("setFurnitureState", p.id, p.ok) }
    }

    private static func normalize(_ deg: Double) -> Double {
        var d = deg.truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 }
        if d <= -180 { d += 360 }
        return d
    }

    // MARK: - 가구 사진

    /// 가구 구분 · 가구 빼기를 열 때 부른다. 이 장면에서 아직 안 찍었으면 뷰어에 찍어 달라고 한다 (장면을 여는 중이면 다 연 뒤에)
    func requestShots() {
        guard !objects.isEmpty, shots.images.isEmpty, !shots.isTaking else { return }
        guard loading == nil else {
            shotsWanted = true
            return
        }
        shots.isTaking = true
        viewer.call("objectShots", [String](), 480, 360)
    }

    // MARK: - 가구 구분 (중개사) · 가구 빼 보기 (모두)

    /// 가구 구분 화면에서 고르는 대로 3D 테두리 색만 바꿔 보여 준다 (저장 전)
    func previewOwnership(_ objectId: String, _ type: String?) {
        viewer.call("setObjectOwnership", objectId, type ?? "")
    }

    /// 저장하지 않고 닫았을 때 색을 원래 구분으로 되돌린다
    func restoreOwnershipColors() {
        for o in objects { viewer.call("setObjectOwnership", o.objectId, o.ownershipType ?? "") }
    }

    /// 가구 빼 보기에서 고른 가구를 3D 에서 숨기고 충돌 판정에서도 뺀다. 창을 닫아도 그대로 둔다 (다시 열어 고르면 바뀐다)
    func previewRemoval(_ ids: [String]) {
        previewRemovedIds = ids
        viewer.call("setRemovedObjects", ids)
        if var r = room {
            r.objects = objects.filter { !ids.contains($0.objectId) }
            room = r
            settleOrphans()
            recheckAll()
        }
    }

    /// 가구 구분 · 버전만 다시 받는다 (씬과 배치한 가구는 그대로 둔다)
    func refreshSpaceInfo() async {
        do {
            let space = try await ListingAPI.space(listingId)
            latestSpaceVersion = space.spaceVersion
            if let old = spaceVersion, let new = space.spaceVersion, old != new {
                // 그 사이 다시 촬영됨: 벽 · 씬부터 바뀌었으니 현재 모습으로 전부 다시 연다
                let before = (kind: stateKind, preview: previewRemovedIds)
                stateKind = .current
                previewRemovedIds = nil
                await load(revert: { [weak self] in
                    self?.stateKind = before.kind
                    self?.previewRemovedIds = before.preview
                })
                return
            }
            latestSpaceVersion = space.spaceVersion
            spaceVersion = space.spaceVersion
            objectsVersion = space.objectsVersion
            objects = space.objects
            names.merge(Fmt.objectNames(space.objects)) { _, new in new }
            for o in space.objects {
                viewer.call("setObjectOwnership", o.objectId, o.ownershipType ?? "")
            }
            if let ids = previewRemovedIds {
                // 구분이 바뀌어 더는 뺄 수 없게 된 가구는 미리보기에서도 되돌린다
                let keep = ids.filter { id in space.objects.contains { $0.objectId == id && $0.canRemove } }
                if keep != ids {
                    previewRemovedIds = keep
                    viewer.call("setRemovedObjects", keep)
                }
            }
            if var r = room {
                let hidden = Set(previewRemovedIds ?? removedIds)
                r.objects = space.objects.filter { !hidden.contains($0.objectId) }
                if !space.objects.isEmpty { r.scanned = [] }    // 가구 목록이 생겼으면 그것으로 (같은 가구를 둘로 세지 않게)
                room = r
                settleOrphans()
                recheckAll()
            }
        } catch {
            if !error.isCancellation { self.error = error.userMessage }
        }
    }

    /// 입주 상태를 받아 완성될 때까지 기다린다. 실패했거나 내 것이 아니면(404) 알리고 nil
    private func readyRoomState(_ rsId: String, currentSpaceVersion: Int?) async -> RoomState? {
        do {
            var rs = try await RoomStateAPI.get(rsId)
            if rs.isProcessing, rs.jobId == nil {
                // 작업 번호를 안 주는 서버: 입주 상태 자체를 몇 번 다시 확인한다 (최대 약 2분)
                loading = "입주 예상 공간 만드는 중"
                for _ in 0..<40 where rs.isProcessing {
                    try await Task.sleep(for: .seconds(3))
                    rs = try await RoomStateAPI.get(rsId)
                }
            }
            if rs.isProcessing, let jobId = rs.jobId {
                loading = "입주 예상 공간 만드는 중"
                let job = try await JobAPI.wait(jobId) { [weak self] j in
                    self?.progress = j.progress.map { $0 / 100 }
                }
                progress = nil
                guard job.isDone else { throw ViewerError(job.failureMessage ?? "입주 예상 공간을 만들지 못했습니다") }
                rs = try await RoomStateAPI.get(rsId)
            }
            guard rs.isReady else { throw ViewerError("입주 예상 공간을 만들지 못했습니다. ‘가구 빼 보기’로 다시 만들어 주세요") }
            if let made = rs.sourceSpaceVersion, let current = currentSpaceVersion, made != current {
                throw ViewerError("공간을 다시 촬영해서 예전 입주 예상 공간은 쓸 수 없어요. ‘가구 빼 보기’로 다시 만들어 주세요")
            }
            return rs
        } catch {
            if !error.isCancellation { toast = error.userMessage }
            return nil
        }
    }

    func showRoomState(_ roomStateId: String) async {
        await switchState(to: .movein(roomStateId))  // 서버가 만든 입주 예상으로 바꾸면 미리 빼 본 것은 버린다
    }

    func showCurrent() async {
        await switchState(to: .current)
    }

    /// 상태를 바꿔 다시 연다. 새 장면을 못 보냈고 앞 장면이 화면에 남아 있으면 상태 · 미리 빼 본 가구도 그 장면 것으로 되돌린다
    /// (뷰어는 그 가구를 계속 숨기고 있고, 같은 버튼으로 다시 시도할 수 있게)
    private func switchState(to kind: RoomStateKind) async {
        let before = (kind: stateKind, preview: previewRemovedIds)
        stateKind = kind
        previewRemovedIds = nil
        await load(keepPlaced: true, revert: { [weak self] in
            self?.stateKind = before.kind
            self?.previewRemovedIds = before.preview
        })
    }
}

struct ViewerError: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}
