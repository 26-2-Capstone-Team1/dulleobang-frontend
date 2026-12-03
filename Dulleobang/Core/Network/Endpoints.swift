import Foundation

// 엔드포인트를 한곳에 모은다. 백엔드와 경로/응답 형태가 다르면 여기만 고친다.
// 백엔드에 아직 없는 API(404/405/501)는 호출하는 쪽에서 로컬 동작으로 대신한다 (isMissingEndpoint).

/// 지도 화면에 보이는 영역
struct GeoBounds: Hashable {
    var minLat: Double, maxLat: Double, minLng: Double, maxLng: Double
    func contains(lat: Double, lng: Double) -> Bool {
        lat >= minLat && lat <= maxLat && lng >= minLng && lng <= maxLng
    }
    /// 다른 범위를 통째로 품는가
    func contains(_ other: GeoBounds) -> Bool {
        other.minLat >= minLat && other.maxLat <= maxLat && other.minLng >= minLng && other.maxLng <= maxLng
    }
}

/// 매물 검색 조건. 서버에 쿼리로 보내고, 서버가 무시해도 결과를 한 번 더 걸러서(matches) 화면이 조건과 맞게 한다.
struct ListingQuery: Hashable {
    var text: String? = nil                // 검색창 입력 (지역명)
    var dealType: String? = nil            // MONTHLY | JEONSE
    var roomType: String? = nil            // ONE_ROOM | TWO_ROOM | THREE_ROOM | OFFICETEL
    var maxDeposit: Int? = nil             // 만원
    var maxMonthly: Int? = nil             // 만원
    var spaceOnly = false                  // 3D 공간이 준비된 매물만 (서버에 보내지 않고 받은 목록에서 거른다)
    var bounds: GeoBounds? = nil

    var isFiltered: Bool { dealType != nil || roomType != nil || maxDeposit != nil || maxMonthly != nil || spaceOnly }
    /// 필터 시트에서만 거는 가격 조건이 있는가 (필터 버튼 강조용 · 빠른 칩은 따로 보인다)
    var hasPriceLimit: Bool { maxDeposit != nil || maxMonthly != nil }

    var items: [URLQueryItem] {
        var q: [URLQueryItem] = []
        // 서버는 검색어를 300자까지 받는다
        if let t = text?.trimmed, !t.isEmpty { q.append(.init(name: "location", value: String(t.prefix(300)))) }
        if let dealType { q.append(.init(name: "dealType", value: dealType)) }
        if let roomType { q.append(.init(name: "roomType", value: roomType)) }
        if let maxDeposit { q.append(.init(name: "maxDeposit", value: String(maxDeposit))) }
        if let maxMonthly { q.append(.init(name: "maxPrice", value: String(maxMonthly))) }
        if let b = bounds {
            q.append(contentsOf: [
                .init(name: "minLat", value: String(format: "%.6f", b.minLat)), .init(name: "maxLat", value: String(format: "%.6f", b.maxLat)),
                .init(name: "minLng", value: String(format: "%.6f", b.minLng)), .init(name: "maxLng", value: String(format: "%.6f", b.maxLng)),
            ])
        }
        return q
    }

    /// 검색어에서 "원룸", "전세" 같은 단어를 조건으로 옮기고 나머지를 지역명으로 쓴다
    static func parse(_ input: String) -> ListingQuery {
        var q = ListingQuery()
        var words: [String] = []
        for w in input.split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init) {
            if let rt = Fmt.roomTypes.first(where: { $0.label == w || ($0.key == "THREE_ROOM" && w == "쓰리룸") }) {
                q.roomType = rt.key
            } else if w == "월세" { q.dealType = "MONTHLY" }
            else if w == "전세" { q.dealType = "JEONSE" }
            else { words.append(w) }
        }
        q.text = words.isEmpty ? nil : words.joined(separator: " ")
        return q
    }

    func matches(_ l: Listing) -> Bool {
        if let t = text?.trimmed, !t.isEmpty {
            let hay = l.location.replacingOccurrences(of: " ", with: "")
            let tokens = t.split(separator: " ").map(String.init)
            if !tokens.allSatisfy({ hay.contains($0) }) { return false }
        }
        if spaceOnly && !l.isSpaceReady { return false }
        if let dealType, Fmt.dealKey(l) != dealType { return false }
        if let roomType, l.roomType != roomType, Fmt.roomType(l.roomType) != Fmt.roomType(roomType) { return false }
        if let maxDeposit, l.price.deposit > maxDeposit { return false }
        if let maxMonthly, !Fmt.isJeonse(l), l.price.monthly > maxMonthly { return false }
        return true
    }
}

