import Foundation

// 시퀀스 다이어그램(둘러방 v2)의 API 페이로드와 대응하는 Codable 모델.
// 좌표계: 미터, Y-up, 오른손(ARKit·three.js 와 동일). yaw 는 +Y 축 기준 반시계(위에서 볼 때), 도(°).
// 백엔드가 아직 정하지 않은 필드는 Optional 로 두어 디코딩이 깨지지 않게 한다.
// ID 는 숫자/문자열 어느 쪽으로 와도 받는다(@FlexibleID). 매물은 StayView 클래스 다이어그램의 필드명도 받는다.

// MARK: - 공통

struct Vec3: Codable, Hashable {
    var x: Double, y: Double, z: Double
    static let zero = Vec3(x: 0, y: 0, z: 0)
}

struct Dimensions: Codable, Hashable {
    var width: Double, height: Double, depth: Double   // x, y, z (yaw = 0 기준)
}

struct Rotation: Codable, Hashable { var yaw: Double }

struct BoundingBox: Codable, Hashable { var min: Vec3; var max: Vec3 }

/// 실패한 AI 작업의 원인 (서버 JobFailure)
struct JobFailure: Codable {
    var code: String?
    var message: String?
    var retryable: Bool?

    private enum CodingKeys: String, CodingKey { case code, message, retryable }

    /// 객체 {code, message, retryable} 가 기본. 문구만 문자열로 주는 서버도 받고, 다른 형태면 비워 둔다 (작업 상태 조회가 깨지지 않게)
    init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(), let text = try? single.decode(String.self) {
            message = text
            return
        }
        guard let c = try? decoder.container(keyedBy: CodingKeys.self) else { return }
        code = try? c.decodeIfPresent(String.self, forKey: .code)
        message = try? c.decodeIfPresent(String.self, forKey: .message)
        retryable = try? c.decodeIfPresent(Bool.self, forKey: .retryable)
    }
}

struct AIJob: Codable {
    @FlexibleID var jobId: String
    var status: String                 // QUEUED | RUNNING | RETRY_WAIT | COMPLETED | FAILED | CANCELED
    var progress: Double?              // 0–100
    var message: String?
    @FlexibleOptionalID var roomStateId: String? = nil     // ROOM_OBJECT_REMOVAL 완료 시
    var error: JobFailure? = nil       // 실패 원인 {code, message, retryable}
    var isDone: Bool { status == "COMPLETED" }
    /// 실패했을 때 보여 줄 문구. AI 가 보낸 사용자용 한국어 문장(error.message · message)이 있으면 그대로 쓴다 — 가구를 못 찾음 ·
    /// 크기를 못 잼(SCALE_UNRELIABLE, 크기를 지어내지 않으려고 일부러 멈춤) · 촬영 중 가구가 움직임 같은 것 (AI 팀 11.30).
    /// 한국어 문장이 없으면 아는 원인 코드는 앱 문구로, 대기열 3시간 초과("AI queue wait exceeded 180 minutes.")도, 아니면 서버가 보낸 message
    var failureMessage: String? {
        if status.uppercased().hasPrefix("CANCEL") { return "작업을 취소했어요. 같은 대상을 다시 촬영해 올릴 수 있어요." }
        for text in [error?.message, message] {
            if let t = text?.trimmingCharacters(in: .whitespacesAndNewlines), t.unicodeScalars.contains(where: { (0xAC00...0xD7A3).contains($0.value) }) {
                return t
            }
        }
        if let code = error?.code, let text = ServerErrorText.jobFailure[code] { return text }
        if [message, error?.message].contains(where: { $0?.lowercased().contains("queue wait exceeded") == true }) {
            return ServerErrorText.queueTimeout
        }
        return message
    }
    /// 끝났지만 결과가 없는 상태 (취소도 여기에 넣어야 폴링이 멈춘다)
    var isFailed: Bool { ["FAILED", "CANCELED", "CANCELLED"].contains(status.uppercased()) }
    /// AI 가 아직 손대지 않은 작업 (대기열). 오래 머물면 취소해 같은 대상을 다시 올릴 수 있다 (409 ACTIVE_JOB_EXISTS 해소)
    var isQueued: Bool { ["QUEUED", "RETRY_WAIT"].contains(status.uppercased()) }
    /// 상태를 사람 말로
    var statusLabel: String {
        switch status.uppercased() {
        case "QUEUED": return "대기 중"
        case "RUNNING", "PROCESSING": return "처리 중"
        case "RETRY_WAIT": return "다시 시도 대기 중"
        case "COMPLETED": return "완료"
        case "FAILED": return "실패"
        case "CANCELED", "CANCELLED": return "취소됨"
        default: return status
        }
    }
    var percent: Int? { progress.map { Int($0.rounded()) } }
    /// 촬영본을 올린 뒤 화면에 보여 주는 한 줄: "AI 처리 대기 중" · "AI 처리 중 40%" ("AI 처리 처리 중" 으로 겹쳐 나오던 것, 11.22)
    var processingText: String {
        switch status.uppercased() {
        case "QUEUED": return "AI 처리 대기 중"
        case "RETRY_WAIT": return "AI 처리 다시 시도 대기 중"
        default: return "AI 처리 중" + (percent.map { " \($0)%" } ?? "")
        }
    }
}

struct Accepted: Codable {             // 202 Accepted
    @FlexibleID var jobId: String
    var status: String?
    @FlexibleOptionalID var roomStateId: String? = nil
}

// MARK: - 매물

/// 보증금 / 월세 (만원). 전세는 monthly = 0
struct Price: Codable, Hashable {
    var deposit: Int
    var monthly: Int
}

extension Price {
    init(from decoder: Decoder) throws {
        let c = try LooseContainer(decoder)
        deposit = c.int("deposit") ?? 0
        monthly = c.int("monthly", "monthlyRent", "rent") ?? 0
    }
}

/// 입주 상태(가구를 뺀 공간)는 매물에 붙지 않는다. 만든 사람만 보는 개인 결과물이라 GET /listings/{id}/room-states 로 내 것을 찾는다.
struct Space3DInfo: Codable, Hashable {
    var status: String?                // NONE | QUEUED | RUNNING | COMPLETED | FAILED
    @FlexibleOptionalID var jobId: String? = nil
}

/// 매물을 올린 사람 요약. 누구나(집주인도) 매물을 올릴 수 있고, 중개사 인증을 받은 사람만 isVerifiedBroker = true
struct AgentSummary: Codable, Hashable {
    @FlexibleOptionalID var userId: String? = nil
    var name: String? = nil
    var officeName: String? = nil
    var phone: String? = nil
    var isVerifiedBroker: Bool? = nil

