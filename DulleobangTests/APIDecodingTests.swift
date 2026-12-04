import UIKit
import XCTest
@testable import Dulleobang

/// 백엔드 응답 형태가 조금 달라도(숫자 ID · 봉투 · Spring Page · StayView 필드명) 디코딩되는지
final class APIDecodingTests: XCTestCase {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    func testNumericIdsDecodeAsStrings() throws {
        let l = try decode(Listing.self, #"""
        {"listingId": 12, "location": "서울 동작구 상도동", "price": {"deposit": 500, "monthly": 31},
         "space3DInfo": {"status": "COMPLETED", "jobId": 7, "latestRoomStateId": 3},
         "agent": {"userId": 5, "name": "차유현"}}
        """#)
        XCTAssertEqual(l.listingId, "12")
        XCTAssertEqual(l.space3DInfo?.jobId, "7")          // 예전 서버의 latestRoomStateId 는 무시한다 (입주 상태는 사용자별)
        XCTAssertEqual(l.agent?.userId, "5")
        XCTAssertTrue(l.isSpaceReady)
    }

    /// 실서버는 3D 를 만드는 동안 status 를 NONE 으로 두고 jobId(activeJobId)만 붙인다 → '3D 생성 중' (12.04)
    func testSpaceGeneratingFromServerShapes() throws {
        let making = try decode(Listing.self, #"{"listingId": "1", "space3DInfo": {"status": "NONE", "jobId": "9f0c"}}"#)
        XCTAssertTrue(making.isSpaceGenerating)
        XCTAssertFalse(making.isSpaceReady)
        let none = try decode(Listing.self, #"{"listingId": "2", "space3DInfo": {"status": "NONE", "jobId": null}}"#)
        XCTAssertFalse(none.isSpaceGenerating)
        let demo = try decode(Listing.self, #"{"listingId": "3", "space3DInfo": {"status": "RUNNING", "jobId": 4}}"#)
        XCTAssertTrue(demo.isSpaceGenerating, "데모 서버는 RUNNING 으로 준다")
        let remake = try decode(Listing.self, #"{"listingId": "4", "space3DInfo": {"status": "COMPLETED", "jobId": "9f0d"}}"#)
        XCTAssertTrue(remake.isSpaceReady, "다시 만드는 동안에도 예전 3D 는 볼 수 있다")
        XCTAssertFalse(remake.isSpaceGenerating)
        XCTAssertFalse(try decode(Listing.self, #"{"listingId": "5"}"#).isSpaceGenerating)
    }

    /// AI 메시 파이프라인 결과: 방 메시(meshUri) + 가구별 GLB(objects[].modelUri)
    func testSpaceWithRoomMeshAndFurnitureModels() throws {
        let s = try decode(SpaceResponse.self, #"""
        {"meshUri": "/files/s1/room.glb",
         "roomGeometry": {"floorHeight": -1.4, "ceilingHeight": 2.4, "walls": [],
                          "boundingBox": {"min": {"x": -2, "y": -1.4, "z": -3}, "max": {"x": 2, "y": 1.0, "z": 1}}},
         "objects": [{"objectId": "chair_2", "category": "chair", "position": {"x": 0.2, "y": -1.0, "z": -1.1},
                      "rotation": {"yaw": 90}, "dimensions": {"width": 0.45, "height": 0.77, "depth": 0.57},
                      "ownershipType": "PERSONAL", "modelUri": "/files/s1/chair_2.glb"},
                     {"objectId": "sink_1", "category": "sink", "position": {"x": 1, "y": -0.9, "z": 0.5},
                      "rotation": {"yaw": 0}, "dimensions": {"width": 1.2, "height": 0.9, "depth": 0.6}}]}
        """#)
        XCTAssertEqual(s.meshUri, "/files/s1/room.glb")
        XCTAssertNil(s.threeDgsUri)
        XCTAssertEqual(s.objects.first?.modelUri, "/files/s1/chair_2.glb")
        XCTAssertNil(s.objects.last?.modelUri)                      // 방 메시에 붙어 있는 가구는 모델 없이 온다
        XCTAssertTrue(Room(space: s).hasGeometry)

        // 예전 응답(3DGS)도 그대로 읽는다. 방 구조가 없으면 뷰어가 메시 크기에서 범위를 잡는다
        let old = try decode(SpaceResponse.self, #"{"3dgsUri": "/files/scene_current.ply", "objects": []}"#)
        XCTAssertNil(old.meshUri)
        XCTAssertEqual(old.threeDgsUri, "/files/scene_current.ply")
        XCTAssertFalse(Room(space: old).hasGeometry)

        XCTAssertTrue(SceneAsset.isMesh("https://cdn.example/s1/room.glb?X-Amz-Signature=abc"))
        XCTAssertTrue(SceneAsset.isMesh("/files/room.OBJ"))
        XCTAssertFalse(SceneAsset.isMesh("/files/scene_current.ply"))   // PLY 는 뷰어가 머리말로 정한다
        XCTAssertFalse(SceneAsset.isMesh("/files/scene.ksplat"))
    }

    /// 폰에서 여는 방 메시 순서 (AI 팀 11.20): 폰용 KTX2 판 → 48 MB 대체판 → 점구름. 폰용 판이 있으면 고해상도 meshUri 는 안 쓴다
    func testPhoneMeshOrderFallsBackToLighterFileThenPoints() throws {
        let s = try decode(SpaceResponse.self, #"""
        {"meshUri": "/files/s1/room_hires.glb", "meshMobileUri": "/files/s1/room_ktx2.glb",
         "meshFallbackUri": "/files/s1/room_mobile.glb", "pointsUri": "/files/s1/points.ply", "objects": []}
        """#)
        let c = s.phoneMeshCandidates
        XCTAssertEqual(c, ["/files/s1/room_ktx2.glb", "/files/s1/room_mobile.glb"])
        var pick = SpaceViewerModel.pickMesh(c, failed: [], hasPoints: true)
        XCTAssertEqual(pick.mesh, c[0])
        XCTAssertEqual(pick.next, c[1])
        pick = SpaceViewerModel.pickMesh(c, failed: [c[0]], hasPoints: true)      // KTX2 판에서 뷰어가 죽음 → 48 MB 판
        XCTAssertEqual(pick.mesh, c[1])
        XCTAssertNil(pick.next)
        pick = SpaceViewerModel.pickMesh(c, failed: Set(c), hasPoints: true)      // 그것도 죽음 → 점구름
        XCTAssertNil(pick.mesh)
        pick = SpaceViewerModel.pickMesh(c, failed: Set(c), hasPoints: false)     // 점구름이 없으면 마지막 판을 다시 열어 본다
        XCTAssertEqual(pick.mesh, c[1])

        // 폰용 판이 없으면 meshUri 가 첫째. 같은 주소 · 빈 문자열은 빼고 센다
        let old = try decode(SpaceResponse.self, #"{"meshUri": "/a.glb", "meshFallbackUri": "/a.glb", "objects": []}"#)
        XCTAssertEqual(old.phoneMeshCandidates, ["/a.glb"])
        let blank = try decode(SpaceResponse.self, #"{"meshUri": "/a.glb", "meshMobileUri": "", "meshFallbackUri": "/b.glb", "objects": []}"#)
        XCTAssertEqual(blank.phoneMeshCandidates, ["/a.glb", "/b.glb"])
        let none = try decode(SpaceResponse.self, #"{"pointsUri": "/p.ply", "objects": []}"#)
        XCTAssertEqual(none.phoneMeshCandidates, [])
    }

    /// 사진으로 가구 만들기 상태: 백엔드 연결 전이라 이름이 조금 달라도 읽는다
    func testSam3DJobDecodesLooseShapes() throws {
        let a = try decode(Sam3DJob.self, #"{"id": 42, "state": "running", "percent": 37.4}"#)
        XCTAssertEqual(a.jobId, "42")
        XCTAssertFalse(a.isDone)
        XCTAssertFalse(a.isFailed)
        XCTAssertEqual(a.percent, 37)
        let b = try decode(Sam3DJob.self, #"{"jobId": "j-1", "status": "COMPLETED", "studioJobId": "studio-9", "modelUrl": "https://x/y.glb"}"#)
        XCTAssertTrue(b.isDone)
        XCTAssertEqual(b.importId, "studio-9")                 // 저장에는 스튜디오 작업 번호를 넘긴다
        XCTAssertEqual(b.modelUri, "https://x/y.glb")
        let c = try decode(Sam3DJob.self, #"{"jobId": 7, "status": "FAILED", "errorMessage": "가구를 찾지 못했습니다"}"#)
        XCTAssertTrue(c.isFailed)
        XCTAssertEqual(c.importId, "7")
        XCTAssertEqual(c.message, "가구를 찾지 못했습니다")
        XCTAssertTrue(Furniture(furnitureId: "1", name: nil, category: "desk", status: "READY", modelUri: "m.glb",
                                dimensions: Dimensions(width: 1, height: 1, depth: 1), boundingBox: nil,
                                collisionMeshUri: nil, thumbnailUri: nil).isReady, "명세 v1 의 READY 도 완료")
    }

    /// 이케아 카탈로그: 명세 목록 형식 {items, page} · AssetRef 썸네일 · 상세의 model. 못 읽는 항목 하나는 건너뛴다
    func testCatalogPageAndItemDecode() throws {
        let json = #"""
        {"items": [
           {"catalogId": "ikea-10000001", "brand": "IKEA", "article": "100.000.01", "name": "TÅGET 암체어", "category": "CHAIR",
            "dimensions": {"width": 0.68, "height": 1.0, "depth": 0.82},
            "thumbnail": {"fileId": "f1", "contentType": "image/jpeg", "byteSize": 1234, "sha256": "ab", "format": "JPEG",
                          "url": "https://storage.example/f1.jpg?sig=1", "urlExpiresAt": "2026-11-20T12:15:00Z"},
            "sourceUrl": "https://www.example.com/p/taget"},
           {"brand": "IKEA", "name": "번호 없는 항목"}],
         "page": {"nextCursor": "c2", "hasNext": true}}
        """#
        let page = try decode(CatalogPage.self, json)
        XCTAssertEqual(page.items.count, 1, "번호 없는 항목은 건너뛴다")
        XCTAssertEqual(page.nextCursor, "c2")
        let chair = try XCTUnwrap(page.items.first)
        XCTAssertEqual(chair.kind, "chair")
        XCTAssertEqual(chair.thumbnailUri, "https://storage.example/f1.jpg?sig=1")
        XCTAssertEqual(chair.dimensions, Dimensions(width: 0.68, height: 1.0, depth: 0.82))
        XCTAssertNotNil(chair.sourceLink)
        XCTAssertEqual(CatalogText.size(try XCTUnwrap(chair.dimensions)), "68 × 82 × 100 cm")

        let last = try decode(CatalogPage.self, #"{"items": [], "page": {"nextCursor": "c3", "hasNext": false}}"#)
        XCTAssertNil(last.nextCursor, "hasNext 가 false 면 더 받지 않는다")
        XCTAssertEqual(try decode(CatalogPage.self, #"[{"catalogId": 5, "name": "선반"}]"#).items.first?.catalogId, "5")

        let detail = #"""
        {"catalogId": "ikea-2", "name": "HYLLA 선반장", "category": "SHELF",
         "model": {"modelAsset": {"fileId": "m1", "url": "https://storage.example/m1.glb"}, "collisionAsset": {"fileId": "c1"},
                   "dimensions": {"width": 0.77, "height": 1.47, "depth": 0.39}, "quality": {"score": 0.9}, "modelVersion": 1}}
        """#
        let item = try decode(CatalogItem.self, detail)
        XCTAssertEqual(item.kind, "storage")
        XCTAssertEqual(item.model?.modelUri, "https://storage.example/m1.glb")
        XCTAssertEqual(item.model?.collisionAsset?.uri, "asset:c1")
        XCTAssertEqual(item.dimensions?.height, 1.47, "목록 치수가 없으면 모델 치수")
    }

    /// 명세 형식 가구(model.modelAsset · AssetRef)도 앱 형식(modelUri)처럼 배치에 쓴다. 종류는 대소문자 상관없이 앱 종류로
    func testFurnitureDecodesSpecModelShape() throws {
        let spec = #"""
        {"furnitureId": 77, "name": "TÅGET 암체어", "category": "CHAIR", "status": "READY",
         "thumbnail": {"fileId": "p1", "url": "https://storage.example/p1.jpg"},
         "model": {"modelAsset": {"fileId": "m1", "contentType": "model/gltf-binary", "url": "https://storage.example/m1.glb"},
                   "collisionAsset": {"fileId": "c1", "url": "https://storage.example/c1.glb"},
                   "dimensions": {"width": 0.68, "height": 1.0, "depth": 0.82},
                   "boundingBox": {"min": {"x": -0.34, "y": 0, "z": -0.41}, "max": {"x": 0.34, "y": 1.0, "z": 0.41}},
                   "quality": "HIGH", "modelVersion": 1, "createdAt": "2026-11-20T00:00:00Z"}}
        """#
        let f = try decode(Furniture.self, spec)
        XCTAssertEqual(f.furnitureId, "77")
        XCTAssertEqual(f.modelUri, "https://storage.example/m1.glb")
        XCTAssertEqual(f.collisionMeshUri, "https://storage.example/c1.glb")
        XCTAssertEqual(f.thumbnailUri, "https://storage.example/p1.jpg")
        XCTAssertEqual(f.dimensions, Dimensions(width: 0.68, height: 1.0, depth: 0.82))
        XCTAssertNotNil(f.boundingBox)
        XCTAssertTrue(f.isReady, "READY + 모델 + 치수 → 바로 배치")
        let flat = String(decoding: try JSONEncoder().encode(f), as: UTF8.self)
        XCTAssertEqual(try decode(Furniture.self, flat), f, "데모 저장소에 평평한 앱 형식으로 써도 같다")

        let noURL = try decode(Furniture.self, #"""
        {"furnitureId": "f2", "status": "READY", "model": {"modelAsset": {"fileId": "m2"}, "dimensions": {"width": 1, "height": 1, "depth": 1}}}
        """#)
        XCTAssertEqual(noURL.modelUri, "asset:m2", "url 이 없으면 열 때 다운로드 주소를 받는다")
        let app = try decode(Furniture.self, #"""
        {"furnitureId": "f7", "category": "bed", "status": "COMPLETED", "modelUri": "https://x/f.glb", "dimensions": {"width": 1.1, "height": 0.45, "depth": 2.0}}
        """#)
        XCTAssertEqual(app.modelUri, "https://x/f.glb")
        XCTAssertTrue(app.isReady)

        XCTAssertEqual(Furniture.kind("WARDROBE"), "closet")
        XCTAssertEqual(Furniture.kind("SHELF"), "storage")
        XCTAssertEqual(Furniture.kind("STORAGE"), "storage")
        XCTAssertEqual(Furniture.kind("TABLE"), "desk")
        XCTAssertEqual(Furniture.kind("bed"), "bed")
        XCTAssertEqual(Furniture.kind("TV"), "other")
        XCTAssertEqual(Furniture.kind(nil), "other")
        XCTAssertEqual(FurnitureRegisterView.icon("CHAIR"), "chair")
    }

    /// 웹에서 가져오기: 붙여 넣은 글에서 링크 · 이케아 품번을 읽고, 카탈로그에서 카탈로그 번호 · 품번 · 상품 주소로 찾는다.
    /// 다른 쇼핑몰 링크는 못 찾으면 nil (→ 상품 사진으로 3D 만들기). 상품 이름 꼬리 떼기 · 종류 짐작
    func testWebLinkParsingAndMatching() throws {
        let shared = "TÅGET 타게트 암체어, 라이트베이지 https://www.ikea.com/kr/ko/p/taget-armchair-light-beige-s10000001/?utm_source=app"
        let url = try XCTUnwrap(WebFurnitureLink.firstURL(in: shared))
        XCTAssertEqual(url.host, "www.ikea.com")
        let combo = try XCTUnwrap(WebFurnitureLink.article(in: shared, url: url))
        XCTAssertEqual(combo, WebFurnitureLink.Article(digits: "10000001", combo: true))
        XCTAssertEqual(combo.catalogIds.first, "ikea-s10000001", "링크에 적힌 모양(s 붙음)을 먼저 물어본다")
        let plainURL = try XCTUnwrap(WebFurnitureLink.firstURL(in: "www.ikea.com/kr/ko/p/hylla-shelf-unit-white-20000002"))
        XCTAssertEqual(WebFurnitureLink.article(in: "", url: plainURL), WebFurnitureLink.Article(digits: "20000002", combo: false))
        XCTAssertEqual(WebFurnitureLink.article(in: "품번 300.000.03 서랍장", url: nil)?.digits, "30000003")
        XCTAssertNil(WebFurnitureLink.firstURL(in: "링크 없음"))

        let items = [
            CatalogItem(catalogId: "ikea-s10000001", brand: "IKEA", article: "s100.000.01", name: "TÅGET 암체어", category: "CHAIR"),
            CatalogItem(catalogId: "ikea-20000002", brand: "IKEA", article: "200.000.02", name: "HYLLA 선반장", category: "SHELF"),
            CatalogItem(catalogId: "shop-7", brand: "다른가구", name: "원목 식탁", category: "TABLE",
                        sourceUrl: "https://shop.example.com/products/7"),
        ]
        XCTAssertEqual(WebFurnitureLink.match(url: url, article: combo, in: items)?.catalogId, "ikea-s10000001")
        XCTAssertEqual(WebFurnitureLink.match(url: plainURL, article: WebFurnitureLink.article(in: "", url: plainURL), in: items)?.catalogId,
                       "ikea-20000002")
        let other = try XCTUnwrap(URL(string: "http://SHOP.example.com/products/7/?from=share#top"))
        XCTAssertEqual(WebFurnitureLink.match(url: other, article: nil, in: items)?.catalogId, "shop-7", "주소는 쿼리 · # · 끝 / · 대소문자 무시")
        let unknown = try XCTUnwrap(URL(string: "https://store.example.org/item/123"))
        XCTAssertNil(WebFurnitureLink.match(url: unknown, article: nil, in: items), "카탈로그에 없는 쇼핑몰 상품 → 사진으로 3D 만들기")

        XCTAssertEqual(WebFurnitureLink.cleanTitle("HYLLA 휠라 선반유닛 - 화이트 77x147 cm - IKEA"), "HYLLA 휠라 선반유닛 - 화이트 77x147 cm")
        XCTAssertEqual(WebFurnitureLink.cleanTitle("원목 식탁 4인용 | 다른가구 쇼핑몰"), "원목 식탁 4인용")
        XCTAssertEqual(WebFurnitureLink.cleanTitle("[특가~11/23]미나 라운드 식탁의자 (1개입) | 한샘몰"), "미나 라운드 식탁의자 (1개입)")
        XCTAssertEqual(WebFurnitureLink.guessKind("미나 라운드 식탁의자"), "chair", "식탁의자는 의자")
        XCTAssertEqual(WebFurnitureLink.guessKind("TÅGET 암체어 - IKEA"), "sofa")
        XCTAssertEqual(WebFurnitureLink.guessKind("원목 식탁 4인용"), "desk")
        XCTAssertEqual(WebFurnitureLink.guessKind("사무용 의자"), "chair")
        XCTAssertEqual(WebFurnitureLink.guessKind("3단 서랍장"), "storage")
        XCTAssertEqual(WebFurnitureLink.guessKind("무드등"), "other")
    }

    /// AI 작업 상태 말 · 대기열 3시간 초과 실패 문구 (백엔드 11.20: 가구 촬영 처리 워커가 아직 없어 QUEUED 에 머묾)
    func testJobQueueStatesAndTimeoutMessage() throws {
        let queued = try decode(AIJob.self, #"{"jobId": "e2407601", "status": "QUEUED", "progress": 0}"#)
        XCTAssertTrue(queued.isQueued)
        XCTAssertFalse(queued.isFailed)
        XCTAssertEqual(queued.statusLabel, "대기 중")
        XCTAssertEqual(queued.processingText, "AI 처리 대기 중")
        let running = try decode(AIJob.self, #"{"jobId": "r1", "status": "RUNNING", "progress": 40}"#)
        XCTAssertEqual(running.processingText, "AI 처리 중 40%", "'AI 처리 처리 중' 으로 겹쳐 나오지 않는다")
        let timedOut = try decode(AIJob.self, #"{"jobId": "9ebf7faa", "status": "FAILED", "message": "AI queue wait exceeded 180 minutes."}"#)
        XCTAssertTrue(timedOut.isFailed)
        XCTAssertEqual(timedOut.failureMessage, ServerErrorText.queueTimeout)
        let other = try decode(AIJob.self, #"{"jobId": "x", "status": "FAILED", "message": "다른 이유"}"#)
        XCTAssertEqual(other.failureMessage, "다른 이유")
        XCTAssertEqual(try decode(Furniture.self, #"{"furnitureId": "f1", "status": "QUEUED", "activeJobId": "e2407601"}"#).activeJobId, "e2407601")
    }

    /// 사진 속 가구를 붓으로 칠하기(마스크 · 칠한 범위, 지우개) · 크기 입력
    func testPhotoBrushMaskAndSizeInput() throws {
        let size = CGSize(width: 400, height: 200)
        // 가로 0.25~0.5, 세로 0.5 를 반지름 0.05(가로 대비 = 20 px)로 칠함 → 가로 0.2~0.55 · 세로 0.4~0.6
        var strokes = [BrushStroke(points: [CGPoint(x: 0.25, y: 0.5), CGPoint(x: 0.5, y: 0.5)], radius: 0.05)]
        let painted = try XCTUnwrap(BrushMask.coverage(strokes, imageSize: size))
        XCTAssertEqual(painted.bounds.minX, 0.2, accuracy: 0.02)
        XCTAssertEqual(painted.bounds.maxX, 0.55, accuracy: 0.02)
        XCTAssertEqual(painted.bounds.minY, 0.4, accuracy: 0.03)
        XCTAssertEqual(painted.bounds.maxY, 0.6, accuracy: 0.03)
        // 오른쪽 끝을 지우개로 지우면 범위가 줄어든다
        strokes.append(BrushStroke(points: [CGPoint(x: 0.5, y: 0.5)], radius: 0.08, erase: true))
        let cut = try XCTUnwrap(BrushMask.coverage(strokes, imageSize: size))
        XCTAssertLessThan(cut.bounds.maxX, 0.45)
        XCTAssertLessThan(cut.fraction, painted.fraction)
        XCTAssertNil(BrushMask.coverage([BrushStroke(points: [CGPoint(x: 0.5, y: 0.5)], radius: 0.05, erase: true)], imageSize: size),
                     "지우개만 쓰면 칠한 곳 없음")
        // 마스크 PNG: 사진과 같은 크기, 칠한 곳 흰색 · 나머지 검정
        let png = try XCTUnwrap(BrushMask.png(strokes, size: size))
        let cg = try XCTUnwrap(UIImage(data: png)?.cgImage)
        XCTAssertEqual(cg.width, 400)
        XCTAssertEqual(cg.height, 200)
        func gray(_ x: Int, _ y: Int) -> UInt8 {           // 그 픽셀만 1×1 에 옮겨 그려 읽는다 (y = 위에서부터)
            let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
            defer { buf.deallocate() }
            buf.pointee = 0
            let ctx = CGContext(data: buf, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
            ctx.draw(cg, in: CGRect(x: -x, y: -(cg.height - 1 - y), width: cg.width, height: cg.height))
            return buf.pointee
        }
        XCTAssertGreaterThan(gray(110, 100), 200, "칠한 곳")
        XCTAssertLessThan(gray(380, 20), 50, "안 칠한 곳")
        XCTAssertLessThan(gray(200, 100), 50, "지운 곳")
        // 서버에 보내는 것: 흑백 마스크를 원본 사진의 알파로 — 칠한 곳은 원본 색, 나머지는 투명 (같은 크기의 RGBA PNG)
        let red = UIGraphicsImageRenderer(size: size, format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }()).image { r in
            UIColor.red.setFill()
            r.fill(CGRect(origin: .zero, size: size))
        }
        let cutout: CGImage = try XCTUnwrap(UIImage(data: try XCTUnwrap(BrushMask.cutoutPNG(red, strokes: strokes)))?.cgImage)
        XCTAssertEqual(cutout.width, 400)
        XCTAssertEqual(cutout.height, 200)
        let withAlpha: [CGImageAlphaInfo] = [.premultipliedLast, .last, .premultipliedFirst, .first]
        XCTAssertTrue(withAlpha.contains(cutout.alphaInfo), "알파가 있는 PNG")
        func rgba(_ x: Int, _ y: Int) -> [UInt8] {
            let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: 4)
            defer { buf.deallocate() }
            buf.initialize(repeating: 0, count: 4)
            let ctx = CGContext(data: buf, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(cutout, in: CGRect(x: -x, y: -(cutout.height - 1 - y), width: cutout.width, height: cutout.height))
            return [buf[0], buf[1], buf[2], buf[3]]
        }
        let inside = rgba(110, 100), outside = rgba(380, 20), erased = rgba(200, 100)
        XCTAssertEqual(inside[3], 255, "칠한 곳은 불투명")
        XCTAssertGreaterThan(inside[0], 200, "칠한 곳은 원본 색(빨강)")
        XCTAssertLessThan(inside[1], 40)
        XCTAssertEqual(outside[3], 0, "안 칠한 곳은 투명")
        XCTAssertEqual(erased[3], 0, "지운 곳도 투명")
        XCTAssertEqual(PhotoFurnitureImportView.pixelBox(CGRect(x: 0.1, y: 0.2, width: 0.5, height: 0.5),
                                                         size: CGSize(width: 2000, height: 1000)), [200, 200, 1200, 700])
        XCTAssertEqual(PhotoFurnitureImportView.dimensions(width: "120", depth: "60,5", height: "75"),
                       Dimensions(width: 1.2, height: 0.75, depth: 0.605))
        XCTAssertNil(PhotoFurnitureImportView.dimensions(width: "0", depth: "60", height: "75"))
        XCTAssertNil(PhotoFurnitureImportView.dimensions(width: "120", depth: "", height: "75"))
    }

    /// 방 크기는 벽으로 잰다: 31° 돌아간 2.73 × 3.09 m 방(실서버 시험 매물)이 축에 맞춘 범위로는 3.9 × 4.1 m 가 된다
    func testRoomFootprintUsesWallsNotAxisBox() {
        func walls(_ pts: [(Double, Double)]) -> [Wall] {
            pts.indices.map { i in
                let a = pts[i], b = pts[(i + 1) % pts.count]
                return Wall(id: "w\(i)", from: [a.0, a.1], to: [b.0, b.1], height: 2.3)
            }
        }
        let t = 31.0 * Double.pi / 180
        let c = cos(t), s = sin(t)
        var rect: [(Double, Double)] = []
        for (x, z) in [(0.0, 0.0), (2.73, 0.0), (2.73, 3.09), (0.0, 3.09)] { rect.append((x * c - z * s, x * s + z * c)) }
        let f = Room.footprint(of: walls(rect))
        XCTAssertEqual(min(f?.width ?? 0, f?.depth ?? 0), 2.73, accuracy: 0.01)
        XCTAssertEqual(max(f?.width ?? 0, f?.depth ?? 0), 3.09, accuracy: 0.01)
        XCTAssertEqual(f?.area ?? 0, 2.73 * 3.09, accuracy: 0.02)
        let room = Room(geometry: RoomGeometry(floorHeight: 0, ceilingHeight: 2.3, walls: walls(rect), doors: nil, windows: nil,
                                               boundingBox: nil), dimensions: nil, objects: [])
        XCTAssertGreaterThan(room.width * room.depth, 15, "축에 맞춘 범위는 실제(8.4㎡)보다 훨씬 크다")
        // ㄱ자 방: 넓이는 다각형으로 (범위 상자 16㎡ 가 아니라 12㎡)
        let ell = Room.footprint(of: walls([(0, 0), (4, 0), (4, 2), (2, 2), (2, 4), (0, 4)]))
        XCTAssertEqual(ell?.area ?? 0, 12, accuracy: 0.01)
        XCTAssertNil(Room.footprint(of: []))
    }

    /// 실서버 백엔드 응답 (2026.11.18 문서 · 11.19 답변): 공간 = 색 점구름 pointsUri + roomGeometry, 3dgsUri 는 null.
    /// 원본 room.glb · 가구별 GLB 는 meshUri · objects[].modelUri 로 붙을 예정. 입주 예상 = 가구를 뺀 새 PLY 의 pointsUri + remainingObjects
    func testBackendPointCloudSpaceAndRoomState() throws {
        let s = try decode(SpaceResponse.self, #"""
        {"3dgsUri": null, "pointsUri": "/files/s1/points.ply", "meshUri": "/files/s1/room.glb",
         "roomGeometry": {"floorHeight": -1.3, "ceilingHeight": 2.4,
                          "walls": [{"id": "w1", "from": [-2, -3], "to": [2, -3], "height": 2.4}]},
         "objects": [{"objectId": 3, "category": "bed", "position": {"x": 1, "y": -0.85, "z": -2},
                      "rotation": {"yaw": 0}, "dimensions": {"width": 1.1, "height": 0.9, "depth": 2.0},
                      "ownershipType": "PERSONAL", "modelUri": "/files/s1/objects/3.glb"},
                     {"objectId": 4, "category": "storage", "position": {"x": -1, "y": -0.3, "z": -2.6},
                      "rotation": {"yaw": 90}, "dimensions": {"width": 0.9, "height": 2.0, "depth": 0.6}}]}
        """#)
        XCTAssertNil(s.threeDgsUri)
        XCTAssertEqual(s.pointsUri, "/files/s1/points.ply")
        XCTAssertEqual(s.meshUri, "/files/s1/room.glb")
        XCTAssertEqual(s.objects.map(\.objectId), ["3", "4"])
        XCTAssertEqual(s.objects.first?.modelUri, "/files/s1/objects/3.glb")

        let rs = try decode(RoomState.self, #"""
        {"roomStateId": 12, "listingId": 7, "status": "READY", "pointsUri": "/files/rs12/points.ply",
         "removedObjectIds": [3],
         "remainingObjects": [{"objectId": 4, "category": "storage", "position": {"x": -1, "y": -0.3, "z": -2.6},
                               "rotation": {"yaw": 90}, "dimensions": {"width": 0.9, "height": 2.0, "depth": 0.6}}]}
        """#)
        XCTAssertTrue(rs.isReady)
        XCTAssertEqual(rs.pointsUri, "/files/rs12/points.ply")
        XCTAssertEqual(rs.removedObjectIds, ["3"])
        let movein = Room(space: s).applying(rs)
        XCTAssertTrue(movein.isMoveIn)
        XCTAssertEqual(movein.objects.map(\.objectId), ["4"])         // 남은 가구만 충돌 판정에 들어간다

        // 뷰어가 방 메시를 못 읽으면 meshFailed 를 보낸다 (앱이 점구름으로 다시 연다)
        guard case .meshFailed(let message)? = ViewerEvent(["type": "meshFailed", "message": "out of memory"]) else {
            return XCTFail("meshFailed 를 읽지 못함")
        }
        XCTAssertEqual(message, "out of memory")
    }

    func testStayViewFieldNamesDecode() throws {
        let l = try decode(Listing.self, #"""
        {"spaceId": 3, "address": "서울 동작구 상도동", "deposit": 1000, "monthlyRent": 54, "maintenanceFee": 6,
         "roomType": "ONE_ROOM", "availableDate": "2026-10-01",
         "images": [{"imageUrl": "/b.jpg", "imageOrder": 2}, {"imageUrl": "/a.jpg", "imageOrder": 1}]}
        """#)
        XCTAssertEqual(l.listingId, "3")
        XCTAssertEqual(l.location, "서울 동작구 상도동")
        XCTAssertEqual(l.price, Price(deposit: 1000, monthly: 54))
        XCTAssertEqual(l.imageUris, ["/a.jpg", "/b.jpg"])
        XCTAssertEqual(Fmt.available(l.availableFrom), "2026.10.01")
    }

    func testMissingOptionalIdDecodesToNil() throws {
        let job = try decode(AIJob.self, #"{"jobId": "j1", "status": "RUNNING"}"#)
        XCTAssertEqual(job.jobId, "j1")
        XCTAssertNil(job.roomStateId)
        XCTAssertNil(job.percent)
    }

    func testEnvelopeIsUnwrapped() throws {
        let r: OpenChatResponse = try APIClient.decodeResponse(Data(#"{"status": 200, "message": "OK", "data": {"chatId": 9}}"#.utf8))
        XCTAssertEqual(r.chatId, "9")
    }

    func testFlexibleListAcceptsCommonShapes() throws {
        let page = #"{"success": true, "data": {"content": [{"listingId": 1, "location": "흑석동", "price": {"deposit": 500, "monthly": 50}}], "totalElements": 1}}"#
        XCTAssertEqual(try APIClient.decodeResponse(Data(page.utf8), as: FlexibleList<Listing>.self).items.map(\.listingId), ["1"])

        let plain = #"[{"listingId": "a", "location": "x", "price": {"deposit": 1, "monthly": 1}}]"#
        XCTAssertEqual(try APIClient.decodeResponse(Data(plain.utf8), as: FlexibleList<Listing>.self).items.count, 1)

        let keyed = #"{"listings": []}"#
        XCTAssertEqual(try APIClient.decodeResponse(Data(keyed.utf8), as: FlexibleList<Listing>.self).items.count, 0)
    }

    func testRoomStateRemovedIdsAcceptNumbers() throws {
        let rs = try decode(RoomState.self, #"{"roomStateId": 4, "removedObjectIds": [3, "o7"]}"#)
        XCTAssertEqual(rs.roomStateId, "4")
        XCTAssertEqual(rs.removedObjectIds, ["3", "o7"])
        XCTAssertNil(rs.remainingObjects)
        XCTAssertTrue(rs.isReady)                          // status 가 없으면 완성본으로 본다
    }

    func testRoomStateStatusAndRemovableRules() throws {
        let rs = try decode(RoomState.self, #"{"roomStateId": "rs1", "listingId": 7, "createdBy": 5, "status": "PROCESSING", "jobId": 9, "removedObjectIds": ["a"]}"#)
        XCTAssertEqual(rs.listingId, "7")
        XCTAssertEqual(rs.createdBy, "5")
        XCTAssertTrue(rs.isProcessing)
        XCTAssertFalse(rs.isReady)

        func obj(_ category: String, _ type: String?, removable: Bool? = nil) -> SceneObject {
            SceneObject(objectId: category, category: category, position: .zero, rotation: Rotation(yaw: 0),
                        dimensions: Dimensions(width: 1, height: 1, depth: 1), ownershipType: type, removable: removable)
        }
        XCTAssertTrue(obj("bed", "PERSONAL").canRemove)
        XCTAssertFalse(obj("bed", "RENTAL_OPTION").canRemove)
        XCTAssertFalse(obj("bed", "UNKNOWN").canRemove)
        XCTAssertTrue(obj("bed", "UNKNOWN").isUnclassified)
        XCTAssertFalse(obj("sink", "PERSONAL").canRemove)                  // 고정 설비
        XCTAssertTrue(obj("sink", "PERSONAL", removable: true).canRemove)  // 서버가 정해 주면 그 값을 따른다
        XCTAssertTrue(obj("bed", "PERSONAL", removable: false).canRemove)    // 침대는 서버가 false 로 보내도 뺄 수 있다 (11.19)
        XCTAssertFalse(obj("storage", "PERSONAL", removable: false).canRemove) // 그 밖의 가구는 서버 값을 따른다 (붙박이장 등)

        // 최신순 정렬: createdAt 이 같거나 없으면 받은 순서
        let a = RoomState(roomStateId: "a", createdAt: "2026-09-21T01:00:00Z")
        let b = RoomState(roomStateId: "b", createdAt: "2026-09-30T01:00:00Z")
        let c = RoomState(roomStateId: "c")
        XCTAssertEqual(RoomStateAPI.newestFirst([a, c, b]).map(\.roomStateId), ["b", "a", "c"])

        // 다시 촬영(공간 버전 2)하기 전에 만든 입주 상태는 건너뛰고, 만드는 중인 것도 건너뛴다
        let old = RoomState(roomStateId: "old", status: "READY", sourceSpaceVersion: 1, createdAt: "2026-09-29T01:00:00Z")
        let busy = RoomState(roomStateId: "busy", status: "PROCESSING", sourceSpaceVersion: 2, createdAt: "2026-09-30T02:00:00Z")
        let good = RoomState(roomStateId: "good", status: "READY", sourceSpaceVersion: 2, createdAt: "2026-09-30T01:00:00Z")
        XCTAssertEqual(RoomStateAPI.pickLatestReady([old, busy, good], spaceVersion: 2)?.roomStateId, "good")
        XCTAssertEqual(RoomStateAPI.pickLatestReady([old], spaceVersion: 1)?.roomStateId, "old")
        XCTAssertNil(RoomStateAPI.pickLatestReady([old, busy], spaceVersion: 2))
    }

    func testListingRoundTripsThroughEncoder() throws {
        let l = Listing(listingId: "L1", location: "흑석동", price: Price(deposit: 500, monthly: 50), roomType: "ONE_ROOM", floor: 3)
        let back = try JSONDecoder().decode(Listing.self, from: JSONEncoder().encode(l))
        XCTAssertEqual(back, l)
    }

    func testChatMessageAcceptsContentField() throws {
        let m = try decode(ChatMessage.self, #"{"id": 1, "senderId": 2, "content": "안녕하세요", "createdAt": "2026-09-24T14:03:00"}"#)
        XCTAssertEqual(m.messageId, "1")
        XCTAssertEqual(m.senderId, "2")
        XCTAssertEqual(m.message, "안녕하세요")
        XCTAssertNotNil(Fmt.parseDate(m.sentAt))
    }

    func testAPIErrorServerMessage() {
        XCTAssertEqual(APIError(status: 400, body: #"{"message": "주소를 입력해 주세요"}"#).serverMessage, "주소를 입력해 주세요")
        XCTAssertNil(APIError(status: 500, body: "Internal Server Error").serverMessage)
        XCTAssertTrue(APIError(status: 404, body: "").isMissingEndpoint)
    }

    /// 둘러방 서버의 오류 응답(problem+json): "code" 와 "detail" 에 같은 코드가 온다
    private func problem(_ code: String, _ status: Int) -> APIError {
        APIError(status: status, body: #"{"type":"urn:dulleobang:problem:x","title":"Error","status":\#(status),"detail":"\#(code)","instance":"/api/x","code":"\#(code)","requestId":"r1","errors":[]}"#)
    }

    func testServerCodeIsNotShownAsMessage() {
        let e = problem("INVALID_CREDENTIALS", 401)
        XCTAssertEqual(e.serverCode, "INVALID_CREDENTIALS")
        XCTAssertNil(e.serverMessage)                                   // 코드는 사람이 읽을 문구가 아니다
        XCTAssertEqual(e.displayMessage, "이메일 또는 비밀번호가 맞지 않습니다.")
        XCTAssertEqual((e as Error).userMessage, e.displayMessage)
        XCTAssertTrue(APIError.looksLikeCode("RESOURCE_NOT_FOUND"))
        XCTAssertFalse(APIError.looksLikeCode("Not Found"))
        XCTAssertFalse(APIError.looksLikeCode("주소를 입력해 주세요"))
        XCTAssertFalse(APIError.looksLikeCode("OK"))
        // 예전 서버처럼 문구를 보내면 그대로 보여 준다
        XCTAssertNil(APIError(status: 400, body: #"{"message": "주소를 입력해 주세요"}"#).serverCode)
        XCTAssertEqual(APIError(status: 400, body: #"{"message": "주소를 입력해 주세요"}"#).displayMessage, "주소를 입력해 주세요 (400)")
    }

    func testServerErrorMessages() {
        // 앱 · 서버 쪽 문제는 코드를 붙여 보여 준다
        XCTAssertTrue(problem("INTERNAL_ERROR", 500).displayMessage.hasSuffix("(INTERNAL_ERROR)"))
        XCTAssertTrue(problem("INVALID_CAPTURE_ZIP", 422).displayMessage.hasPrefix("촬영 파일을"))
        // 모르는 코드는 상태 번호로 고른 문구 + 코드
        XCTAssertEqual(problem("SOME_NEW_CODE", 429).displayMessage, "요청이 너무 많습니다. 잠시 후 다시 시도해 주세요. (SOME_NEW_CODE, 429)")
        // 코드도 문구도 없는 응답
        XCTAssertEqual(APIError(status: 503, body: "<html>").displayMessage, "서버에 문제가 생겼습니다. 잠시 후 다시 시도해 주세요. (503)")
        XCTAssertEqual(APIError(status: 404, body: "").displayMessage, "요청한 정보를 찾을 수 없습니다. (404)")
        // 두 표에 같은 코드가 있으면 안 된다
        XCTAssertTrue(Set(ServerErrorText.forUser.keys).isDisjoint(with: Set(ServerErrorText.toReport.keys)))
        for (code, text) in ServerErrorText.forUser.merging(ServerErrorText.toReport, uniquingKeysWith: { a, _ in a }) {
            XCTAssertTrue(APIError.looksLikeCode(code), code)
            XCTAssertFalse(text.isEmpty, code)
        }
    }

    func testValidationHintReplacesGenericMessage() {
        let hint = "메시지는 1000자까지 보낼 수 있습니다."
        XCTAssertEqual((problem("VALIDATION_FAILED", 422) as Error).validationAwareMessage(hint: hint), hint)
        XCTAssertEqual((problem("EMPTY_MESSAGE", 422) as Error).validationAwareMessage(hint: hint), "메시지 내용을 입력해 주세요.")
    }

    func testJobFailureMessage() throws {
        let failed = try decode(AIJob.self, #"{"jobId": "j1", "status": "FAILED", "progress": 40, "message": "AI worker lease expired.", "error": {"code": "WORKER_TIMEOUT", "message": "AI worker lease expired.", "retryable": true}}"#)
        XCTAssertTrue(failed.isFailed)
        XCTAssertEqual(failed.failureMessage, ServerErrorText.jobFailure["WORKER_TIMEOUT"])
        // 모르는 원인 코드 · 원인이 없는 응답은 서버가 보낸 message 그대로
        let unknown = try decode(AIJob.self, #"{"jobId": "j2", "status": "FAILED", "message": "실패", "error": {"code": "NEW_REASON", "message": "x", "retryable": false}}"#)
        XCTAssertEqual(unknown.failureMessage, "실패")
        // AI 가 보낸 사용자용 한국어 문장은 원인 코드가 있어도 그대로 (AI 팀 11.30: 가구를 못 찾음 · 크기를 못 잼 · 촬영 중 가구가 움직임)
        let why = "가구 크기를 믿을 만하게 재지 못해 결과를 만들지 않았어요. 옆에서 한 바퀴 더 찍어 주세요."
        let scale = try decode(AIJob.self, #"{"jobId": "j5", "status": "FAILED", "error": {"code": "SCALE_UNRELIABLE", "message": "\#(why)", "retryable": false}}"#)
        XCTAssertEqual(scale.failureMessage, why)
        XCTAssertEqual(scale.error?.retryable, false)
        let english = try decode(AIJob.self, #"{"jobId": "j6", "status": "FAILED", "error": {"code": "SCALE_UNRELIABLE", "message": "scale check failed", "retryable": false}}"#)
        XCTAssertEqual(english.failureMessage, ServerErrorText.jobFailure["SCALE_UNRELIABLE"], "한국어 문장이 없으면 앱 문구")
        XCTAssertFalse(ServerErrorText.jobFailure["SCALE_UNRELIABLE"]?.contains("공간") ?? true, "가구 작업에도 맞는 말")
        XCTAssertNotNil(ServerErrorText.forUser["JOB_NOT_RETRYABLE"], "재시도가 안 되는 작업 (409)")
        let running = try decode(AIJob.self, #"{"jobId": 3, "status": "RUNNING", "progress": 10, "error": null}"#)
        XCTAssertNil(running.error)
        XCTAssertNil(running.failureMessage)
        // error 가 문자열로 와도 작업 상태를 읽는다
        let text = try decode(AIJob.self, #"{"jobId": "j4", "status": "FAILED", "error": "실패했습니다"}"#)
        XCTAssertEqual(text.error?.message, "실패했습니다")
    }
}

final class FormattingTests: XCTestCase {
    func testWon() {
        XCTAssertEqual(Fmt.won(25000), "2억 5000")
        XCTAssertEqual(Fmt.won(20000), "2억")
        XCTAssertEqual(Fmt.won(5000), "5000")
    }

    func testPriceLabels() {
        let monthly = Listing(listingId: "1", location: "", price: Price(deposit: 500, monthly: 31))
        let jeonse = Listing(listingId: "2", location: "", price: Price(deposit: 25000, monthly: 0))
        XCTAssertEqual(Fmt.price(monthly), "월세 500/31")
        XCTAssertEqual(Fmt.price(jeonse), "전세 2억 5000")
        XCTAssertEqual(Fmt.priceShort(monthly), "500/31")
        XCTAssertEqual(Fmt.priceShort(jeonse), "2억 5000")
    }

    func testCardDetail() {
        var l = Listing(listingId: "1", location: "", price: Price(deposit: 500, monthly: 31), maintenanceFee: 5, floor: 3)
        XCTAssertEqual(Fmt.cardDetail(l), "3층, 관리비 5만")
        l.floor = nil
        l.area = 26.44
        l.availableFrom = "IMMEDIATE"
        XCTAssertEqual(Fmt.cardDetail(l), "26.44m², 즉시")
    }

    func testShortLocation() {
        XCTAssertEqual(Fmt.shortLocation("서울 동작구 상도동 123-4, 302호"), "동작구 상도동")
        XCTAssertEqual(Fmt.shortLocation("서울 영등포구 당산동"), "영등포구 당산동")
    }

    func testAreasAndFloors() {
        let l = Listing(listingId: "1", location: "", price: Price(deposit: 1, monthly: 1),
                        floor: 3, totalFloors: 5, area: 23.8, supplyArea: 33.05)
        XCTAssertEqual(Fmt.floors(l), "3층 / 5층")
        XCTAssertEqual(Fmt.areas(l), "23.8m² / 33.05m²")
    }

    func testQueryParseAndMatch() {
        let q = ListingQuery.parse("상도동 원룸 월세")
        XCTAssertEqual(q.text, "상도동")
        XCTAssertEqual(q.roomType, "ONE_ROOM")
        XCTAssertEqual(q.dealType, "MONTHLY")
        let hit = Listing(listingId: "1", location: "서울 동작구 상도동", price: Price(deposit: 500, monthly: 31),
                          dealType: "MONTHLY", roomType: "ONE_ROOM")
        let miss = Listing(listingId: "2", location: "서울 동작구 흑석동", price: Price(deposit: 500, monthly: 31),
                           dealType: "MONTHLY", roomType: "ONE_ROOM")
        XCTAssertTrue(q.matches(hit))
        XCTAssertFalse(q.matches(miss))
    }
}

/// 데모 모드(서버 없이 둘러보기): 번들 시드가 앱 모델로 디코딩되고, 데모 백엔드가 주요 흐름에 응답하는지
final class MockBackendTests: XCTestCase {
    private let me = "12345"

    private func call<T: Decodable>(_ backend: MockBackend, _ method: String, _ path: String,
                                    query: [URLQueryItem] = [], body: (any Encodable)? = nil,
                                    parts: [MultipartPart] = [], headers: [String: String] = [:],
                                    as type: T.Type = T.self) async throws -> T {
        var r = MockRequest(method: method, path: path, query: query, parts: parts, userId: me, headers: headers)
        if let body { r.body = try JSONEncoder().encode(body) }
        let (data, resp) = await backend.respond(r)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw APIError(status: status, body: String(decoding: data, as: UTF8.self)) }
        return try APIClient.decodeResponse(data, as: T.self)
    }

    private func list<T: Decodable>(_ backend: MockBackend, _ path: String, query: [URLQueryItem] = [],
                                    of type: T.Type) async throws -> [T] {
        try await call(backend, "GET", path, query: query, as: FlexibleList<T>.self).items
    }

    func testBundledSeedMatchesModels() throws {
        let seed = try MockBackend.bundledSeed()
        XCTAssertEqual(seed.listings.count, 13, "11.19: 실제 촬영 3D 매물 113(상도동 실측하우스)을 더해 13개")
        for m in seed.listings {
            let l = m.listing
            XCTAssertTrue(l.hasCoordinate, "\(l.listingId) 좌표")
            XCTAssertFalse(l.photoUris.isEmpty, "\(l.listingId) 사진")
            for uri in l.photoUris { XCTAssertNotNil(MockFiles.localURL(for: uri), "번들에 없는 사진: \(uri)") }
            if ["COMPLETED", "RUNNING"].contains(l.space3DInfo?.status ?? "") {
                let space = try XCTUnwrap(seed.spaces[l.listingId], "\(l.listingId) 3D 공간")
                XCTAssertEqual(space.roomGeometry?.walls.count, 4)
                if l.listingId != "113" {                  // 113 = 실제 촬영 방 메시만 있고 가구 정보는 없다 (cfcdc9e)
                    XCTAssertFalse(space.objects.isEmpty, "\(l.listingId) 가구")
                }
            }
        }
        // 시드 입주 상태: 로그인한 사용자("me") 것이고, 개인 가구만 뺐다
        XCTAssertFalse(seed.roomStates.isEmpty)
        for (id, state) in seed.roomStates {
            XCTAssertEqual(state.roomStateId, id)
            XCTAssertEqual(state.createdBy, "me")
            XCTAssertTrue(state.isReady)
            let space = try XCTUnwrap(seed.spaces[state.listingId ?? ""], "\(id) 의 매물 공간")
            XCTAssertFalse(state.removedObjectIds.isEmpty)
            for oid in state.removedObjectIds {
                let o = try XCTUnwrap(space.objects.first { $0.objectId == oid }, "\(id): 없는 가구 \(oid)")
                XCTAssertTrue(o.canRemove, "\(id): \(oid) 는 뺄 수 없는 가구")
            }
            XCTAssertEqual(state.sourceObjectsVersion, space.objectsVersion)
        }
        XCTAssertTrue(seed.furniture.allSatisfy(\.isReady))
    }

    func testListingsDetailAndSpace() async throws {
        let backend = MockBackend(storeURL: nil)
        let all = try await list(backend, "listings", of: Listing.self)
        XCTAssertEqual(all.count, 13)
        let jeonse = try await list(backend, "listings", query: [URLQueryItem(name: "dealType", value: "JEONSE")], of: Listing.self)
        XCTAssertEqual(Set(jeonse.map(\.listingId)), ["107", "110"])

        let l: Listing = try await call(backend, "GET", "listings/101")
        XCTAssertEqual(l.agent?.name, "차유현")
        XCTAssertTrue(l.isSpaceReady)
        let space: SpaceResponse = try await call(backend, "GET", "listings/101/space")
        let room = Room(space: space)
        XCTAssertEqual(room.walls.count, 4)
        XCTAssertEqual(space.spaceVersion, 1)
        XCTAssertEqual(space.glass.count, room.windows.count, "데모 공간은 창마다 서버가 찾은 유리가 있다 (seed 3)")
        XCTAssertEqual(room.glass.count, space.glass.count)
        let mine = try await list(backend, "listings/101/room-states", of: RoomState.self)
        let rsId = try XCTUnwrap(mine.first?.roomStateId)
        let rs: RoomState = try await call(backend, "GET", "room-states/\(rsId)")
        XCTAssertEqual(rs.createdBy, me)
        XCTAssertLessThan(room.applying(rs).objects.count, room.objects.count)

        // 내 가구가 실제로 들어가는 자리를 찾는다 (가구 배치 · 매물 비교가 데모 공간에서 동작)
        let furniture = try await list(backend, "users/me/furniture", of: Furniture.self)
        XCTAssertEqual(furniture.count, 4)
        let bed = try XCTUnwrap(furniture.first { $0.category == "bed" }?.dimensions)
        XCTAssertNotNil(CollisionChecker.autoFit(bed, room: room.applying(rs)))
    }

    /// 사진으로 가구 추가 (SAM 3D, 11.20): 만들기 → 다 만들기 전 저장은 409 → 완성 후 저장하면 내 가구에 보이고, 지우면 사라진다
    func testPhotoFurnitureImportAndDelete() async throws {
        let backend = MockBackend(storeURL: nil)
        // 백엔드 11.21: JSON {name, image(칠한 가구만 남긴 RGBA PNG data URL), dimensions(m)} → 202 {studioJobId}
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 20)).image { r in
            UIColor.brown.setFill()
            r.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
        }
        let cutout = try XCTUnwrap(BrushMask.cutoutPNG(photo, strokes: [BrushStroke(points: [CGPoint(x: 0.5, y: 0.5)], radius: 0.3)]))
        let request = Sam3DJobRequest(name: "온라인 책상", image: "data:image/png;base64," + cutout.base64EncodedString(),
                                      dimensions: Dimensions(width: 1.2, height: 0.75, depth: 0.6))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["name", "image", "dimensions"], "마스크 · 상자는 보내지 않는다")
        let started: Sam3DJob = try await call(backend, "POST", "furniture/sam3d-jobs", body: request,
                                               headers: ["Idempotency-Key": "sam3d-1"])
        XCTAssertFalse(started.importId.isEmpty, "202 의 studioJobId 를 작업 번호로 읽는다")
        let before = try await list(backend, "users/me/furniture", of: Furniture.self)
        XCTAssertFalse(before.contains { $0.name == "온라인 책상" }, "저장하기 전에는 내 가구에 안 보인다")
        do {
            let _: Empty = try await call(backend, "POST", "furniture/sam3d-imports",
                                          body: Sam3DImportRequest(studioJobId: started.jobId, name: "온라인 책상", category: "desk"))
            XCTFail("다 만들기 전에는 저장되면 안 된다")
        } catch let e as APIError {
            XCTAssertEqual(e.status, 409)
        }
        await backend.finishAllJobs()
        let done: Sam3DJob = try await call(backend, "GET", "furniture/sam3d-jobs/\(started.jobId)")
        XCTAssertTrue(done.isDone)
        let _: Empty = try await call(backend, "POST", "furniture/sam3d-imports",
                                      body: Sam3DImportRequest(studioJobId: done.importId, name: "온라인 책상", category: "desk"))
        let after = try await list(backend, "users/me/furniture", of: Furniture.self)
        let f = try XCTUnwrap(after.first { $0.name == "온라인 책상" })
        XCTAssertTrue(f.isReady, "저장하면 바로 배치에 쓸 수 있다")
        XCTAssertEqual(f.dimensions, Dimensions(width: 1.2, height: 0.75, depth: 0.6))
        let _: Empty = try await call(backend, "DELETE", "furniture/\(f.furnitureId)")
        let left = try await list(backend, "users/me/furniture", of: Furniture.self)
        XCTAssertFalse(left.contains { $0.furnitureId == f.furnitureId })
    }

    /// 이케아에서 고르기: 목록(커서 · 종류) → 고르면 바로 READY 인 내 가구 (같은 누름을 다시 보내도 하나)
    func testCatalogPickAddsReadyFurniture() async throws {
        let backend = MockBackend(storeURL: nil)
        let first: CatalogPage = try await call(backend, "GET", "catalog/furniture", query: [URLQueryItem(name: "limit", value: "4")])
        XCTAssertEqual(first.items.count, 4)
        let cursor = try XCTUnwrap(first.nextCursor)
        let rest: CatalogPage = try await call(backend, "GET", "catalog/furniture",
                                               query: [URLQueryItem(name: "limit", value: "50"), URLQueryItem(name: "cursor", value: cursor)])
        XCTAssertNil(rest.nextCursor)
        XCTAssertEqual(first.items.count + rest.items.count, MockBackend.demoCatalog.count)
        XCTAssertEqual(Set((first.items + rest.items).map(\.catalogId)).count, MockBackend.demoCatalog.count, "겹치지 않고 다 받는다")

        let chairs: CatalogPage = try await call(backend, "GET", "catalog/furniture", query: [URLQueryItem(name: "category", value: "chair")])
        XCTAssertFalse(chairs.items.isEmpty)
        XCTAssertTrue(chairs.items.allSatisfy { $0.kind == "chair" }, "소문자로 물어도 CHAIR 를 찾는다")
        let chair = try XCTUnwrap(chairs.items.first)
        let detail: CatalogItem = try await call(backend, "GET", "catalog/furniture/\(chair.catalogId)")
        XCTAssertEqual(detail.model?.modelUri, MockBackend.boxModel)

        let key = ["Idempotency-Key": "pick-1"]
        let made: Furniture = try await call(backend, "POST", "furniture/from-catalog",
                                             body: FromCatalogRequest(catalogId: chair.catalogId), headers: key)
        let again: Furniture = try await call(backend, "POST", "furniture/from-catalog",
                                              body: FromCatalogRequest(catalogId: chair.catalogId), headers: key)
        XCTAssertEqual(again.furnitureId, made.furnitureId, "같은 누름을 다시 보내면 하나만 만든다")
        let mine = try await list(backend, "users/me/furniture", of: Furniture.self)
        let f = try XCTUnwrap(mine.first { $0.furnitureId == made.furnitureId })
        XCTAssertTrue(f.isReady, "촬영 · 작업 없이 바로 배치에 쓴다")
        XCTAssertEqual(f.dimensions, chair.dimensions)
        XCTAssertEqual(f.name, chair.name)
        XCTAssertEqual(mine.filter { $0.name == chair.name }.count, 1)
        XCTAssertEqual(mine.first?.furnitureId, made.furnitureId, "새로 넣은 가구가 목록 맨 위")

        do {
            let _: Furniture = try await call(backend, "POST", "furniture/from-catalog", body: FromCatalogRequest(catalogId: "nope"))
            XCTFail("카탈로그에 없는 가구는 넣을 수 없다")
        } catch let e as APIError {
            XCTAssertEqual(e.status, 404)
            XCTAssertFalse(e.isMissingEndpoint, "API 가 아직 없는 것과 구분된다")
        }
    }

    /// 가구 촬영 처리 작업이 대기열에 머물면 취소 (POST ai-jobs/{id}/cancel) → 작업은 '취소됨', 가구는 다시 찍을 수 있게
    func testCancelQueuedFurnitureJob() async throws {
        let backend = MockBackend(storeURL: nil)
        let made: CreateFurnitureResponse = try await call(backend, "POST", "furniture", body: CreateFurnitureRequest(name: "식탁 의자", category: "chair"))
        let acc: Accepted = try await call(backend, "POST", "furniture/\(made.furnitureId)/captures")
        var mine = try await list(backend, "users/me/furniture", of: Furniture.self)
        XCTAssertEqual(mine.first { $0.furnitureId == made.furnitureId }?.activeJobId, acc.jobId, "처리 중인 작업 번호가 가구에 붙는다")
        let _: Empty = try await call(backend, "POST", "ai-jobs/\(acc.jobId)/cancel")
        let job: AIJob = try await call(backend, "GET", "ai-jobs/\(acc.jobId)")
        XCTAssertTrue(job.isFailed, "취소도 끝난 것으로 (폴링이 멈춤)")
        XCTAssertEqual(job.statusLabel, "취소됨")
        XCTAssertEqual(job.failureMessage, "작업을 취소했어요. 같은 대상을 다시 촬영해 올릴 수 있어요.")
        mine = try await list(backend, "users/me/furniture", of: Furniture.self)
        let f = try XCTUnwrap(mine.first { $0.furnitureId == made.furnitureId })
        XCTAssertEqual(f.status, "CANCELED")
        XCTAssertNil(f.activeJobId)
        await backend.finishAllJobs()
        let after: AIJob = try await call(backend, "GET", "ai-jobs/\(acc.jobId)")
        XCTAssertEqual(after.status, "CANCELED", "취소한 작업은 다시 완료되지 않는다")
    }

    /// 가구 등록 때 줄자로 잰 크기(measuredDimensions, m)를 함께 보내면 결과 크기로 쓴다 (AI 팀 11.30).
    /// 등록만 한 가구(DRAFT)는 '촬영하기', 3D 를 못 만들었거나 취소한 가구는 '다시 촬영', 처리 중 · 완성된 가구는 없음
    func testMeasuredFurnitureAndCaptureActions() async throws {
        let measured = Dimensions(width: 0.68, height: 0.83, depth: 0.6)
        let body = try JSONEncoder().encode(CreateFurnitureRequest(name: "사무용 의자", category: "chair", measuredDimensions: measured))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let dims = try XCTUnwrap(json["measuredDimensions"] as? [String: Double])
        XCTAssertEqual(dims["width"], 0.68)
        XCTAssertEqual(dims["height"], 0.83)
        XCTAssertEqual(dims["depth"], 0.6)
        let plain = try JSONSerialization.jsonObject(with: JSONEncoder().encode(CreateFurnitureRequest(name: "책상", category: "desk"))) as? [String: Any]
        XCTAssertNil(plain?["measuredDimensions"], "안 넣으면 보내지 않는다")

        let backend = MockBackend(storeURL: nil)
        let made: CreateFurnitureResponse = try await call(backend, "POST", "furniture",
                                                          body: CreateFurnitureRequest(name: "사무용 의자", category: "chair", measuredDimensions: measured))
        func mine() async throws -> Furniture {
            let all = try await list(backend, "users/me/furniture", of: Furniture.self)
            return try XCTUnwrap(all.first { $0.furnitureId == made.furnitureId })
        }
        var f = try await mine()
        XCTAssertEqual(f.status, "DRAFT", "명세의 촬영 전 상태")
        XCTAssertFalse(f.isReady)
        XCTAssertEqual(f.captureAction, "촬영하기")
        let _: Accepted = try await call(backend, "POST", "furniture/\(made.furnitureId)/captures")
        f = try await mine()
        XCTAssertNil(f.captureAction, "처리 중에는 촬영으로 잇지 않는다")
        await backend.finishAllJobs()
        f = try await mine()
        XCTAssertTrue(f.isReady)
        XCTAssertEqual(f.dimensions, measured, "줄자로 잰 크기로 나온다")
        XCTAssertNil(f.captureAction)
        func with(_ status: String) -> Furniture {
            Furniture(furnitureId: "x", name: nil, category: "chair", status: status, modelUri: nil, dimensions: nil,
                      boundingBox: nil, collisionMeshUri: nil, thumbnailUri: nil)
        }
        XCTAssertEqual(with("FAILED").captureAction, "다시 촬영")
        XCTAssertTrue(with("FAILED").isFailed)
        XCTAssertEqual(with("CANCELED").captureAction, "다시 촬영")
        XCTAssertNil(with("PROCESSING").captureAction)
    }

    /// 가구 구분에서 개인 가구로 정한 내 매물의 가구를 내 가구로 (같은 가구는 한 번만, 남의 매물은 403)
    func testImportPersonalObjectsToMyFurniture() async throws {
        let previous = UserDefaults.standard.object(forKey: "localAgent")
        UserDefaults.standard.set(true, forKey: "localAgent")              // 데모 매물 104 를 내 매물로
        defer {
            if let previous { UserDefaults.standard.set(previous, forKey: "localAgent") }
            else { UserDefaults.standard.removeObject(forKey: "localAgent") }
        }
        let backend = MockBackend(storeURL: nil)
        let space: SpaceResponse = try await call(backend, "GET", "listings/104/space")
        let desk = try XCTUnwrap(space.objects.first { $0.canRemove })
        XCTAssertEqual(desk.furnitureCategory, "desk")                    // RoomPlan table → 내 가구 desk
        let body = ObjectImportRequest(listingId: "104",
                                       objects: [.init(objectId: desk.objectId, name: "책상", category: desk.furnitureCategory)])
        let _: Empty = try await call(backend, "POST", "furniture/object-imports", body: body)
        let _: Empty = try await call(backend, "POST", "furniture/object-imports", body: body)    // 다시 저장해도 한 번만
        let imported = try await list(backend, "users/me/furniture", of: Furniture.self).filter { $0.furnitureId.hasPrefix("S104-") }
        XCTAssertEqual(imported.count, 1)
        XCTAssertEqual(imported.first?.dimensions, desk.dimensions)
        XCTAssertTrue(imported.first?.isReady == true, "바로 배치에 쓸 수 있다")
        do {
            let _: Empty = try await call(backend, "POST", "furniture/object-imports",
                                          body: ObjectImportRequest(listingId: "101", objects: []))
            XCTFail("남의 매물 가구는 가져올 수 없다")
        } catch let e as APIError {
            XCTAssertEqual(e.status, 403)
        }
    }

    func testScrapChatAndAutoReply() async throws {
        let backend = MockBackend(storeURL: nil)
        let _: Empty = try await call(backend, "POST", "listings/103/scrap")
        let scraps = try await list(backend, "users/me/scraps", of: Listing.self)
        XCTAssertEqual(scraps.first?.listingId, "103")
        XCTAssertEqual(scraps.first?.isScrapped, true)

        let opened: OpenChatResponse = try await call(backend, "POST", "chat", body: OpenChatRequest(listingId: "103"))
        let again: OpenChatResponse = try await call(backend, "POST", "chat", body: OpenChatRequest(listingId: "103"))
        XCTAssertEqual(opened.chatId, again.chatId)
        let _: Empty = try await call(backend, "POST", "chat/\(opened.chatId)", body: SendMessageRequest(message: "주차 되나요?"))
        let detail: ChatRoomDetail = try await call(backend, "GET", "chat/\(opened.chatId)")
        XCTAssertEqual(detail.messages?.count, 2)                        // 인사 + 내 메시지 (답장은 몇 초 뒤)
        XCTAssertEqual(detail.messages?.last?.senderId, me)
        XCTAssertEqual(detail.counterpartName, "차유현")
        let rooms = try await list(backend, "chat", of: ChatRoomSummary.self)
        XCTAssertEqual(rooms.first?.chatId, opened.chatId)                // 최근 대화가 맨 위
        XCTAssertTrue(MockBackend.autoReply(to: "주차 되나요?", listing: nil).contains("주차"))
    }

    func testRegisterListingAndObjectClassification() async throws {
        // 기기의 개발자 설정(중개사 모드)이 켜져 있어도 결과가 같게: 처음엔 끄고, 끝나면 원래대로
        let previous = UserDefaults.standard.object(forKey: "localAgent")
        UserDefaults.standard.removeObject(forKey: "localAgent")
        defer {
            if let previous { UserDefaults.standard.set(previous, forKey: "localAgent") }
            else { UserDefaults.standard.removeObject(forKey: "localAgent") }
        }
        let backend = MockBackend(storeURL: nil)
        let req = CreateListingRequest(location: "서울 동작구 흑석동 테스트빌 101호", dealType: "MONTHLY",
                                       price: Price(deposit: 500, monthly: 40), maintenanceFee: 5, roomType: "ONE_ROOM",
                                       floor: 1, totalFloors: 3, area: 20, supplyArea: nil, rooms: 1, bathrooms: 1,
                                       availableFrom: "IMMEDIATE", rentalOptions: ["aircon"], latitude: nil, longitude: nil)
        let created: CreateListingResponse = try await call(backend, "POST", "listings", body: req)
        let mine = try await list(backend, "users/me/listings", of: Listing.self)
        let l = try XCTUnwrap(mine.first { $0.listingId == created.listingId })
        XCTAssertTrue(l.hasCoordinate)                                    // 지오코딩 없이도 지도에 찍힌다
        // 중개사 인증 없이도 올릴 수 있고, 집주인 직접 등록으로 표시된다 (연락처 비공개)
        XCTAssertEqual(l.agent?.userId, me)
        XCTAssertEqual(l.agent?.isVerifiedBroker, false)
        XCTAssertNil(l.agent?.phone)
        let brokerListing: Listing = try await call(backend, "GET", "listings/101")
        XCTAssertEqual(brokerListing.agent?.isVerifiedBroker, true)

        // 내가 올린 매물에 공간이 생기면 가구 구분은 내가(등록한 중개사) 할 수 있다. 바뀌면 objectsVersion 이 오른다
        let _: Accepted = try await call(backend, "POST", "listings/\(created.listingId)/captures")
        let before: SpaceResponse = try await call(backend, "GET", "listings/\(created.listingId)/space")
        XCTAssertEqual(before.spaceVersion, 1)
        let _: Empty = try await call(backend, "PATCH", "listings/\(created.listingId)/objects",
                                      body: ObjectOwnershipPatch(objects: []), headers: ["If-Match": "\"1\""])
        let after: SpaceResponse = try await call(backend, "GET", "listings/\(created.listingId)/space")
        XCTAssertEqual(after.objectsVersion, before.objectsVersion)          // 바뀐 게 없으면 그대로

        // 다른 중개사의 매물은 구분할 수 없다
        do {
            let _: Empty = try await call(backend, "PATCH", "listings/101/objects",
                                          body: ObjectOwnershipPatch(objects: [.init(objectId: "101-bed", ownershipType: "RENTAL_OPTION")]))
            XCTFail("남의 매물 구분이 통과됨")
        } catch let e as APIError {
            XCTAssertEqual(e.status, 403)
        }

        // 중개사(개발용 중개사 모드)가 자기 매물 104 의 미분류 의자를 개인 가구로 정하면 objectsVersion 이 오르고,
        // 예전 버전으로 보낸 입주 상태 요청은 409, 새 버전이면 그 의자를 뺄 수 있다
        UserDefaults.standard.set(true, forKey: "localAgent")
        let s104: SpaceResponse = try await call(backend, "GET", "listings/104/space")
        let chair = try XCTUnwrap(s104.objects.first { $0.isUnclassified }?.objectId)
        let _: Empty = try await call(backend, "PATCH", "listings/104/objects",
                                      body: ObjectOwnershipPatch(objects: [.init(objectId: chair, ownershipType: "PERSONAL")]),
                                      headers: ["If-Match": "\"\(s104.objectsVersion ?? 1)\""])
        let s104b: SpaceResponse = try await call(backend, "GET", "listings/104/space")
        XCTAssertEqual(s104b.objectsVersion, (s104.objectsVersion ?? 1) + 1)
        do {
            let _: Accepted = try await call(backend, "POST", "listings/104/room-states",
                                             body: RoomStateRequest(sourceSpaceVersion: s104.spaceVersion,
                                                                    sourceObjectsVersion: s104.objectsVersion, removedObjectIds: [chair]))
            XCTFail("예전 구분 버전인데 통과됨")
        } catch let e as APIError {
            XCTAssertEqual(e.status, 409)
        }
        let fresh: Accepted = try await call(backend, "POST", "listings/104/room-states",
                                             body: RoomStateRequest(sourceSpaceVersion: s104b.spaceVersion,
                                                                    sourceObjectsVersion: s104b.objectsVersion, removedObjectIds: [chair]))
        XCTAssertNotNil(fresh.roomStateId)

        // 중개사 인증 신청 → 심사 중
        let profile: AgentProfile = try await call(backend, "POST", "users/me/agent-profile", parts: [
            .field(name: "name", value: "홍길동"), .field(name: "licenseNumber", value: "1234"),
            .field(name: "officeName", value: "테스트 공인중개사"),
            .file(name: "document", filename: "doc.jpg", mimeType: "image/jpeg", data: Data([0xFF, 0xD8])),
        ])
        XCTAssertTrue(profile.isPending)
    }

    /// 명세 v1 입주 상태: 보는 사람이 각자 만들고, 만든 사람만 본다
    func testRoomStatesArePrivateAndValidated() async throws {
        let backend = MockBackend(storeURL: nil)
        let space: SpaceResponse = try await call(backend, "GET", "listings/108/space")
        let personal = space.objects.filter(\.canRemove).map(\.objectId)
        let rental = try XCTUnwrap(space.objects.first { $0.isRentalOption }?.objectId)
        XCTAssertFalse(personal.isEmpty)

        func expect(_ status: Int, _ body: RoomStateRequest, file: StaticString = #filePath, line: UInt = #line) async {
            do {
                let _: Accepted = try await call(backend, "POST", "listings/108/room-states", body: body)
                XCTFail("\(status) 이어야 하는데 통과됨", file: file, line: line)
            } catch let e as APIError {
                XCTAssertEqual(e.status, status, e.body, file: file, line: line)
            } catch {
                XCTFail("\(error)", file: file, line: line)
            }
        }
        await expect(422, RoomStateRequest(removedObjectIds: []))                          // 빈 목록
        await expect(422, RoomStateRequest(removedObjectIds: [rental]))                    // 임대 옵션은 못 뺀다
        await expect(422, RoomStateRequest(removedObjectIds: [personal[0], personal[0]]))  // 중복
        await expect(409, RoomStateRequest(sourceSpaceVersion: space.spaceVersion,
                                           sourceObjectsVersion: (space.objectsVersion ?? 1) + 1,
                                           removedObjectIds: [personal[0]]))               // 그 사이 구분이 바뀜

        // 개인 가구 하나만 빼 본다 → 만들자마자 목록 맨 앞에 "만드는 중"으로 보인다
        let acc: Accepted = try await call(backend, "POST", "listings/108/room-states",
                                           body: RoomStateRequest(sourceSpaceVersion: space.spaceVersion,
                                                                  sourceObjectsVersion: space.objectsVersion,
                                                                  removedObjectIds: [personal[0]]))
        let rsId = try XCTUnwrap(acc.roomStateId)
        let mine = try await list(backend, "listings/108/room-states", of: RoomState.self)
        XCTAssertEqual(mine.first?.roomStateId, rsId)
        XCTAssertEqual(mine.first?.isProcessing, true)
        XCTAssertEqual(mine.first?.removedObjectIds, [personal[0]])
        let job: AIJob = try await call(backend, "GET", "ai-jobs/\(acc.jobId)")
        XCTAssertFalse(job.isFailed)

        // 다른 사용자는 내 입주 상태를 볼 수도, 지울 수도 없다
        let other = MockRequest(method: "GET", path: "room-states/\(rsId)", userId: "99999")
        let (_, resp) = await backend.respond(other)
        XCTAssertEqual((resp as? HTTPURLResponse)?.statusCode, 404)
        let (listData, _) = await backend.respond(MockRequest(method: "GET", path: "listings/108/room-states", userId: "99999"))
        let theirs = try APIClient.decodeResponse(listData, as: FlexibleList<RoomState>.self).items
        XCTAssertFalse(theirs.contains { $0.roomStateId == rsId })
        let (_, delResp) = await backend.respond(MockRequest(method: "DELETE", path: "room-states/\(rsId)", userId: "99999"))
        XCTAssertEqual((delResp as? HTTPURLResponse)?.statusCode, 404)

        // 나는 지울 수 있다
        let _: Empty = try await call(backend, "DELETE", "room-states/\(rsId)")
        let afterDelete = try await list(backend, "listings/108/room-states", of: RoomState.self)
        XCTAssertFalse(afterDelete.contains { $0.roomStateId == rsId })
    }

    /// 명세 v1 요청 안전장치: 같은 Idempotency-Key 는 한 번만 처리, 배치 저장 · 가구 구분은 ETag 로 덮어쓰기 방지
    func testIdempotencyAndPreconditions() async throws {
        let backend = MockBackend(storeURL: nil)
        func raw(_ method: String, _ path: String, body: (any Encodable)? = nil,
                 headers: [String: String] = [:]) async throws -> (status: Int, etag: String?, data: Data) {
            var r = MockRequest(method: method, path: path, userId: me, headers: headers)
            if let body { r.body = try JSONEncoder().encode(body) }
            let (data, resp) = await backend.respond(r)
            let http = resp as? HTTPURLResponse
            return (http?.statusCode ?? 0, http?.value(forHTTPHeaderField: "ETag"), data)
        }

        // 같은 키 · 같은 내용 → 같은 결과 (입주 상태가 두 개 생기지 않음), 같은 키 · 다른 내용 → 409
        let space: SpaceResponse = try await call(backend, "GET", "listings/106/space")
        let personal = space.objects.filter(\.canRemove).map(\.objectId)
        XCTAssertGreaterThanOrEqual(personal.count, 2)
        let key = ["Idempotency-Key": "k-1"]
        let first = try await raw("POST", "listings/106/room-states", body: RoomStateRequest(removedObjectIds: [personal[0]]), headers: key)
        let again = try await raw("POST", "listings/106/room-states", body: RoomStateRequest(removedObjectIds: [personal[0]]), headers: key)
        XCTAssertEqual(first.status, 202)
        XCTAssertEqual(again.status, 202)
        XCTAssertEqual(try APIClient.decodeResponse(first.data, as: Accepted.self).roomStateId,
                       try APIClient.decodeResponse(again.data, as: Accepted.self).roomStateId)
        let reused = try await raw("POST", "listings/106/room-states", body: RoomStateRequest(removedObjectIds: [personal[1]]), headers: key)
        XCTAssertEqual(reused.status, 409)

        // 배치: 첫 저장은 If-None-Match: *, 다음은 If-Match. 헤더가 없으면 428, 낡은 버전이면 412
        let body = PlacementsRequest(placements: [])
        let path = "listings/106/placements"
        let empty = try await raw("GET", path)
        XCTAssertNil(empty.etag)
        let noHeader = try await raw("PUT", path, body: body)
        XCTAssertEqual(noHeader.status, 428)
        let created = try await raw("PUT", path, body: body, headers: ["If-None-Match": "*"])
        XCTAssertEqual(created.status, 200)
        XCTAssertEqual(created.etag, "\"1\"")
        let duplicate = try await raw("PUT", path, body: body, headers: ["If-None-Match": "*"])
        XCTAssertEqual(duplicate.status, 412)
        let updated = try await raw("PUT", path, body: body, headers: ["If-Match": "\"1\""])
        XCTAssertEqual(updated.status, 200)
        XCTAssertEqual(updated.etag, "\"2\"")
        let stale = try await raw("PUT", path, body: body, headers: ["If-Match": "\"1\""])
        XCTAssertEqual(stale.status, 412)
        let current = try await raw("GET", path)
        XCTAssertEqual(current.etag, "\"2\"")

        // 앱이 붙이는 헤더 규칙
        XCTAssertTrue(RequestSafety.needsIdempotencyKey("POST"))
        XCTAssertFalse(RequestSafety.needsIdempotencyKey("GET"))
        XCTAssertTrue(RequestSafety.isCreateOrReplace("listings/106/placements"))
        XCTAssertFalse(RequestSafety.isCreateOrReplace("listings/106/objects"))
    }

    /// 이메일 가입 · 로그인, 카카오 · 구글(데모 토큰), 토큰 갱신
    func testEmailSocialAndRefreshLogin() async throws {
        let backend = MockBackend(storeURL: nil)
        func expectStatus(_ status: Int, _ work: () async throws -> Void, line: UInt = #line) async {
            do { try await work(); XCTFail("\(status) 이어야 하는데 통과됨", line: line) }
            catch let e as APIError { XCTAssertEqual(e.status, status, line: line) }
            catch { XCTFail("\(error)", line: line) }
        }
        let password = "correct horse battery"
        await expectStatus(422) {
            let _: Empty = try await self.call(backend, "POST", "auth/signup",
                                               body: SignupRequest(email: "a@b.com", password: "short", displayName: "가나"))
        }
        let _: Empty = try await call(backend, "POST", "auth/signup",
                                      body: SignupRequest(email: "A@b.com", password: password, displayName: "가나"))
        await expectStatus(409) {
            let _: Empty = try await self.call(backend, "POST", "auth/signup",
                                               body: SignupRequest(email: "a@b.com", password: password, displayName: "다라"))
        }
        await expectStatus(401) {
            let _: AuthResponse = try await self.call(backend, "POST", "auth/login",
                                                      body: LoginRequest(email: "a@b.com", password: "wrong password!!"))
        }
        let tokens: AuthResponse = try await call(backend, "POST", "auth/login", body: LoginRequest(email: "a@b.com", password: password))
        XCTAssertEqual(tokens.name, "가나")
        XCTAssertEqual(tokens.roles, ["TENANT"])
        let refresh = try XCTUnwrap(tokens.refreshToken)
        let next: AuthResponse = try await call(backend, "POST", "auth/refresh", body: RefreshRequest(refreshToken: refresh))
        XCTAssertEqual(next.userId, tokens.userId)
        XCTAssertNotEqual(next.refreshToken, refresh)                       // 매번 새 refresh 토큰
        await expectStatus(401) {
            let _: AuthResponse = try await self.call(backend, "POST", "auth/refresh", body: RefreshRequest(refreshToken: "garbage"))
        }
        let kakao: AuthResponse = try await call(backend, "POST", "auth/oauth/kakao", body: ["accessToken": "demo:c@d.com:카카오"])
        XCTAssertEqual(kakao.name, "카카오")
        XCTAssertNotEqual(kakao.userId, tokens.userId)                      // 이메일 계정과 자동으로 합치지 않는다

        // 명세의 TokenPair (user 안의 userId) 를 앱이 읽는다
        let json = #"{"accessToken":"a","refreshToken":"r","tokenType":"Bearer","expiresIn":900,"user":{"userId":"u1","email":"x@y.z","displayName":"홍","roles":["TENANT","BROKER"]}}"#
        let pair = try APIClient.decodeResponse(Data(json.utf8), as: AuthResponse.self)
        XCTAssertEqual(pair.userId, "u1")
        XCTAssertEqual(pair.name, "홍")
        XCTAssertEqual(pair.refreshToken, "r")
        XCTAssertEqual(pair.roles, ["TENANT", "BROKER"])
    }

    func testKoreanParticle() {
        XCTAssertEqual(Fmt.withAnd("침대"), "침대와")
        XCTAssertEqual(Fmt.withAnd("책상"), "책상과")
        XCTAssertEqual(Fmt.withAnd("TV"), "TV와")
        XCTAssertEqual(Fmt.withAnd("수납장 1"), "수납장 1과")        // 일
        XCTAssertEqual(Fmt.withAnd("수납장 2"), "수납장 2와")        // 이
        XCTAssertEqual(Fmt.objectLabel("washerDryer"), "세탁기")
    }

    /// 같은 이름이 둘 이상이면 받은 순서대로 번호 (뷰어 3D 라벨과 같은 규칙). 하나뿐이면 번호 없음
    func testObjectNamesNumberDuplicates() {
        func o(_ id: String, _ category: String) -> SceneObject {
            SceneObject(objectId: id, category: category, position: Vec3(x: 0, y: 0, z: 0), rotation: Rotation(yaw: 0),
                        dimensions: Dimensions(width: 1, height: 1, depth: 1))
        }
        let names = Fmt.objectNames([o("a", "bed"), o("b", "storage"), o("c", "table"), o("d", "storage"), o("e", "desk")])
        XCTAssertEqual(names["a"], "침대")
        XCTAssertEqual(names["b"], "수납장 1")
        XCTAssertEqual(names["d"], "수납장 2")
        XCTAssertEqual(names["c"], "책상 1")          // table · desk 는 둘 다 '책상'
        XCTAssertEqual(names["e"], "책상 2")
    }
}

/// 앱 화면 개선: 카드 · 상세 문구, 빠른 필터(3D만), 채팅 날짜 구분 · 시각, 매물 등록 단계 확인
final class AppScreenTests: XCTestCase {
    /// 1인칭 눈높이 바 (앱 제안 11.20): 비균일 눈금(사람 눈높이에 절반) · 1.5 m 스냅 ±3 cm · 위 끝 = 천장 − 0.15 m
    func testEyeHeightSliderScale() {
        let top = 2.233 - 0.15                                              // 실서버 시험 매물 층고 2.23 m
        XCTAssertEqual(EyeHeightSlider.height(at: 0, top: top), 0.3, accuracy: 1e-9)
        XCTAssertEqual(EyeHeightSlider.height(at: 0.25, top: top), 1.0, accuracy: 1e-9)
        XCTAssertEqual(EyeHeightSlider.height(at: 0.5, top: top), 1.4, accuracy: 1e-9)
        XCTAssertEqual(EyeHeightSlider.height(at: 0.75, top: top), 1.8, accuracy: 1e-9)
        XCTAssertEqual(EyeHeightSlider.height(at: 1, top: top), top, accuracy: 1e-9)
        for h in [0.3, 0.65, 1.0, 1.37, 1.8, 2.0, top] {
            XCTAssertEqual(EyeHeightSlider.height(at: EyeHeightSlider.position(of: h, top: top), top: top), h, accuracy: 1e-9)
        }
        XCTAssertEqual(EyeHeightSlider.snapped(1.527), EyeHeightSlider.defaultHeight)    // ±3 cm 안은 1.5 m 에 붙는다
        XCTAssertEqual(EyeHeightSlider.snapped(1.462), 1.46, accuracy: 1e-9)
        XCTAssertEqual(EyeHeightSlider.height(at: 1, top: 1.6), 1.6, accuracy: 1e-9)       // 천장이 낮으면 그 아래로 묶인다
        XCTAssertEqual(EyeHeightSlider.position(of: 3, top: top), 1, accuracy: 1e-9)
    }

    private func listing(location: String = "서울 동작구 흑석동 중앙하이츠 402호", fee: Int? = 7, area: Double? = 23.06,
                         floor: Int? = 4, status: String? = nil) -> Listing {
        var l = Listing(listingId: "1", location: location, price: Price(deposit: 1000, monthly: 57), dealType: "MONTHLY",
                        maintenanceFee: fee, roomType: "ONE_ROOM", floor: floor, totalFloors: 5, area: area)
        if let status { l.space3DInfo = Space3DInfo(status: status) }
        return l
    }

    func testPyeongAndAreaShort() {
        XCTAssertEqual(Fmt.pyeong(23.06), "7평")
        XCTAssertEqual(Fmt.pyeong(21.54), "6.5평")
        XCTAssertEqual(Fmt.pyeong(34.82), "10.5평")
        XCTAssertEqual(Fmt.areaShort(23.06), "23.1㎡ (7평)")
    }

    func testCardLines() {
        let l = listing()
        XCTAssertEqual(Fmt.cardFacts(l), "원룸, 7평, 4층")
        XCTAssertEqual(Fmt.cardSub(l), "관리비 7만, 흑석동")
        XCTAssertEqual(Fmt.feeShort(l), "7만 원")
        let bare = listing(location: "", fee: nil, area: nil, floor: nil)
        XCTAssertEqual(Fmt.cardFacts(bare), "원룸")
        XCTAssertEqual(Fmt.cardSub(bare), "관리비 협의")
        XCTAssertEqual(Fmt.feeShort(bare), "협의")
        XCTAssertEqual(Fmt.cardSub(listing(fee: 0)), "관리비 없음, 흑석동")
    }

    func testDong() {
        XCTAssertEqual(Fmt.dong("서울 동작구 흑석동 중앙하이츠 402호"), "흑석동")
        XCTAssertEqual(Fmt.dong("서울 동작구 상도동 123-4, 302호"), "상도동")
        XCTAssertEqual(Fmt.dong("서울 영등포구"), "영등포구")
        XCTAssertEqual(Fmt.dong(""), "")
    }

    func testOptionIcons() {
        for o in Fmt.options { XCTAssertNotEqual(Fmt.optionIcon(o.key), "checkmark.circle", o.key) }
        XCTAssertEqual(Fmt.optionIcon("sauna"), "checkmark.circle")
    }

    func testSpaceOnlyFilter() {
        var q = ListingQuery()
        XCTAssertFalse(q.isFiltered)
        q.spaceOnly = true
        XCTAssertTrue(q.isFiltered)
        XCTAssertFalse(q.hasPriceLimit, "빠른 칩은 필터 버튼을 켜지 않는다")
        XCTAssertTrue(q.matches(listing(status: "COMPLETED")))
        XCTAssertFalse(q.matches(listing(status: "RUNNING")))
        XCTAssertFalse(q.matches(listing()))
        XCTAssertFalse(q.items.contains { $0.name.lowercased().contains("space") }, "서버에는 보내지 않고 받은 목록에서 거른다")
        q.maxDeposit = 1000
        XCTAssertTrue(q.hasPriceLimit)
    }

    func testChatTimelineDaysAndTimes() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Seoul")!
        let now = ISO8601DateFormatter().date(from: "2026-10-28T01:00:00Z")!     // 10월 28일 오전 10시 (한국)
        func msg(_ id: String, _ who: String, _ at: String) -> ChatMessage {
            ChatMessage(messageId: id, senderId: who, senderName: nil, message: id, sentAt: at)
        }
        let items = ChatTimeline.items([
            msg("a", "agent", "2026-10-26T06:12:00Z"),     // 월요일 오후 3:12
            msg("b", "me", "2026-10-26T06:32:10Z"),
            msg("c", "me", "2026-10-26T06:32:40Z"),        // 같은 사람 · 같은 분 → b 에는 시각을 붙이지 않는다
            msg("d", "agent", "2026-10-28T00:28:00Z"),     // 오늘 오전 9:28
        ], now: now, calendar: cal)
        XCTAssertEqual(items.count, 6)
        XCTAssertEqual(items[0], .day("10월 26일 (월)"))
        XCTAssertEqual(items[1], .message(msg("a", "agent", "2026-10-26T06:12:00Z"), time: "오후 3:12"))
        if case .message(_, let t) = items[2] { XCTAssertNil(t) } else { XCTFail("b") }
        if case .message(_, let t) = items[3] { XCTAssertEqual(t, "오후 3:32") } else { XCTFail("c") }
        XCTAssertEqual(items[4], .day("오늘"))
        if case .message(_, let t) = items[5] { XCTAssertEqual(t, "오전 9:28") } else { XCTFail("d") }
    }

    func testRegisterStepsCheckOnlyRequiredFields() {
        typealias V = ListingRegisterView
        XCTAssertEqual(V.Step.allCases.count, 5)
        XCTAssertNotNil(V.problem(for: .basics, address: "  ", dealType: "MONTHLY", deposit: "", monthly: "", area: ""))
        XCTAssertNil(V.problem(for: .basics, address: "서울 동작구 상도동", dealType: "MONTHLY", deposit: "", monthly: "", area: ""))
        XCTAssertNotNil(V.problem(for: .price, address: "", dealType: "MONTHLY", deposit: "500", monthly: "", area: ""))
        XCTAssertNil(V.problem(for: .price, address: "", dealType: "JEONSE", deposit: "25000", monthly: "", area: ""))
        XCTAssertNotNil(V.problem(for: .room, address: "", dealType: "MONTHLY", deposit: "", monthly: "", area: "0"))
        XCTAssertNil(V.problem(for: .room, address: "", dealType: "MONTHLY", deposit: "", monthly: "", area: "23.5"))
        // 둘러방 서버는 사진이 있어야 매물을 공개한다
        XCTAssertNotNil(V.problem(for: .media, address: "", dealType: "MONTHLY", deposit: "", monthly: "", area: ""))
        XCTAssertNil(V.problem(for: .media, address: "", dealType: "MONTHLY", deposit: "", monthly: "", area: "", photoCount: 1))
    }

    /// 서버가 거절하는 값(422)은 다음 단계로 넘어가기 전에 막는다
    func testRegisterStepsFollowServerLimits() {
        typealias V = ListingRegisterView
        func price(_ deal: String, _ dep: String, _ mon: String, fee: String = "") -> String? {
            V.problem(for: .price, address: "", dealType: deal, deposit: dep, monthly: mon, area: "", fee: fee)
        }
        XCTAssertNotNil(price("MONTHLY", "500", "0"), "월세 0 은 서버가 거절")
        XCTAssertNil(price("MONTHLY", "500", "1"))
        XCTAssertNotNil(price("MONTHLY", "-1", "30"))
        XCTAssertNotNil(price("MONTHLY", "500", "30", fee: "-5"))
        XCTAssertNotNil(price("MONTHLY", "500", "30", fee: "5만"))
        XCTAssertNil(price("JEONSE", "25000", "", fee: "10"))
        func room(_ area: String, supply: String = "", factor: Double = 1, floor: String = "", total: String = "",
                  rooms: String = "1", baths: String = "1") -> String? {
            V.problem(for: .room, address: "", dealType: "MONTHLY", deposit: "", monthly: "", area: area, supply: supply,
                      areaFactor: factor, floor: floor, totalFloors: total, rooms: rooms, baths: baths)
        }
        XCTAssertNil(room("23.5", supply: "30", floor: "3", total: "5"))
        XCTAssertNotNil(room("23.5", supply: "20"), "공급면적 < 전용면적")
        XCTAssertNotNil(room("23.5", floor: "6", total: "5"), "해당층 > 건물층")
        XCTAssertNil(room("23.5", floor: "-1", total: "5"), "지하층")
        XCTAssertNotNil(room("23.5", total: "0"))
        XCTAssertNotNil(room("23.5", rooms: "0"))
        XCTAssertNotNil(room("23.5", baths: "31"))
        XCTAssertNotNil(room("0.02"), "0.1 m² 미만")
        XCTAssertNil(room("7", factor: 3.3058), "7평")
        XCTAssertNotNil(V.problem(for: .basics, address: String(repeating: "가", count: 201), dealType: "MONTHLY",
                                  deposit: "", monthly: "", area: ""))
    }

    /// 둘러방 서버의 404 RESOURCE_NOT_FOUND 는 "API 가 없음" 이 아니라 "대상이 없음"
    func testMissingEndpointReading() {
        XCTAssertTrue(APIError(status: 404, body: "").isMissingEndpoint)
        XCTAssertTrue(APIError(status: 501, body: "").isMissingEndpoint)
        XCTAssertFalse(APIError(status: 404, body: #"{"status":404,"detail":"RESOURCE_NOT_FOUND","code":"RESOURCE_NOT_FOUND"}"#).isMissingEndpoint)
    }
}

/// 서버 주소를 따로 넣지 않으면 팀 GCP 서버로 간다 (기기에 저장해 둔 주소는 테스트 뒤 되돌림)
final class ServerConfigTests: XCTestCase {
    func testDefaultServerIsTeamBackend() {
        let saved = UserDefaults.standard.string(forKey: "baseURL")
        UserDefaults.standard.removeObject(forKey: "baseURL")
        defer { if let saved { UserDefaults.standard.set(saved, forKey: "baseURL") } }
        XCTAssertEqual(AppConfig.shared.baseURL.absoluteString, "https://34.47.87.3/api")          // 11.19 부터 HTTPS (443)
        XCTAssertEqual(AssetURL.resolve("/files/a.ply")?.absoluteString, "https://34.47.87.3/files/a.ply")
    }
}

/// AI 파트 12.03 요청: objects.json 의 labelKo, category 없는 물체, removable:false, 거울(mirror.json)
final class AIPart1203Tests: XCTestCase {
    func testObjectsWithKoreanNamesUnknownCategoryAndMirror() throws {
        let json = """
        {"objects": [
          {"objectId": "o1", "category": "storage", "labelKo": "상부장", "removable": false,
           "position": {"x": 0, "y": 1.8, "z": 0}, "rotation": {"yaw": 0}, "dimensions": {"width": 1, "height": 0.6, "depth": 0.35}},
          {"objectId": "rack_1", "label_ko": "천장 빨래건조대", "modelUri": "furniture/rack_1.glb",
           "position": {"x": 1, "y": 2.2, "z": 0}, "dimensions": {"width": 1.2, "height": 0.1, "depth": 0.4}},
          {"objectId": "broken"}
        ],
        "mirror": {"center": [0, 1.2, -1], "normal": {"x": 0, "y": 0, "z": 1}, "u": [1, 0, 0], "v": [0, 1, 0], "width": 0.5, "height": 0.8}}
        """
        let s = try JSONDecoder().decode(SpaceResponse.self, from: Data(json.utf8))
        XCTAssertEqual(s.objects.map(\.objectId), ["o1", "rack_1"], "못 읽는 항목만 빠지고 방은 연다")
        XCTAssertEqual(s.objects[1].category, "other", "category 가 없으면 other")
        XCTAssertEqual(s.objects[1].modelUri, "furniture/rack_1.glb")
        XCTAssertEqual(s.objects[1].rotation.yaw, 0)
        XCTAssertTrue(s.objects[0].isFixture, "removable:false 는 고정 설비")
        XCTAssertFalse(s.objects[0].canRemove, "고정 설비는 뺄 수 없다")
        let names = Fmt.objectNames(s.objects)
        XCTAssertEqual(names["o1"], "상부장")
        XCTAssertEqual(names["rack_1"], "천장 빨래건조대")
        XCTAssertEqual(s.mirrors.count, 1)
        XCTAssertEqual(s.mirrors.first?.normal, [0, 0, 1])
        XCTAssertEqual(s.mirrors.first?.width, 0.5)
    }

    func testMirrorJsonShapes() {
        let one = #"{"center": [0, 1, 0], "normal": [1, 0, 0], "width": 1, "height": 2}"#
        XCTAssertEqual(MirrorPlane.list(from: Data("[\(one), {\"center\": [0, 1, 0]}]".utf8)).count, 1, "모자란 항목은 뺀다")
        XCTAssertEqual(MirrorPlane.list(from: Data("{\"mirrors\": [\(one)]}".utf8)).first?.u, [1, 0, 0], "u 가 없으면 [1, 0, 0]")
        XCTAssertEqual(MirrorPlane.list(from: Data(one.utf8)).count, 1)
        XCTAssertTrue(MirrorPlane.list(from: Data("not json".utf8)).isEmpty)
    }
}