/// 로그인: 이메일 · 비밀번호, 카카오 · 구글(SDK 토큰을 서버가 검증), 토큰 갱신
enum AuthAPI {
    /// 가입만 하고 토큰은 주지 않는다 (명세) → 이어서 login
    static func signup(email: String, password: String, displayName: String) async throws {
        let _: Empty = try await APIClient.shared.post("auth/signup",
                                                       SignupRequest(email: email, password: password, displayName: displayName))
    }

    static func login(email: String, password: String) async throws -> AuthResponse {
        try await APIClient.shared.post("auth/login", LoginRequest(email: email, password: password))
    }

    /// 카카오는 accessToken, 구글은 idToken 을 서버에 넘긴다
    static func oauth(_ provider: LoginProvider, token: String) async throws -> AuthResponse {
        let body = provider == .kakao ? ["accessToken": token] : ["idToken": token]
        return try await APIClient.shared.post("auth/oauth/\(provider.rawValue)", body)
    }

    static func refresh(_ refreshToken: String) async throws -> AuthResponse {
        try await APIClient.shared.post("auth/refresh", RefreshRequest(refreshToken: refreshToken))
    }

    static func logout(refreshToken: String?) async throws {
        if let refreshToken {
            let _: Empty = try await APIClient.shared.post("auth/logout", RefreshRequest(refreshToken: refreshToken))
        } else {
            let _: Empty = try await APIClient.shared.post("auth/logout")
        }
    }
}

enum UserAPI {
    /// 회원 탈퇴. 백엔드가 만드는 중이라 경로 · 방식은 확정되면 여기만 맞춘다 (지금은 DELETE /users/me 로 가정)
    static func deleteAccount() async throws {
        let _: Empty = try await APIClient.shared.delete("users/me")
    }

    /// 중개사 인증 상태. 신청한 적 없으면 nil (404)
    static func agentProfile() async throws -> AgentProfile? {
        do {
            let p: AgentProfile = try await APIClient.shared.get("users/me/agent-profile")
            return p.status == nil && p.name == nil ? nil : p
        } catch let e as APIError where e.status == 404 {
            return nil
        }
    }

    /// 중개사 인증 신청 (multipart: name, licenseNumber, officeName, document)
    static func applyAgent(name: String, licenseNumber: String, officeName: String,
                           document: Data, documentName: String) async throws -> AgentProfile {
        try await APIClient.shared.uploadMultipart("users/me/agent-profile", parts: [
            .field(name: "name", value: name),
            .field(name: "licenseNumber", value: licenseNumber),
            .field(name: "officeName", value: officeName),
            .field(name: "documentName", value: documentName),
            .file(name: "document", filename: documentName, mimeType: "image/jpeg", data: document),
        ])
    }

    static func myListings() async throws -> [Listing] { try await APIClient.shared.getList("users/me/listings") }
    static func scraps() async throws -> [Listing] { try await APIClient.shared.getList("users/me/scraps") }
}

enum ListingAPI {
    static func list(_ query: ListingQuery = ListingQuery()) async throws -> [Listing] {
        let all: [Listing] = try await APIClient.shared.getList("listings", query: query.items)
        return all.filter { query.matches($0) }
    }

    static func get(_ id: String) async throws -> Listing { try await APIClient.shared.get("listings/\(id)") }