    var isVerified: Bool { isVerifiedBroker == true }
}

extension AgentSummary {
    /// 명세 v1.1 의 owner {userId, displayName, isVerifiedBroker, officeName, phone} 도 받는다
    init(from decoder: Decoder) throws {
        let c = try LooseContainer(decoder)
        _userId = FlexibleOptionalID(wrappedValue: c.id("userId", "id"))
        name = c.string("name", "displayName", "nickname")
        officeName = c.string("officeName", "office")
        phone = c.string("phone", "phoneNumber")
        isVerifiedBroker = c.value(Bool.self, "isVerifiedBroker", "verifiedBroker", "isVerified", "verified")
    }
}

struct Listing: Codable, Identifiable, Hashable {
    var id: String { listingId }
    @FlexibleID var listingId: String
    var location: String
    var price: Price
    var dealType: String? = nil            // MONTHLY | JEONSE
    var maintenanceFee: Int? = nil         // 관리비 (만원). nil = 협의
    var roomType: String? = nil            // ONE_ROOM | TWO_ROOM | THREE_ROOM | OFFICETEL
    var floor: Int? = nil
    var totalFloors: Int? = nil
    var area: Double? = nil                // 전용면적 ㎡
    var supplyArea: Double? = nil          // 공급면적 ㎡
    var rooms: Int? = nil
    var bathrooms: Int? = nil
    var availableFrom: String? = nil       // "IMMEDIATE" 또는 yyyy-MM-dd
    var rentalOptions: [String]? = nil
    var thumbnailUri: String? = nil
    var imageUris: [String]? = nil
    var latitude: Double? = nil
    var longitude: Double? = nil
    var livingEnvironment: String? = nil   // 생활 환경 (편의시설·교통 등 자유 텍스트)
    var agent: AgentSummary? = nil
    var isScrapped: Bool? = nil
    var space3DInfo: Space3DInfo? = nil

    var isSpaceReady: Bool { space3DInfo?.status == "COMPLETED" }
    /// 3D 를 만드는 중 (대기 포함). 실서버는 space3DInfo.status 를 NONE, COMPLETED 로만 주고, 만드는 동안에는 jobId(서버의 activeJobId,
    /// 작업이 끝나거나 실패, 취소되면 서버가 지운다)를 붙인다. 데모 서버는 QUEUED, RUNNING 으로 준다 (12.04)
    var isSpaceGenerating: Bool {
        switch space3DInfo?.status ?? "NONE" {
        case "QUEUED", "RUNNING": return true
        case "NONE": return space3DInfo?.jobId != nil
        default: return false
        }
    }
    var coverUri: String? { thumbnailUri ?? imageUris?.first }
    var photoUris: [String] {
        if let imgs = imageUris, !imgs.isEmpty { return imgs }
        return thumbnailUri.map { [$0] } ?? []
    }
    var hasCoordinate: Bool { latitude != nil && longitude != nil }
}

extension Listing {
    /// v2 API(location, price{deposit,monthly}) 와 StayView 다이어그램(address, deposit, monthlyRent, availableDate …) 둘 다 받는다.
    init(from decoder: Decoder) throws {
        let c = try LooseContainer(decoder)
        guard let id = c.id("listingId", "spaceId", "id") else {
            throw DecodingError.keyNotFound(AnyCodingKey(stringValue: "listingId")!,
                                            .init(codingPath: decoder.codingPath, debugDescription: "매물 ID(listingId) 가 없습니다"))
        }
        _listingId = FlexibleID(wrappedValue: id)
        location = c.string("location", "address", "roadAddress") ?? ""
        price = c.value(Price.self, "price")
            ?? Price(deposit: c.int("deposit") ?? 0, monthly: c.int("monthly", "monthlyRent", "rent") ?? 0)
        dealType = c.string("dealType", "tradeType", "contractType")
        maintenanceFee = c.int("maintenanceFee", "managementFee")
        roomType = c.string("roomType")
        floor = c.int("floor")
        totalFloors = c.int("totalFloors", "buildingFloors", "totalFloor")
        area = c.double("area", "exclusiveArea")
        supplyArea = c.double("supplyArea")
        rooms = c.int("rooms", "roomCount")
        bathrooms = c.int("bathrooms", "bathroomCount")
        availableFrom = c.string("availableFrom", "availableDate", "moveInDate")
        rentalOptions = c.value([String].self, "rentalOptions", "options")
        thumbnailUri = c.string("thumbnailUri", "thumbnailUrl", "thumbnail")
        imageUris = c.value([String].self, "imageUris", "imageUrls", "images", "photos")
            ?? c.value([ImageRef].self, "images", "spaceImages", "photos")
                .map { $0.sorted { ($0.order ?? 0) < ($1.order ?? 0) }.map(\.uri) }
        latitude = c.double("latitude", "lat")
        longitude = c.double("longitude", "lng", "lon")
        livingEnvironment = c.string("livingEnvironment", "livingEnvironmentInfo")
        if let a = c.value(AgentSummary.self, "agent", "broker", "owner") {
            agent = a
        } else if let agentId = c.id("agentId", "brokerId", "ownerId") {
            agent = AgentSummary(userId: agentId, name: c.string("agentName"), officeName: c.string("officeName"),
                                 phone: c.string("agentPhone"))
        }
        isScrapped = c.value(Bool.self, "isScrapped", "scrapped", "isFavorite", "favorite")
        if let s = c.value(Space3DInfo.self, "space3DInfo", "space3dInfo") {
            space3DInfo = s
        } else if let status = c.string("modelStatus", "spaceStatus") {
            space3DInfo = Space3DInfo(status: status)
        }
    }
}

/// 이미지가 객체 배열로 올 때 ({imageUrl, imageOrder})
private struct ImageRef: Decodable {
    let uri: String
    let order: Int?
    init(from decoder: Decoder) throws {
        let c = try LooseContainer(decoder)
        guard let u = c.string("uri", "url", "imageUrl", "imageUri") else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "이미지 URL 없음"))
        }
        uri = u
        order = c.int("imageOrder", "order")
    }
}

struct CreateListingRequest: Codable {
    var location: String
    var dealType: String
    var price: Price
    var maintenanceFee: Int?
    var roomType: String
    var floor: Int?
    var totalFloors: Int?
    var area: Double
    var supplyArea: Double?
    var rooms: Int?
    var bathrooms: Int?
    var availableFrom: String
    var rentalOptions: [String]
    var latitude: Double?
    var longitude: Double?
}