    static func create(_ req: CreateListingRequest) async throws -> CreateListingResponse {
        try await APIClient.shared.post("listings", req)
    }

    /// 상세 사진 (multipart "images", 선택한 순서대로)
    static func uploadImages(_ id: String, images: [(filename: String, data: Data)],
                             progress: (@Sendable (Double) -> Void)? = nil) async throws {
        let parts = images.map { MultipartPart.file(name: "images", filename: $0.filename, mimeType: "image/jpeg", data: $0.data) }
        let _: Empty = try await APIClient.shared.uploadMultipart("listings/\(id)/images", parts: parts, progress: progress)
    }

    /// capture.zip 을 body 로 스트리밍 (multipart 아님)
    static func uploadCapture(_ id: String, zip: URL, progress: (@Sendable (Double) -> Void)? = nil) async throws -> Accepted {
        try await APIClient.shared.upload("listings/\(id)/captures", file: zip, progress: progress)
    }

    static func setScrap(_ id: String, on: Bool) async throws {
        if on {
            let _: Empty = try await APIClient.shared.post("listings/\(id)/scrap")
        } else {
            let _: Empty = try await APIClient.shared.delete("listings/\(id)/scrap")
        }
    }

    static func report(_ id: String, reason: String, detail: String?) async throws {
        let _: Empty = try await APIClient.shared.post("listings/\(id)/reports", ReportRequest(reason: reason, detail: detail))
    }

    static func space(_ id: String) async throws -> SpaceResponse { try await APIClient.shared.get("listings/\(id)/space") }

    static func objects(_ id: String) async throws -> [SceneObject] { try await APIClient.shared.getList("listings/\(id)/objects") }

    /// 가구 구분 (매물을 올린 사람만). 미분류는 "UNKNOWN" 으로 보낸다.
    /// objectsVersion: 화면을 열 때 본 구분 버전 → If-Match. 그 사이 바뀌었으면 서버가 412
    static func patchObjects(_ id: String, _ items: [ObjectOwnershipPatch.Item], objectsVersion: Int? = nil) async throws {
        let _: Empty = try await APIClient.shared.patch("listings/\(id)/objects", ObjectOwnershipPatch(objects: items),
                                                        ifMatch: objectsVersion.map { "\"\($0)\"" })
    }

    /// 가구 빼 보기: 개인 가구 중 고른 것을 뺀 "나만 보는" 입주 상태를 만든다 (202 → 작업 폴링)
    static func createRoomState(_ id: String, removed: [String],
                                spaceVersion: Int? = nil, objectsVersion: Int? = nil) async throws -> Accepted {
        try await APIClient.shared.post("listings/\(id)/room-states",
                                        RoomStateRequest(sourceSpaceVersion: spaceVersion, sourceObjectsVersion: objectsVersion,
                                                         removedObjectIds: removed))
    }

    /// 이 매물에서 내가 만든 입주 상태 (다른 사람 것은 서버가 주지 않는다)
    static func myRoomStates(_ id: String) async throws -> [RoomState] {
        try await APIClient.shared.getList("listings/\(id)/room-states")
    }

    /// overwrite: 다른 기기에서 먼저 저장해 412 가 났을 때 사용자가 "덮어쓰기"를 고른 경우 (지금 버전을 받아 If-Match 로 저장)
    static func savePlacements(_ id: String, _ placements: [Placement], overwrite: Bool = false) async throws -> PlacementsResponse {
        let path = "listings/\(id)/placements"
        if overwrite { await APIClient.shared.refreshETag(path) }
        return try await APIClient.shared.put(path, PlacementsRequest(placements: placements))
    }

    static func placements(_ id: String) async throws -> [Placement] { try await APIClient.shared.getList("listings/\(id)/placements") }
}

enum RoomStateAPI {
    /// 만든 사람만 받을 수 있다 (다른 사람 것은 404)
    static func get(_ roomStateId: String) async throws -> RoomState { try await APIClient.shared.get("room-states/\(roomStateId)") }

    static func delete(_ roomStateId: String) async throws {
        let _: Empty = try await APIClient.shared.delete("room-states/\(roomStateId)")
    }

    /// 이 매물에서 내가 만든 입주 상태 중 가장 최근 완성본. 공간을 다시 촬영했으면 예전 공간으로 만든 것은 건너뛴다.
    /// 없거나 목록을 못 받으면 nil (입주 예상 버튼 대신 "가구 빼 보기"를 보여 준다)
    static func latestReady(listingId: String, spaceVersion: Int?) async -> RoomState? {
        guard let list = try? await ListingAPI.myRoomStates(listingId) else { return nil }
        return pickLatestReady(list, spaceVersion: spaceVersion)
    }

    /// 완성본 중 가장 최근 것. 지금 공간 버전과 다른 버전으로 만든 것(다시 촬영 전)은 건너뛴다
    static func pickLatestReady(_ list: [RoomState], spaceVersion: Int?) -> RoomState? {
        newestFirst(list).first { rs in
            guard rs.isReady, rs.roomStateId != nil else { return false }
            guard let made = rs.sourceSpaceVersion, let current = spaceVersion else { return true }
            return made == current
        }
    }

    /// 서버 순서를 믿지 않고 createdAt 최신순으로 (같거나 없으면 받은 순서 유지)
    static func newestFirst(_ list: [RoomState]) -> [RoomState] {
        // 타입을 나눠 적는다 (한 줄 체인은 컴파일러가 타입 추론을 제때 못 끝낸다)
        var keyed: [(index: Int, date: Date, state: RoomState)] = []
        for (index, state) in list.enumerated() {
            let date: Date = Fmt.parseDate(state.createdAt) ?? Date.distantPast
            keyed.append((index: index, date: date, state: state))
        }
        keyed.sort { (a, b) -> Bool in
            if a.date != b.date { return a.date > b.date }
            return a.index < b.index
        }
        return keyed.map { $0.state }
    }
}

enum FurnitureAPI {
    static func mine() async throws -> [Furniture] { try await APIClient.shared.getList("users/me/furniture") }
    static func get(_ id: String) async throws -> Furniture { try await APIClient.shared.get("furniture/\(id)") }
    /// measured = 줄자로 잰 크기 (m, 선택) → measuredDimensions
    static func create(name: String, category: String, measured: Dimensions? = nil) async throws -> CreateFurnitureResponse {
        try await APIClient.shared.post("furniture", CreateFurnitureRequest(name: name, category: category, measuredDimensions: measured))
    }
    static func uploadCapture(_ id: String, zip: URL, progress: (@Sendable (Double) -> Void)? = nil) async throws -> Accepted {
        try await APIClient.shared.upload("furniture/\(id)/captures", file: zip, progress: progress)
    }
    /// 내가 촬영한 방의 가구를 내 가구로 가져온다 (가구 구분에서 개인 가구로 정하고 저장할 때, 11.20).
    /// 서버는 그 가구의 GLB(objects[].modelUri, 없으면 치수 상자)와 치수를 내 가구로 복사하고, 같은 가구는 한 번만 만든다.
    /// 경로와 본문은 앱이 먼저 정했고, 백엔드가 12.03 에 이 형식 그대로 추가하기로 했다 (본인 매물의 개인 가구만, 같은 가구는 다시 보내도 한 번만).
    /// 서버에 아직 없으면(404) 부르는 쪽이 넘어간다
    static func importFromSpace(listingId: String, objects: [SceneObject], names: [String: String]) async throws {
        let items = objects.map {
            ObjectImportRequest.Item(objectId: $0.objectId, name: names[$0.objectId] ?? Fmt.objectLabel($0.category),
                                     category: $0.furnitureCategory)
        }
        let _: Empty = try await APIClient.shared.post("furniture/object-imports",
                                                       ObjectImportRequest(listingId: listingId, objects: items))
    }

    /// 내 가구 지우기 (DELETE /furniture/{id}). 서버가 버전(If-Match)을 요구하면 지금 버전을 먼저 받아 붙인다
    static func delete(_ id: String) async throws {
        await APIClient.shared.refreshETag("furniture/\(id)")
        let _: Empty = try await APIClient.shared.delete("furniture/\(id)")
    }