struct CreateListingResponse: Codable { @FlexibleID var listingId: String }

extension CreateListingResponse {
    init(from decoder: Decoder) throws {
        let c = try LooseContainer(decoder)
        guard let id = c.id("listingId", "spaceId", "id") else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "응답에 listingId 가 없습니다"))
        }
        _listingId = FlexibleID(wrappedValue: id)
    }
}

// MARK: - 3D 공간 (GET /listings/{id}/space)

struct Wall: Codable, Identifiable {
    @FlexibleID var id: String
    var from: [Double]                 // [x, z] 실내면 기준
    var to: [Double]
    var height: Double?
}

struct Opening: Codable, Identifiable {
    @FlexibleID var id: String
    var type: String                   // door | window
    var position: Vec3                 // 중심
    var rotation: Rotation
    var dimensions: Dimensions         // width(가로) height(세로) depth(두께)
}

struct RoomGeometry: Codable {
    var floorHeight: Double?
    var ceilingHeight: Double?
    var walls: [Wall]
    var doors: [Opening]?
    var windows: [Opening]?
    var boundingBox: BoundingBox?
}

struct RoomDimensions: Codable { var width: Double; var depth: Double; var height: Double; var area: Double? }

struct SceneObject: Codable, Identifiable {
    var id: String { objectId }
    @FlexibleID var objectId: String
    var category: String
    var position: Vec3
    var rotation: Rotation
    var dimensions: Dimensions
    var ownershipType: String?         // PERSONAL | RENTAL_OPTION | UNKNOWN (nil 도 미분류)
    var removable: Bool? = nil         // false = 구조물 · 고정 설비. 없으면 종류로 판단
    /// 방 메시와 따로 온 이 가구의 GLB (AI 메시 파이프라인의 가구별 GLB). 미터 · Y-up, 원점 = 상자 중심.
    /// 있으면 뷰어가 이 모델을 position · rotation.yaw 자리에 그리고, ‘가구 빼 보기’는 이 모델만 숨긴다
    var modelUri: String? = nil
    /// 한국어 이름 (AI 팀 12.03, objects.json labelKo). 있으면 목록과 3D 라벨에 종류 이름 대신 쓴다
    var labelKo: String? = nil

    var isPersonal: Bool { ownershipType == "PERSONAL" }
    var isRentalOption: Bool { ownershipType == "RENTAL_OPTION" }
    var isUnclassified: Bool { ownershipType == nil || ownershipType == "UNKNOWN" }
    var isFixture: Bool {
        if Self.neverFixture.contains(category) { return false }
        return !(removable ?? !Self.fixtureCategories.contains(category))
    }
    /// 입주 상태에서 뺄 수 있는 가구: 중개사가 개인 가구로 구분했고 고정 설비가 아닌 것 (명세 v1: PERSONAL + removable)
    var canRemove: Bool { isPersonal && !isFixture }

    /// 서버가 removable: false 로 보내도 고정 설비로 보지 않는 종류. 침대를 고정 설비로 보내는 서버 응답이 있어서 (실서버 시험 매물, 11.19)
    static let neverFixture: Set<String> = ["bed"]
    /// RoomPlan 종류 중 빼는 게 말이 안 되는 고정 설비
    static let fixtureCategories: Set<String> = ["sink", "toilet", "bathtub", "fireplace", "stairs", "stove", "oven", "dishwasher"]
    /// 서버가 objects 에 유리를 섞어 보낼 때의 종류. 가구가 아니므로 SpaceResponse.glass 로 옮긴다
    static let glassCategory = "glass"

    /// 내 가구로 가져올 때의 가구 종류 (내 가구는 bed · desk · sofa · closet · storage · chair · other)
    var furnitureCategory: String {
        switch category.lowercased() {
        case "bed": return "bed"
        case "table", "desk": return "desk"
        case "sofa": return "sofa"
        case "chair": return "chair"
        case "closet", "wardrobe": return "closet"
        case "storage", "shelf", "cabinet": return "storage"
        default: return "other"
        }
    }
}

extension SceneObject {
    /// objects.json 형식이 조금 달라도 읽는다 (AI 팀 12.03). RoomPlan 밖에서 잰 물체(천장 빨래건조대 rack_1 등)는
    /// category 가 없거나 RoomPlan 에 없는 값일 수 있어 "other" 로 두고, modelUri 가 있으면 뷰어가 그 모델을 그린다
    init(from decoder: Decoder) throws {
        let c = try LooseContainer(decoder)
        guard let id = c.id("objectId", "id"), let position = c.value(Vec3.self, "position"),
              let dimensions = c.value(Dimensions.self, "dimensions") else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "가구 정보(objectId, position, dimensions)가 없습니다"))
        }
        func text(_ s: String?) -> String? {
            guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
            return t
        }
        self.init(objectId: id, category: text(c.string("category", "kind")) ?? "other", position: position,
                  rotation: c.value(Rotation.self, "rotation") ?? Rotation(yaw: 0), dimensions: dimensions,
                  ownershipType: c.string("ownershipType"), removable: c.value(Bool.self, "removable"),
                  modelUri: text(c.string("modelUri", "modelUrl")), labelKo: text(c.string("labelKo", "label_ko", "nameKo")))
    }
}

/// 거울 사각형 (AI 팀 12.03, mirror.json). 뷰어가 이 자리에 평면 반사를 그린다.
/// center 가운데, normal 법선, u 가로 방향, v 세로 방향 (미터, ARKit 좌표), width 가로, height 세로
struct MirrorPlane: Codable, Hashable {
    var center: [Double]
    var normal: [Double]
    var u: [Double]
    var v: [Double]
    var width: Double
    var height: Double

    init(from decoder: Decoder) throws {
        let c = try LooseContainer(decoder)
        func vec(_ name: String) -> [Double]? {
            if let a = c.value([Double].self, name), a.count >= 3 { return Array(a.prefix(3)) }
            if let p = c.value(Vec3.self, name) { return [p.x, p.y, p.z] }
            return nil
        }
        guard let center = vec("center"), let normal = vec("normal"),
              let width = c.value(Double.self, "width", "w"), let height = c.value(Double.self, "height", "h") else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "거울 정보가 모자랍니다"))
        }
        self.center = center; self.normal = normal
        u = vec("u") ?? [1, 0, 0]; v = vec("v") ?? [0, 1, 0]
        self.width = width; self.height = height
    }

    /// mirror.json 은 [거울, …], {"mirrors": [거울, …]}, {거울 하나} 중 어느 것이든 읽는다
    static func list(from data: Data) -> [MirrorPlane] {
        let d = JSONDecoder()
        if let a = try? d.decode([LossyItem<MirrorPlane>].self, from: data) { return a.compactMap(\.value) }
        struct Wrapped: Decodable { var mirrors: [LossyItem<MirrorPlane>] }
        if let w = try? d.decode(Wrapped.self, from: data) { return w.mirrors.compactMap(\.value) }
        if let one = try? d.decode(MirrorPlane.self, from: data) { return [one] }
        return []
    }
}

/// POST /furniture/object-imports. 내가 촬영한 방에서 개인 가구로 정한 가구를 내 가구로 가져온다 (11.20 앱 제안, 12.03 백엔드가 이 형식으로 추가하기로 함)
struct ObjectImportRequest: Codable {
    struct Item: Codable { var objectId: String; var name: String; var category: String }
    var listingId: String
    var objects: [Item]
}

/// 서버(AI)가 LiDAR 로 찾은 투명 유리 하나 (tools/capture/glass_tools.py 가 만드는 glass.json 의 objects 와 같은 모양).
/// LiDAR 레이저는 맑은 유리를 통과해서 스캔에는 유리가 비어 있다 → 뷰어가 이 자리에 반투명 유리 상자를 그린다
struct GlassPane: Codable, Identifiable {
    var id: String { objectId }
    @FlexibleID var objectId: String
    var glassKind: String? = nil       // window | door | wall(RoomPlan 은 벽이라고 한 유리벽) | gap(RoomPlan 이 벽을 못 찾은 자리)
    var position: Vec3                 // 중심
    var rotation: Rotation             // yaw: +Y 축 반시계(위에서 볼 때), 도. 폭(width)이 벽을 따라간다
    var dimensions: Dimensions         // width(가로) height(세로) depth(두께, 보통 0.01)
}

struct SpaceResponse: Codable {
    var threeDgsUri: String?           // scene_current.ply (3DGS)
    var pointsUri: String?             // points.ply (7–8주차 MVP 용, 선택)
    var roomGeometry: RoomGeometry?
    var roomDimensions: RoomDimensions?
    var objects: [SceneObject]
    var collisionGeometryUri: String?  // glb
    var spaceVersion: Int? = nil       // 다시 촬영할 때마다 +1
    var objectsVersion: Int? = nil     // 중개사가 가구 구분을 바꿀 때마다 +1 (입주 상태 요청에 그대로 보낸다)
    /// 서버가 LiDAR 로 찾은 투명 유리 (선택). 뷰어가 반투명 유리로 그리고, 가구 목록 · 가구 구분 · 충돌 판정에는 넣지 않는다
    var glass: [GlassPane] = []
    /// 방 메시: room.glb (또는 면이 있는 PLY · OBJ). AI 팀 메시 파이프라인(export_space.py)의 결과, ARKit 좌표 그대로.
    /// 있으면 3dgsUri · pointsUri 보다 먼저 쓴다. 가구는 objects[].modelUri 로 따로 온다
    var meshUri: String? = nil
    /// 폰용 방 메시 (선택, AI 팀 11.20): 텍스처를 KTX2(Basis)로 압축한 판. 폰에서는 이것을 가장 먼저 연다
    var meshMobileUri: String? = nil
    /// 폰용 방 메시를 이 기기에서 못 열 때(뷰어가 죽음 · 읽기 실패) 여는 판 (선택, 약 48 MB). 이것도 안 되면 점구름으로
    var meshFallbackUri: String? = nil
    /// 거울 (선택, AI 팀 12.03). 응답에 바로 오거나(mirrors) mirror.json 주소(mirrorUri)로 온다
    var mirrors: [MirrorPlane] = []
    var mirrorUri: String? = nil

    enum CodingKeys: String, CodingKey {
        case threeDgsUri = "3dgsUri", pointsUri, roomGeometry, roomDimensions, objects, collisionGeometryUri
        case spaceVersion, objectsVersion, glass, meshUri, meshMobileUri, meshFallbackUri, mirrors, mirrorUri
    }

    /// 이 앱(폰)에서 열어 볼 방 메시 순서: 폰용 KTX2 판 → 대체판(48 MB). 폰용 판이 없으면 meshUri 가 첫째.
    /// 폰용 판이 있으면 meshUri(PC 용 고해상도일 수 있다)는 쓰지 않는다. 모두 못 열면 점구름(pointsUri · 3dgsUri)으로 간다
    var phoneMeshCandidates: [String] {
        func given(_ u: String?) -> String? { u.flatMap { $0.isEmpty ? nil : $0 } }
        var out: [String] = []
        for case let u? in [given(meshMobileUri) ?? given(meshUri), given(meshFallbackUri)] where !out.contains(u) { out.append(u) }
        return out
    }
}

/// 장면 파일의 종류를 주소로 가늠한다
enum SceneAsset {
    /// 확장자가 .glb · .gltf · .obj 면 메시. PLY 는 메시 · 3DGS · 점이 모두 될 수 있어 뷰어가 파일 머리말을 보고 정한다
    static func isMesh(_ uri: String) -> Bool {
        let path = uri.split(whereSeparator: { $0 == "?" || $0 == "#" }).first.map(String.init) ?? uri
        return ["glb", "gltf", "obj"].contains((path as NSString).pathExtension.lowercased())
    }
}

extension SpaceResponse {
    /// objects 가 빠져 있어도(가구 인식 전) 디코딩되게 한다
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        threeDgsUri = try c.decodeIfPresent(String.self, forKey: .threeDgsUri)
        pointsUri = try c.decodeIfPresent(String.self, forKey: .pointsUri)
        let loose = try? LooseContainer(decoder)
        meshUri = loose?.string("meshUri", "meshUrl", "roomMeshUri", "roomUri")
        meshMobileUri = loose?.string("meshMobileUri", "meshMobileUrl", "mobileMeshUri")
        meshFallbackUri = loose?.string("meshFallbackUri", "meshFallbackUrl", "fallbackMeshUri")
        mirrorUri = loose?.string("mirrorUri", "mirrorUrl", "mirrorsUri", "mirrorJsonUri")
        if let list = loose?.value([LossyItem<MirrorPlane>].self, "mirrors") { mirrors = list.compactMap(\.value) }
        else if let one = loose?.value(MirrorPlane.self, "mirror") { mirrors = [one] }
        roomGeometry = try c.decodeIfPresent(RoomGeometry.self, forKey: .roomGeometry)
        roomDimensions = try c.decodeIfPresent(RoomDimensions.self, forKey: .roomDimensions)
        let all = (try c.decodeIfPresent([LossyItem<SceneObject>].self, forKey: .objects) ?? []).compactMap(\.value)   // 하나를 못 읽어도 방은 연다
        objects = all.filter { $0.category != SceneObject.glassCategory }
        collisionGeometryUri = try c.decodeIfPresent(String.self, forKey: .collisionGeometryUri)
        spaceVersion = try? c.decodeIfPresent(Int.self, forKey: .spaceVersion)
        objectsVersion = try? c.decodeIfPresent(Int.self, forKey: .objectsVersion)
        // 유리는 보여 주기용이라 잘못 와도 공간 전체를 못 여는 일은 없게 한다. objects 에 category "glass" 로 섞여 와도 유리로 옮긴다
        let separate = (try? c.decodeIfPresent([GlassPane].self, forKey: .glass)) ?? []
        glass = separate + all.filter { $0.category == SceneObject.glassCategory }.map {
            GlassPane(objectId: $0.objectId, glassKind: nil, position: $0.position, rotation: $0.rotation, dimensions: $0.dimensions)
        }
    }
}