    /// 이케아 카탈로그 가구를 내 가구로 (POST /furniture/from-catalog → 201 Furniture, 바로 READY · 촬영 · 작업 폴링 없음).
    /// key = Idempotency-Key: 같은 누름이 네트워크 재시도로 다시 가도 서버가 한 번만 만든다.
    /// 만들기는 됐는데 응답 모양만 다르면 nil (목록을 다시 받으면 보인다)
    @discardableResult
    static func fromCatalog(_ catalogId: String, name: String? = nil,
                            key: String = UUID().uuidString.lowercased()) async throws -> Furniture? {
        do {
            let f: Furniture = try await APIClient.shared.post("furniture/from-catalog",
                                                               FromCatalogRequest(catalogId: catalogId, name: name),
                                                               idempotencyKey: key)
            return f
        } catch is DecodingError {
            return nil
        }
    }
}

/// 이케아 카탈로그 (11.20): 서버가 미리 가져온 가구(GLB · 충돌 메시 · 사진 · 치수)에서 골라 내 가구로 넣는다
enum CatalogAPI {
    static let pageLimit = 50                   // 명세 목록 최대

    /// 목록 한 쪽 (GET /catalog/furniture?category=&q=&cursor=&limit=)
    static func list(category: String? = nil, q: String? = nil, cursor: String? = nil,
                     limit: Int = pageLimit) async throws -> CatalogPage {
        var query = [URLQueryItem(name: "limit", value: String(limit))]
        if let category, !category.isEmpty { query.append(.init(name: "category", value: category)) }
        if let q = q?.trimmed, !q.isEmpty { query.append(.init(name: "q", value: String(q.prefix(100)))) }
        if let cursor { query.append(.init(name: "cursor", value: cursor)) }
        return try await APIClient.shared.get("catalog/furniture", query: query)
    }

    /// 목록 전체 (커서를 따라 최대 maxPages 쪽). 종류 칩 · 검색은 화면이 받은 목록에서 거른다
    /// → 서버 종류 값이 대문자 열거든 소문자든, 서버 검색이 무엇을 보든 같은 결과
    static func all(maxPages: Int = 20) async throws -> [CatalogItem] {
        var out: [CatalogItem] = []
        var seen = Set<String>()
        var cursor: String? = nil
        for _ in 0..<maxPages {
            let page = try await list(cursor: cursor)
            for item in page.items where seen.insert(item.catalogId).inserted { out.append(item) }
            guard let next = page.nextCursor, next != cursor, !page.items.isEmpty else { break }
            cursor = next
        }
        return out
    }

    /// 항목 하나 + 3D 모델 (GET /catalog/furniture/{catalogId})
    static func item(_ catalogId: String) async throws -> CatalogItem {
        try await APIClient.shared.get("catalog/furniture/\(catalogId)")
    }
}

/// 파일 주소 (명세: GET /assets/{fileId}/download → 15분짜리 주소). 응답의 AssetRef 에 url 이 없을 때만 쓴다
enum AssetAPI {
    static func downloadURL(fileId: String) async throws -> String {
        let r: AssetDownload = try await APIClient.shared.get("assets/\(fileId)/download")
        return r.url
    }
}