// MARK: - 입주 상태 (room-states)
// 명세 v1 방식: 가구 구분(개인 가구 / 임대 옵션)은 매물을 올린 중개사가 하고,
// 가구를 뺀 입주 상태는 보는 사람이 각자 만든다. 입주 상태는 만든 사람만 볼 수 있다.

struct ObjectOwnershipPatch: Codable {
    struct Item: Codable { var objectId: String; var ownershipType: String? }   // PERSONAL | RENTAL_OPTION | UNKNOWN
    var objects: [Item]
}

/// POST /listings/{id}/room-states. 버전은 GET space 에서 받은 값 (중간에 구분이 바뀌면 서버가 409)
struct RoomStateRequest: Codable {
    var sourceSpaceVersion: Int? = nil
    var sourceObjectsVersion: Int? = nil
    var removedObjectIds: [String]
}

struct RoomState: Codable {
    @FlexibleOptionalID var roomStateId: String? = nil
    @FlexibleOptionalID var listingId: String? = nil
    @FlexibleOptionalID var createdBy: String? = nil
    var status: String? = nil                // PROCESSING | READY | FAILED | CANCELED (없으면 완성본으로 본다)
    @FlexibleOptionalID var jobId: String? = nil
    var sourceSpaceVersion: Int? = nil
    var sourceObjectsVersion: Int? = nil
    var createdAt: String? = nil
    var sceneUri: String?
    var pointsUri: String?
    var collisionGeometryUri: String?
    @FlexibleIDs var removedObjectIds: [String] = []
    var remainingObjects: [SceneObject]?     // 없으면 removedObjectIds 로 걸러서 쓴다

    var isReady: Bool { status == nil || status == "READY" }
    var isProcessing: Bool { status == "PROCESSING" }
}

// MARK: - 가구

struct Furniture: Codable, Identifiable, Hashable {
    var id: String { furnitureId }
    @FlexibleID var furnitureId: String
    var name: String?
    var category: String?
    var status: String?
    var modelUri: String?              // glb
    var dimensions: Dimensions?
    var boundingBox: BoundingBox?
    var collisionMeshUri: String?
    var thumbnailUri: String?
    var activeJobId: String? = nil     // 진행 중인 AI 작업 (가구 촬영 처리). 대기열에 오래 머물면 앱에서 취소할 수 있다
    /// 서버마다 완료를 COMPLETED · READY 로 다르게 준다 (명세 v1 은 READY)
    var isReady: Bool { modelUri != nil && dimensions != nil && (status == nil || status == "COMPLETED" || status == "READY") }
    var label: String { name ?? category ?? furnitureId }
    var isFailed: Bool { status?.uppercased() == "FAILED" }
    /// 내 가구 목록에서 촬영으로 이어 갈 가구: 등록만 하고 아직 안 찍음(DRAFT) → "촬영하기",
    /// 3D 를 못 만들었거나(FAILED) 처리를 취소함 → "다시 촬영" (AI 팀 11.30: 실패하면 이유를 보여 주고 다시 촬영으로)
    var captureAction: String? {
        guard !isReady, activeJobId == nil else { return nil }
        switch status?.uppercased() {
        case "DRAFT": return "촬영하기"
        case "FAILED", "CANCELED", "CANCELLED": return "다시 촬영"
        default: return nil
        }
    }
}

/// POST /furniture. measuredDimensions = 줄자로 잰 크기(m, 선택): 촬영으로 크기를 확실히 재지 못해도(SCALE_UNRELIABLE) 이 크기로 3D 가 나온다 (AI 팀 11.30)
struct CreateFurnitureRequest: Codable {
    var name: String
    var category: String
    var measuredDimensions: Dimensions? = nil
}
struct CreateFurnitureResponse: Codable { @FlexibleID var furnitureId: String }

extension Furniture {
    /// 앱 형식(modelUri · dimensions · thumbnailUri)과 명세 형식(model{modelAsset, collisionAsset, dimensions, boundingBox} ·
    /// thumbnail AssetRef)을 모두 받는다. 카탈로그에서 넣은 가구(POST /furniture/from-catalog)도 같은 Furniture 다 (11.20)
    init(from decoder: Decoder) throws {
        let c = try LooseContainer(decoder)
        guard let id = c.id("furnitureId", "id") else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "가구 번호가 없습니다"))
        }
        let model = c.value(FurnitureModelInfo.self, "model", "activeModel")
        _furnitureId = FlexibleID(wrappedValue: id)
        name = c.string("name")
        category = c.string("category")
        status = c.string("status")
        modelUri = c.string("modelUri", "modelUrl") ?? model?.modelUri
        dimensions = c.value(Dimensions.self, "dimensions") ?? model?.dimensions
            ?? c.value(Dimensions.self, "measuredDimensions")
        boundingBox = c.value(BoundingBox.self, "boundingBox") ?? model?.boundingBox
        collisionMeshUri = c.string("collisionMeshUri") ?? model?.collisionAsset?.uri
        thumbnailUri = c.string("thumbnailUri", "thumbnailUrl") ?? c.value(AssetRef.self, "thumbnail")?.url
            ?? c.value([AssetRef].self, "photos")?.first?.url
        activeJobId = c.id("activeJobId", "currentJobId")
    }

    /// 가구 종류를 앱 종류 하나로: 서버 열거(BED · WARDROBE · SHELF · TABLE …, 대문자)와 앱 값(bed · closet · storage …) 모두
    /// → bed · sofa · desk · chair · closet · storage · other
    static func kind(_ raw: String?) -> String {
        let k = (raw ?? "").trimmed.lowercased()
        switch k {
        case "bed": return "bed"
        case "sofa": return "sofa"
        case "desk", "table": return "desk"
        case "chair": return "chair"
        case "closet", "wardrobe": return "closet"
        case "storage", "shelf", "cabinet": return "storage"
        default: break
        }
        if k.contains("sofa") || k.contains("couch") { return "sofa" }
        if k.contains("bed") { return "bed" }
        if k.contains("desk") || k.contains("table") { return "desk" }
        if k.contains("chair") || k.contains("stool") { return "chair" }
        if k.contains("wardrobe") || k.contains("closet") { return "closet" }
        if ["storage", "shelf", "cabinet", "drawer", "dresser", "bookcase"].contains(where: { k.contains($0) }) { return "storage" }
        return "other"
    }
}

// MARK: - 서버 파일 참조 · 가구 모델 (명세 v1 · v1.1)

/// 서버 파일 참조 (명세 AssetRef {fileId, contentType, byteSize, sha256, format} + v1.1 의 url · urlExpiresAt).
/// 앱은 url(서명 주소)을 바로 쓰고, url 이 없으면 "asset:<fileId>" 로 적어 두었다가 열 때 GET /assets/{fileId}/download 로 주소를 받는다.
/// 주소 문자열 하나만 와도 받는다
struct AssetRef: Decodable, Hashable {
    var fileId: String?
    var url: String?
    var urlExpiresAt: String?
    var contentType: String?
    var byteSize: Int?
    var sha256: String?
    var format: String?

    static let scheme = "asset:"

    /// 뷰어 · 내려받기에 쓰는 주소 (url, 없으면 asset:<fileId>). 썸네일처럼 바로 그려야 하는 곳은 url 만 쓴다
    var uri: String? { url ?? fileId.map { Self.scheme + $0 } }

    init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(), let text = try? single.decode(String.self) {
            url = text.isEmpty ? nil : text
            return
        }
        let c = try LooseContainer(decoder)
        fileId = c.id("fileId", "id")
        url = c.string("url", "downloadUrl", "signedUrl", "uri", "href")
        urlExpiresAt = c.string("urlExpiresAt", "expiresAt")
        contentType = c.string("contentType", "mimeType")
        byteSize = c.int("byteSize", "size")
        sha256 = c.string("sha256")
        format = c.string("format")
    }
}

/// GET /assets/{fileId}/download 응답 ({url} 또는 주소 문자열)
struct AssetDownload: Decodable {
    var url: String

    init(from decoder: Decoder) throws {
        if let text = try? decoder.singleValueContainer().decode(String.self) {
            url = text
            return
        }
        let c = try LooseContainer(decoder)
        guard let u = c.string("url", "downloadUrl", "signedUrl", "uri") else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "다운로드 주소가 없습니다"))
        }
        url = u
    }
}

/// 명세의 가구 모델 (Furniture.model · 카탈로그 상세의 model): GLB · 충돌 메시 AssetRef 와 치수
struct FurnitureModelInfo: Decodable, Hashable {
    var modelAsset: AssetRef?
    var collisionAsset: AssetRef?
    var dimensions: Dimensions?
    var boundingBox: BoundingBox?
    var modelVersion: Int?
    var directUri: String?             // AssetRef 대신 주소 문자열(modelUri)로 오는 경우

    var modelUri: String? { modelAsset?.uri ?? directUri }

    init(from decoder: Decoder) throws {
        let c = try LooseContainer(decoder)
        modelAsset = c.value(AssetRef.self, "modelAsset", "glbAsset", "asset")
        collisionAsset = c.value(AssetRef.self, "collisionAsset")
        dimensions = c.value(Dimensions.self, "dimensions")
        boundingBox = c.value(BoundingBox.self, "boundingBox")
        modelVersion = c.int("modelVersion", "version")
        directUri = c.string("modelUri", "modelUrl")
    }
}

// MARK: - 이케아 카탈로그 (11.20)

/// 카탈로그 가구 한 개 (GET /catalog/furniture · /catalog/furniture/{catalogId}).
/// 고르면 POST /furniture/from-catalog 로 바로 내 가구가 된다 (촬영 · 3D 만들기 없음). model 은 상세에만 온다
struct CatalogItem: Decodable, Identifiable, Hashable {
    var id: String { catalogId }
    var catalogId: String
    var brand: String? = nil
    var article: String? = nil         // 품번
    var name: String
    var category: String? = nil        // 서버 열거 (CHAIR · SHELF …)
    var dimensions: Dimensions? = nil  // 미터
    var thumbnailUri: String? = nil    // thumbnail(AssetRef).url
    var sourceUrl: String? = nil       // 상품 페이지
    var model: FurnitureModelInfo? = nil

    /// 앱 종류 (bed · sofa · desk · chair · closet · storage · other)
    var kind: String { Furniture.kind(category) }

    /// 상품 페이지 (http(s) 일 때만)
    var sourceLink: URL? {
        guard let s = sourceUrl, let u = URL(string: s), let scheme = u.scheme?.lowercased(), scheme.hasPrefix("http") else { return nil }
        return u
    }
}

extension CatalogItem {
    init(from decoder: Decoder) throws {
        let c = try LooseContainer(decoder)
        guard let id = c.id("catalogId", "id") else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "카탈로그 번호가 없습니다"))
        }
        let model = c.value(FurnitureModelInfo.self, "model")
        catalogId = id
        brand = c.string("brand")
        article = c.string("article", "articleNumber", "sku")
        name = c.string("name", "title") ?? article ?? id
        category = c.string("category")
        dimensions = c.value(Dimensions.self, "dimensions") ?? model?.dimensions
        thumbnailUri = c.value(AssetRef.self, "thumbnail")?.url ?? c.string("thumbnailUri", "thumbnailUrl", "imageUrl")
        sourceUrl = c.string("sourceUrl", "productUrl")
        self.model = model
    }
}

/// 카탈로그 목록 한 쪽: 명세 목록 형식 {items, page{nextCursor, hasNext}} · 배열 · {data: […]} 모두.
/// 못 읽는 항목 하나 때문에 목록 전체가 안 보이지 않게 그 항목만 건너뛴다
struct CatalogPage: Decodable {
    var items: [CatalogItem]
    var nextCursor: String?

    init(items: [CatalogItem], nextCursor: String? = nil) {
        self.items = items
        self.nextCursor = nextCursor
    }