/// 사진 한 장으로 가구 3D 만들기 (온라인 가구 · SAM 3D)
///  - 생성 POST /furniture/sam3d-jobs {name, image(칠한 가구만 남긴 RGBA PNG data URL), dimensions} → 202 {studioJobId} (백엔드 11.21)
///  - 저장 POST /furniture/sam3d-imports {studioJobId, name, category} (백엔드 11.20)
///  - 상태 GET /furniture/sam3d-jobs/{studioJobId} (백엔드 mobile-openapi.json 에 있음, 11.25. 응답이 없으면 '저장해 보기')
enum Sam3DAPI {
    /// 3D 만들기 시작 (백엔드 11.21): POST /furniture/sam3d-jobs, JSON {name, image, dimensions} + Idempotency-Key → 202 {studioJobId}.
    /// cutout = 칠한 가구만 남긴 RGBA PNG (BrushMask.cutoutPNG), dims = 미터. 종류는 저장(sam3d-imports) 때 보낸다
    static func start(cutout: Data, dims: Dimensions, name: String,
                      key: String = UUID().uuidString.lowercased()) async throws -> Sam3DJob {
        try await APIClient.shared.post("furniture/sam3d-jobs",
                                        Sam3DJobRequest(name: name, image: "data:image/png;base64," + cutout.base64EncodedString(),
                                                        dimensions: dims),
                                        idempotencyKey: key)
    }

    static func status(_ jobId: String) async throws -> Sam3DJob {
        try await APIClient.shared.get("furniture/sam3d-jobs/\(jobId)")
    }

    /// 완성된 모델을 내 가구로 저장. 종류는 앱 값(소문자)으로 보내고, 서버가 400 으로 거절하면 대문자 열거(BED …)로 한 번 더 보낸다
    static func save(studioJobId: String, name: String, category: String, key: String, upperKey: String) async throws {
        do {
            let _: Empty = try await APIClient.shared.post(
                "furniture/sam3d-imports", Sam3DImportRequest(studioJobId: studioJobId, name: name, category: category),
                idempotencyKey: key)
        } catch let e as APIError where e.status == 400 && category != category.uppercased() {
            let _: Empty = try await APIClient.shared.post(
                "furniture/sam3d-imports", Sam3DImportRequest(studioJobId: studioJobId, name: name, category: category.uppercased()),
                idempotencyKey: upperKey)
        }
    }

    /// 생성 API 가 아직 서버에 없다 (404 · 405 · 501)
    static func isNotConnected(_ error: Error) -> Bool {
        guard let e = error as? APIError else { return false }
        return [404, 405, 501].contains(e.status)
    }
}

enum ChatAPI {
    static func rooms() async throws -> [ChatRoomSummary] { try await APIClient.shared.getList("chat") }
    static func room(_ chatId: String) async throws -> ChatRoomDetail { try await APIClient.shared.get("chat/\(chatId)") }
    static func send(_ chatId: String, message: String) async throws {
        let _: Empty = try await APIClient.shared.post("chat/\(chatId)", SendMessageRequest(message: message))
    }
    /// 매물 상세의 "채팅하기": 이미 방이 있으면 서버가 기존 chatId 를 돌려준다
    static func open(listingId: String) async throws -> String {
        let r: OpenChatResponse = try await APIClient.shared.post("chat", OpenChatRequest(listingId: listingId))
        return r.chatId
    }
}

enum JobAPI {
    static func get(_ jobId: String) async throws -> AIJob { try await APIClient.shared.get("ai-jobs/\(jobId)") }

    /// 작업 취소. POST /api/ai-jobs/{id}/cancel (11.20 에는 /api/v1/…, 백엔드가 11.25 에 공개 API 를 /api 로 모으며 바뀜). 대기열에 머문 작업을 정리해
    /// 같은 대상을 다시 올리거나(409 ACTIVE_JOB_EXISTS) 사용자당 동시 작업 3개 자리를 비운다
    static func cancel(_ jobId: String) async throws {
        let _: Empty = try await APIClient.shared.post("ai-jobs/\(jobId)/cancel")
    }

    /// COMPLETED / FAILED 까지 폴링. 백엔드가 push 를 붙이면 이 함수만 교체하면 된다.
    static func wait(_ jobId: String, every seconds: Double = 3,
                     onUpdate: (@MainActor (AIJob) -> Void)? = nil) async throws -> AIJob {
        while !Task.isCancelled {
            let job = try await get(jobId)
            if let onUpdate { await onUpdate(job) }
            if job.isDone || job.isFailed { return job }
            try await Task.sleep(for: .seconds(seconds))
        }
        throw CancellationError()
    }
}