    init(from decoder: Decoder) throws {
        items = try FlexibleList<LossyItem<CatalogItem>>(from: decoder).items.compactMap(\.value)
        nextCursor = nil
        guard let c = try? LooseContainer(decoder) else { return }
        if let page = c.value(CatalogPageInfo.self, "page", "pageInfo") {
            nextCursor = page.hasNext == false ? nil : page.nextCursor
        } else {
            nextCursor = c.string("nextCursor")
        }
    }
}

struct CatalogPageInfo: Decodable {
    var nextCursor: String?
    var hasNext: Bool?

    init(from decoder: Decoder) throws {
        let c = try LooseContainer(decoder)
        nextCursor = c.string("nextCursor", "cursor", "next")
        hasNext = c.value(Bool.self, "hasNext", "hasMore")
    }
}

/// 배열 안에서 못 읽는 항목은 nil 로 (목록이 통째로 깨지지 않게)
struct LossyItem<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

/// POST /furniture/from-catalog — 카탈로그 가구를 내 가구로 (이름을 바꿀 때만 name)
struct FromCatalogRequest: Codable {
    var catalogId: String
    var name: String? = nil
}

// MARK: - 사진으로 가구 만들기 (온라인 가구 · SAM 3D, 11.20)

/// 생성 작업 상태 (GET /furniture/sam3d-jobs/{id}). 생성 API 는 백엔드가 SAM 3D 서버에 잇는 중이라 필드 이름을 넉넉히 받는다
struct Sam3DJob: Decodable {
    var jobId: String
    var status: String                 // QUEUED | RUNNING | COMPLETED | FAILED
    var progress: Double?              // 0–100
    var studioJobId: String?           // 저장(sam3d-imports)에 넘길 작업 번호. 따로 안 오면 jobId
    var modelUri: String?
    var message: String?

    var importId: String { studioJobId ?? jobId }
    var isDone: Bool { ["COMPLETED", "SUCCEEDED", "SUCCESS", "DONE", "READY"].contains(status.uppercased()) }
    var isFailed: Bool { ["FAILED", "ERROR", "CANCELED", "CANCELLED"].contains(status.uppercased()) }
    var percent: Int? { progress.map { Int($0.rounded()) } }

    init(jobId: String, status: String, progress: Double? = nil, studioJobId: String? = nil,
         modelUri: String? = nil, message: String? = nil) {
        self.jobId = jobId; self.status = status; self.progress = progress
        self.studioJobId = studioJobId; self.modelUri = modelUri; self.message = message
    }

    init(from decoder: Decoder) throws {
        let c = try LooseContainer(decoder)
        guard let id = c.id("jobId", "studioJobId", "id") else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "작업 번호가 없습니다"))
        }
        jobId = id
        status = c.string("status", "state") ?? "QUEUED"
        progress = c.value(Double.self, "progress", "percent")
        studioJobId = c.id("studioJobId")
        modelUri = c.string("modelUri", "modelUrl", "glbUri", "glbUrl", "resultUri")
        message = c.string("errorMessage", "message", "error")
    }
}

/// POST /furniture/sam3d-jobs 본문 (백엔드 11.21): 칠한 가구만 남긴 RGBA PNG(data:image/png;base64,…) · 이름 · 실제 크기(m).
/// 흰색(칠한 곳) = 원본 색, 검정 = 투명. 마스크 · 상자(boundingBox)는 보내지 않는다 → 202 {studioJobId}
struct Sam3DJobRequest: Codable {
    var name: String
    var image: String
    var dimensions: Dimensions
}

/// POST /furniture/sam3d-imports — 완성된 모델과 치수를 내 가구로 저장 (백엔드 구현 완료, 11.20)
struct Sam3DImportRequest: Codable { var studioJobId: String; var name: String; var category: String }

/// 사진으로 만드는 중인 가구. 앱을 닫았다 열어도 이어서 저장할 수 있게 기기에 적어 둔다
struct Sam3DPending: Codable, Identifiable, Hashable {
    var id: String { jobId }
    var jobId: String
    var name: String
    var category: String
    var dims: Dimensions
    var thumbnail: Data?               // 고른 사진의 가구 부분 (작게)
    var createdAt: Date
    /// 저장 요청의 Idempotency-Key. 저장을 다시 눌러도 서버가 한 번만 저장하게 같은 키를 쓴다 (대문자 종류로 다시 보낼 때는 둘째 키)
    var saveKey = UUID().uuidString.lowercased()
    var saveKeyUpper = UUID().uuidString.lowercased()
}

enum Sam3DPendingStore {
    /// 서버 · 데모와 계정마다 따로
    private static var key: String {
        "sam3dPending.\(AppConfig.shared.useMockData ? "demo" : "server").\(AppConfig.shared.userId ?? "-")"
    }
    static func all() -> [Sam3DPending] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([Sam3DPending].self, from: data)) ?? []
    }
    static func add(_ p: Sam3DPending) { write([p] + all().filter { $0.jobId != p.jobId }) }
    static func remove(_ jobId: String) { write(all().filter { $0.jobId != jobId }) }
    private static func write(_ list: [Sam3DPending]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(list), forKey: key)
    }
}

// MARK: - 배치

struct CollisionInfo: Codable, Hashable {
    var with: String                   // wallId | objectId | doorId | windowId | "bounds"
    var type: String                   // wall | object | door | window | bounds | furniture
    var overlap: Double                // m
}

struct Placement: Codable, Identifiable, Hashable {
    var id: String { furnitureId }
    @FlexibleID var furnitureId: String
    var position: Vec3
    var rotation: Rotation
    var isPlaceable: Bool?
    var collisions: [CollisionInfo]?
    /// 이 가구를 받친 가구 id (책상 위 스탠드 → 책상). 바닥 · 띄워 둔 가구는 없음 — 키도 쓰지 않는다 (AI 팀 요청 9, 12.03).
    /// 숫자 id 로 와도 받는다
    @FlexibleOptionalID var supportedBy: String? = nil
}

struct PlacementsRequest: Codable { var placements: [Placement] }
struct PlacementsResponse: Codable {
    @FlexibleOptionalID var placementSetId: String? = nil
    var savedAt: String?
    var placements: [Placement]?
}

// MARK: - 로그인 · 중개사

/// 로그인 응답. 명세의 TokenPair {accessToken, refreshToken, expiresIn, user{userId, email, displayName, roles}} 와
/// 예전 데모 형태 {userId, name, email, accessToken} 를 모두 받는다
struct AuthResponse: Codable {
    @FlexibleID var userId: String
    var name: String?
    var email: String?
    var accessToken: String?
    var refreshToken: String? = nil
    var roles: [String]? = nil
}

extension AuthResponse {
    init(from decoder: Decoder) throws {
        let c = try LooseContainer(decoder)
        accessToken = c.string("accessToken", "token", "jwt")
        refreshToken = c.string("refreshToken")
        if let u = c.value(AuthUser.self, "user") {
            _userId = FlexibleID(wrappedValue: u.userId)
            name = u.name
            email = u.email
            roles = u.roles
            return
        }
        guard let id = c.id("userId", "id", "memberId") else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "로그인 응답에 userId 가 없습니다"))
        }
        _userId = FlexibleID(wrappedValue: id)
        name = c.string("name", "nickname", "displayName")
        email = c.string("email")
        roles = c.value([String].self, "roles")
    }
}

/// TokenPair.user / 가입 응답(User)
struct AuthUser: Decodable {
    let userId: String
    let name: String?
    let email: String?
    let roles: [String]?

    init(from decoder: Decoder) throws {
        let c = try LooseContainer(decoder)
        guard let id = c.id("userId", "id") else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "사용자 ID 가 없습니다"))
        }
        userId = id
        name = c.string("displayName", "name", "nickname")
        email = c.string("email")
        roles = c.value([String].self, "roles")
    }
}

struct SignupRequest: Codable {
    static let passwordLength = 8...128
    static let passwordLengthMessage = "비밀번호는 \(passwordLength.lowerBound)자 이상 \(passwordLength.upperBound)자 이하로 입력해 주세요"

    var email: String
    var password: String
    var displayName: String
}
struct LoginRequest: Codable { var email: String; var password: String }
struct RefreshRequest: Codable { var refreshToken: String }

/// GET/POST /users/me/agent-profile
struct AgentProfile: Codable, Equatable {
    var status: String?                // PENDING | APPROVED | REJECTED
    var name: String?
    var licenseNumber: String?
    var officeName: String?
    var documentName: String?
    var documentUri: String?
    var requestedAt: String?
    var verifiedAt: String?
    var rejectReason: String?

    var isApproved: Bool { ["APPROVED", "VERIFIED"].contains(status ?? "") }
    var isPending: Bool { ["PENDING", "REQUESTED"].contains(status ?? "") }
    var isRejected: Bool { status == "REJECTED" }
}

// MARK: - 채팅

/// 채팅방에 붙는 매물 요약
struct ChatListing: Codable, Hashable {
    @FlexibleOptionalID var listingId: String? = nil
    var price: Price? = nil
    var dealType: String? = nil
    var location: String? = nil
    var roomType: String? = nil
    var floor: Int? = nil
    var thumbnailUri: String? = nil
}

struct ChatRoomSummary: Codable, Identifiable {
    var id: String { chatId }
    @FlexibleID var chatId: String
    var listing: ChatListing?
    var counterpartName: String?
    var lastMessage: String?
    var lastMessageAt: String?
    var unreadCount: Int?
}

struct ChatMessage: Codable, Identifiable, Equatable {
    var id: String { messageId }
    @FlexibleID var messageId: String
    @FlexibleOptionalID var senderId: String? = nil
    var senderName: String? = nil
    var message: String
    var sentAt: String? = nil
}

extension ChatMessage {
    /// 클래스 다이어그램(ChatMessage.content, createdAt) 필드명도 받는다
    init(from decoder: Decoder) throws {
        let c = try LooseContainer(decoder)
        _messageId = FlexibleID(wrappedValue: c.id("messageId", "id") ?? UUID().uuidString)
        _senderId = FlexibleOptionalID(wrappedValue: c.id("senderId", "userId", "writerId"))
        senderName = c.string("senderName", "sender", "writerName")
        message = c.string("message", "content", "text") ?? ""
        sentAt = c.string("sentAt", "createdAt", "timestamp")
    }
}

struct ChatRoomDetail: Codable {
    @FlexibleID var chatId: String
    var listing: ChatListing?
    var counterpartName: String?
    var officeName: String?
    var messages: [ChatMessage]?
    /// 매물이 내려가 더 이상 보낼 수 없는 채팅 (서버가 알려 줌)
    var readOnly: Bool? = nil
}

struct OpenChatRequest: Codable { var listingId: String }
struct OpenChatResponse: Codable { @FlexibleID var chatId: String }

extension OpenChatResponse {
    init(from decoder: Decoder) throws {
        let c = try LooseContainer(decoder)
        guard let id = c.id("chatId", "chatRoomId", "roomId", "id") else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "응답에 chatId 가 없습니다"))
        }
        _chatId = FlexibleID(wrappedValue: id)
    }
}

struct SendMessageRequest: Codable { var message: String }
struct ReportRequest: Codable { var reason: String; var detail: String? }

// MARK: - 너그러운 디코딩 도우미

/// 여러 후보 키 중 처음 성공하는 값을 읽는다. 숫자가 문자열로 와도("3") 받는다.
struct LooseContainer {
    let c: KeyedDecodingContainer<AnyCodingKey>
    init(_ decoder: Decoder) throws { c = try decoder.container(keyedBy: AnyCodingKey.self) }

    private func keys(_ names: [String]) -> [AnyCodingKey] {
        names.compactMap { AnyCodingKey(stringValue: $0) }.filter { c.contains($0) }
    }

    func value<T: Decodable>(_ type: T.Type, _ names: String...) -> T? {
        for k in keys(names) {
            if let v = try? c.decode(T.self, forKey: k) { return v }
        }
        return nil
    }

    func string(_ names: String...) -> String? {
        for k in keys(names) {
            if let s = try? c.decode(String.self, forKey: k) { return s }
            if let i = try? c.decode(Int64.self, forKey: k) { return String(i) }
            if let d = try? c.decode(Double.self, forKey: k) { return String(d) }
        }
        return nil
    }

    func id(_ names: String...) -> String? {
        for k in keys(names) {
            if let v = try? c.decode(FlexibleOptionalID.self, forKey: k), let s = v.wrappedValue { return s }
        }
        return nil
    }

    func int(_ names: String...) -> Int? {
        for k in keys(names) {
            if let i = try? c.decode(Int.self, forKey: k) { return i }
            if let d = try? c.decode(Double.self, forKey: k), let i = Int(exactly: d.rounded()) { return i }
            if let s = try? c.decode(String.self, forKey: k),
               let d = Double(s.trimmingCharacters(in: .whitespaces)), let i = Int(exactly: d.rounded()) { return i }
        }
        return nil
    }

    func double(_ names: String...) -> Double? {
        for k in keys(names) {
            if let d = try? c.decode(Double.self, forKey: k) { return d }
            if let s = try? c.decode(String.self, forKey: k), let d = Double(s.trimmingCharacters(in: .whitespaces)) { return d }
        }
        return nil
    }
}
