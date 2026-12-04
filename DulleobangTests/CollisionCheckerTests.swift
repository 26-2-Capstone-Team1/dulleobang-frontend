import XCTest
@testable import Dulleobang

/// 파이썬으로 먼저 검증한 시나리오를 그대로 옮긴 테스트. 3.0 × 4.0 m 방, 층고 2.4 m,
/// 문은 z = -2 벽, 창문(창틀 0.9 m)은 z = +2 벽.
final class CollisionCheckerTests: XCTestCase {
    private func room(objects: [SceneObject] = []) -> Room {
        let g = RoomGeometry(
            floorHeight: 0, ceilingHeight: 2.4,
            walls: [
                Wall(id: "w1", from: [-1.5, -2], to: [1.5, -2], height: 2.4),
                Wall(id: "w2", from: [1.5, -2], to: [1.5, 2], height: 2.4),
                Wall(id: "w3", from: [1.5, 2], to: [-1.5, 2], height: 2.4),
                Wall(id: "w4", from: [-1.5, 2], to: [-1.5, -2], height: 2.4),
            ],
            doors: [Opening(id: "d1", type: "door", position: Vec3(x: 0, y: 1.05, z: -2), rotation: Rotation(yaw: 0),
                            dimensions: Dimensions(width: 0.9, height: 2.1, depth: 0.1))],
            windows: [Opening(id: "win1", type: "window", position: Vec3(x: 0, y: 1.5, z: 2), rotation: Rotation(yaw: 0),
                              dimensions: Dimensions(width: 1.2, height: 1.2, depth: 0.1))],
            boundingBox: BoundingBox(min: Vec3(x: -1.5, y: 0, z: -2), max: Vec3(x: 1.5, y: 2.4, z: 2)))
        return Room(geometry: g, dimensions: nil, objects: objects)
    }

    private let bed = Dimensions(width: 1.5, height: 0.5, depth: 2.0)
    private func bedRect(_ x: Double, _ z: Double, yaw: Double = 0) -> Rect2D { .furniture(x: x, z: z, yaw: yaw, dims: bed) }

    func testOverlapSeparatedIsZero() {
        let a = Rect2D(cx: 0, cz: 0, hx: 0.5, hz: 0.5, yawDeg: 0)
        let b = Rect2D(cx: 2, cz: 0, hx: 0.5, hz: 0.5, yawDeg: 0)
        XCTAssertEqual(CollisionChecker.overlap(a, b), 0)
    }

    func testOverlapDepthAxisAligned() {
        let a = Rect2D(cx: 0, cz: 0, hx: 0.5, hz: 0.5, yawDeg: 0)
        let b = Rect2D(cx: 0.8, cz: 0, hx: 0.5, hz: 0.5, yawDeg: 0)
        XCTAssertEqual(CollisionChecker.overlap(a, b), 0.2, accuracy: 1e-6)
    }

    func testOverlapRotated45() {
        let a = Rect2D(cx: 0, cz: 0, hx: 0.5, hz: 0.5, yawDeg: 0)
        XCTAssertGreaterThan(CollisionChecker.overlap(a, Rect2D(cx: 1.1, cz: 0, hx: 0.5, hz: 0.5, yawDeg: 45)), 0)
        XCTAssertEqual(CollisionChecker.overlap(a, Rect2D(cx: 1.3, cz: 0, hx: 0.5, hz: 0.5, yawDeg: 45)), 0)
    }

    func testBedInCenterFits() {
        XCTAssertTrue(CollisionChecker.check(bedRect(0, 0), topY: 0.5, room: room()).isEmpty)
    }

    func testBedPastWallReportsOverlap() {
        let c = CollisionChecker.check(bedRect(1.5 - 0.75 + 0.03, 0), topY: 0.5, room: room())
        let w2 = c.first { $0.with == "w2" }
        XCTAssertEqual(w2?.type, "wall")
        XCTAssertEqual(w2?.overlap ?? 0, 0.03, accuracy: 1e-3)
    }

    func testBedTouchingWallIsAllowed() {
        let c = CollisionChecker.check(bedRect(1.5 - 0.75, 0), topY: 0.5, room: room())
        XCTAssertFalse(c.contains { $0.type == "wall" })
    }

    func testBedInFrontOfDoorIsBlocked() {
        let c = CollisionChecker.check(bedRect(0, -2 + 1.0 + 0.15), topY: 0.5, room: room())
        XCTAssertTrue(c.contains { $0.type == "door" })
    }

    func testWindowDependsOnHeight() {
        let low = Rect2D(cx: 0, cz: 2 - 0.3 - 0.06, hx: 0.5, hz: 0.3, yawDeg: 0)
        XCTAssertFalse(CollisionChecker.check(low, topY: 0.5, room: room()).contains { $0.type == "window" })
        XCTAssertTrue(CollisionChecker.check(low, topY: 1.8, room: room()).contains { $0.type == "window" })
    }

    func testPersonalObjectsIgnoredRentalOptionsBlock() {
        let objs = [
            SceneObject(objectId: "o1", category: "desk", position: Vec3(x: 0, y: 0.4, z: 0), rotation: Rotation(yaw: 0),
                        dimensions: Dimensions(width: 1, height: 0.8, depth: 0.6), ownershipType: "PERSONAL"),
            SceneObject(objectId: "o2", category: "refrigerator", position: Vec3(x: 0, y: 0.9, z: 0), rotation: Rotation(yaw: 0),
                        dimensions: Dimensions(width: 0.6, height: 1.8, depth: 0.6), ownershipType: "RENTAL_OPTION"),
        ]
        let c = CollisionChecker.check(Rect2D(cx: 0, cz: 0, hx: 0.5, hz: 0.5, yawDeg: 0), topY: 0.5, room: room(objects: objs))
        XCTAssertFalse(c.contains { $0.with == "o1" })
        XCTAssertTrue(c.contains { $0.with == "o2" && $0.type == "object" })
    }

    /// 입주 상태에서는 내가 빼지 않고 남긴 개인 가구도 자리를 차지한다
    func testKeptPersonalObjectBlocksInMoveInState() {
        let objs = [
            SceneObject(objectId: "desk", category: "desk", position: Vec3(x: 0, y: 0.4, z: 0), rotation: Rotation(yaw: 0),
                        dimensions: Dimensions(width: 1, height: 0.8, depth: 0.6), ownershipType: "PERSONAL"),
            SceneObject(objectId: "bed", category: "bed", position: Vec3(x: 0, y: 0.4, z: 0), rotation: Rotation(yaw: 0),
                        dimensions: Dimensions(width: 1, height: 0.8, depth: 2), ownershipType: "PERSONAL"),
        ]
        let moveIn = room(objects: objs).applying(RoomState(roomStateId: "rs", removedObjectIds: ["bed"]))
        XCTAssertTrue(moveIn.isMoveIn)
        let c = CollisionChecker.check(Rect2D(cx: 0, cz: 0, hx: 0.5, hz: 0.5, yawDeg: 0), topY: 0.5, room: moveIn)
        XCTAssertTrue(c.contains { $0.with == "desk" })          // 남긴 책상은 부딪힌다
        XCTAssertFalse(c.contains { $0.with == "bed" })          // 뺀 침대는 없다
    }

    func testOtherPlacedFurnitureCollides() {
        let other = (id: "f2", rect: Rect2D(cx: 0.3, cz: 0, hx: 0.5, hz: 0.5, yawDeg: 0))
        let c = CollisionChecker.check(Rect2D(cx: 0, cz: 0, hx: 0.5, hz: 0.5, yawDeg: 0), topY: 0.5, room: room(), others: [other])
        XCTAssertTrue(c.contains { $0.with == "f2" && $0.type == "furniture" })
    }

    func testRotatedWallDetected() {
        let g = RoomGeometry(floorHeight: 0, ceilingHeight: 2.4, walls: [Wall(id: "wd", from: [-2, -2], to: [2, 2], height: 2.4)],
                             doors: [], windows: [],
                             boundingBox: BoundingBox(min: Vec3(x: -3, y: 0, z: -3), max: Vec3(x: 3, y: 2.4, z: 3)))
        let r = Room(geometry: g, dimensions: nil, objects: [])
        let c = CollisionChecker.check(Rect2D(cx: 0, cz: 0, hx: 0.5, hz: 0.5, yawDeg: 45), topY: 0.5, room: r)
        XCTAssertTrue(c.contains { $0.type == "wall" })
    }

    func testAutoFit() {
        XCTAssertNotNil(CollisionChecker.autoFit(bed, room: room()))
        XCTAssertNil(CollisionChecker.autoFit(Dimensions(width: 3.2, height: 1, depth: 4.1), room: room()))
    }

    func testCompareEvaluatePlacesLargestFirst() {
        let wardrobe = Furniture(furnitureId: "a", name: "옷장", category: "closet", status: "COMPLETED", modelUri: "x.glb",
                                 dimensions: Dimensions(width: 1.2, height: 2.0, depth: 0.6))
        let big = Furniture(furnitureId: "b", name: "침대", category: "bed", status: "COMPLETED", modelUri: "y.glb", dimensions: bed)
        let listing = Listing(listingId: "L1", location: "흑석동", price: Price(deposit: 500, monthly: 50))
        let r = CompareEngine.evaluate(listing: listing, roomStateId: nil, room: room(), furniture: [big, wardrobe])
        XCTAssertTrue(r.fits)
        XCTAssertEqual(r.placements.count, 2)
        XCTAssertLessThan(r.freeArea, 12)
    }

    // MARK: - 높이 축 (12.03): 높이가 겹치는 것끼리만 부딪힌다

    /// 책상(0 ~ 0.74 m) 위로 띄운 벽 선반(1.2 ~ 1.5 m)은 같은 자리여도 부딪히지 않는다
    func testRaisedShelfOverDeskDoesNotCollide() {
        let desk = Rect2D(cx: 0, cz: 1.5, hx: 0.6, hz: 0.3, yawDeg: 0)
        let shelf = Rect2D(cx: 0, cz: 1.6, hx: 0.5, hz: 0.15, yawDeg: 0)
        let r = CollisionChecker.check(shelf, topY: 1.5, room: room(), others: [(id: "desk", rect: desk)],
                                       yRange: 1.2...1.5, othersY: ["desk": 0...0.74])
        XCTAssertFalse(r.contains { $0.type == "furniture" })
    }

    /// 같은 선반을 책상 높이까지 내리면 부딪힌다
    func testLoweredShelfIntoDeskCollides() {
        let desk = Rect2D(cx: 0, cz: 1.5, hx: 0.6, hz: 0.3, yawDeg: 0)
        let shelf = Rect2D(cx: 0, cz: 1.6, hx: 0.5, hz: 0.15, yawDeg: 0)
        let r = CollisionChecker.check(shelf, topY: 0.9, room: room(), others: [(id: "desk", rect: desk)],
                                       yRange: 0.6...0.9, othersY: ["desk": 0...0.74])
        XCTAssertTrue(r.contains { $0.type == "furniture" && $0.with == "desk" })
    }

    /// 책상 상판에 딱 올린 스탠드(밑면 = 상판 높이)는 겹침이 아니다
    func testItemRestingOnDeskTopDoesNotCollide() {
        let desk = Rect2D(cx: 0, cz: 0, hx: 0.6, hz: 0.3, yawDeg: 0)
        let lamp = Rect2D(cx: 0, cz: 0, hx: 0.1, hz: 0.1, yawDeg: 0)
        let r = CollisionChecker.check(lamp, topY: 1.14, room: room(), others: [(id: "desk", rect: desk)],
                                       yRange: 0.74...1.14, othersY: ["desk": 0...0.74])
        XCTAssertTrue(r.isEmpty)
    }

    /// 높이를 주지 않으면 예전처럼 높이와 상관없이 판정한다 (매물 비교 · 자동 배치)
    func testWithoutHeightsBehavesAsBefore() {
        let desk = Rect2D(cx: 0, cz: 1.5, hx: 0.6, hz: 0.3, yawDeg: 0)
        let shelf = Rect2D(cx: 0, cz: 1.6, hx: 0.5, hz: 0.15, yawDeg: 0)
        let r = CollisionChecker.check(shelf, topY: 1.5, room: room(), others: [(id: "desk", rect: desk)])
        XCTAssertTrue(r.contains { $0.type == "furniture" })
    }

    /// 창 아래(창틀 0.9 m)에 낮게 띄운 선반은 창을 가리지 않고, 창 높이까지 올리면 가린다
    func testRaisedItemAgainstWindow() {
        let shelf = Rect2D(cx: 0, cz: 1.85, hx: 0.4, hz: 0.12, yawDeg: 0)
        let low = CollisionChecker.check(shelf, topY: 0.8, room: room(), yRange: 0.5...0.8)
        XCTAssertFalse(low.contains { $0.type == "window" })
        let high = CollisionChecker.check(shelf, topY: 1.5, room: room(), yRange: 1.2...1.5)
        XCTAssertTrue(high.contains { $0.type == "window" })
    }

    // MARK: - 얹기 · 중력 (12.03, AI 팀 요청 9): 아래 가구 윗면

    private func tops(_ f: Rect2D, height: Double, room r: Room? = nil, _ others: [(id: String, rect: Rect2D)] = [],
                      _ ys: [String: ClosedRange<Double>] = [:], clearance: Bool = true) -> [Double] {
        CollisionChecker.supports(f, height: height, room: r ?? room(), others: others, othersY: ys, clearance: clearance).map(\.top)
    }

    func testIntersectionArea() {
        let a = Rect2D(cx: 0, cz: 0, hx: 0.5, hz: 0.5, yawDeg: 0)
        XCTAssertEqual(CollisionChecker.intersectionArea(a, Rect2D(cx: 0.5, cz: 0, hx: 0.5, hz: 0.5, yawDeg: 0)), 0.5, accuracy: 1e-9)
        XCTAssertEqual(CollisionChecker.intersectionArea(a, Rect2D(cx: 2, cz: 0, hx: 0.5, hz: 0.5, yawDeg: 0)), 0)
        let small = Rect2D(cx: 0.1, cz: -0.1, hx: 0.2, hz: 0.1, yawDeg: 45)                // 안에 쏙 들어감
        XCTAssertEqual(CollisionChecker.intersectionArea(small, a), small.area, accuracy: 1e-9)
        XCTAssertEqual(CollisionChecker.intersectionArea(a, small), small.area, accuracy: 1e-9)
    }

    /// 책상 위 스탠드: 책상 윗면(0.74 m). 위에 띄운 선반이 있으면 선반 윗면도, 단 스탠드가 그 사이에 들어갈 때만
    func testSupportsFromPlacedFurniture() {
        let desk = Rect2D(cx: 0, cz: 0, hx: 0.6, hz: 0.3, yawDeg: 0)
        let lamp = Rect2D(cx: 0.2, cz: 0.1, hx: 0.1, hz: 0.1, yawDeg: 30)
        XCTAssertEqual(tops(lamp, height: 0.3, [(id: "desk", rect: desk)], ["desk": 0...0.74]), [0.74])
        let shelf = Rect2D(cx: 0.2, cz: 0, hx: 0.3, hz: 0.2, yawDeg: 0)                     // 스탠드 바닥의 96 % 가 선반 위
        let both: [(id: String, rect: Rect2D)] = [(id: "shelf", rect: shelf), (id: "desk", rect: desk)]
        XCTAssertEqual(tops(lamp, height: 0.1, both, ["shelf": 0.9...1.2, "desk": 0...0.74]), [0.74, 1.2])
        // 30 cm 스탠드는 책상(0.74)과 선반 밑(0.9) 사이에 안 들어간다. 중력(clearance 없이)으로는 책상도 받침
        XCTAssertEqual(tops(lamp, height: 0.3, both, ["shelf": 0.9...1.2, "desk": 0...0.74]), [1.2])
        XCTAssertEqual(tops(lamp, height: 0.3, both, ["shelf": 0.9...1.2, "desk": 0...0.74], clearance: false), [0.74, 1.2])
        let ids = CollisionChecker.supports(lamp, height: 0.1, room: room(), others: both,
                                            othersY: ["shelf": 0.9...1.2, "desk": 0...0.74]).map(\.id)
        XCTAssertEqual(ids, ["desk", "shelf"])
    }

    /// 가구 바닥의 80 % 이상이 윗면 위여야 한다. 높이를 모르는 가구는 윗면이 아니다
    func testSupportsNeedMostOfTheFootprint() {
        let desk = Rect2D(cx: 0, cz: 0, hx: 0.6, hz: 0.3, yawDeg: 0)
        let d: [(id: String, rect: Rect2D)] = [(id: "desk", rect: desk)]
        XCTAssertEqual(tops(Rect2D(cx: 0.55, cz: 0, hx: 0.1, hz: 0.1, yawDeg: 0), height: 0.2, d, ["desk": 0...0.74]), [])   // 75 %
        XCTAssertEqual(tops(Rect2D(cx: 0.52, cz: 0, hx: 0.1, hz: 0.1, yawDeg: 0), height: 0.2, d, ["desk": 0...0.74]), [0.74]) // 90 %
        XCTAssertEqual(tops(Rect2D(cx: 0.7, cz: 0, hx: 0.1, hz: 0.1, yawDeg: 0), height: 0.2, d, ["desk": 0...0.74]), [])
        let stool = Rect2D(cx: 0, cz: 0, hx: 0.1, hz: 0.1, yawDeg: 0)
        let box = Rect2D(cx: 0, cz: 0, hx: 0.2, hz: 0.2, yawDeg: 0)                          // 의자 윗면이 상자 바닥의 1/4
        XCTAssertEqual(tops(box, height: 0.3, [(id: "stool", rect: stool)], ["stool": 0...0.45]), [])
        XCTAssertEqual(tops(stool, height: 0.3, d), [])
    }

    /// 책상(0.740) 옆에 0.5 cm 높은 서랍장이 붙어 있어도 책상 위 스탠드가 조금 걸친 것 때문에 책상을 못 쓰지 않는다
    func testNeighbourWithinOneCentimetreDoesNotBlock() {
        let desk = Rect2D(cx: 0, cz: 0, hx: 0.6, hz: 0.3, yawDeg: 0)
        let drawer = Rect2D(cx: 0.8, cz: 0, hx: 0.2, hz: 0.3, yawDeg: 0)
        let lamp = Rect2D(cx: 0.53, cz: 0, hx: 0.1, hz: 0.1, yawDeg: 0)                     // 85 % 가 책상 위, 15 % 가 서랍장 위
        let o: [(id: String, rect: Rect2D)] = [(id: "desk", rect: desk), (id: "drawer", rect: drawer)]
        XCTAssertEqual(tops(lamp, height: 0.3, o, ["desk": 0...0.740, "drawer": 0...0.745]), [0.740])
        // 2 cm 높은 이웃은 걸린다 (얹기에서), 중력에서는 아니다
        XCTAssertEqual(tops(lamp, height: 0.3, o, ["desk": 0...0.740, "drawer": 0...0.76]), [])
        XCTAssertEqual(tops(lamp, height: 0.3, o, ["desk": 0...0.740, "drawer": 0...0.76], clearance: false), [0.740])
    }

    /// 방에 보이는 기존 가구는 윗면 (대여 옵션 수납장, 지금 보이는 개인 책상도)
    func testSupportsFromRoomObjects() {
        let objs = [
            SceneObject(objectId: "o1", category: "desk", position: Vec3(x: 0, y: 0.4, z: 0), rotation: Rotation(yaw: 0),
                        dimensions: Dimensions(width: 1, height: 0.8, depth: 0.6), ownershipType: "PERSONAL"),
            SceneObject(objectId: "o2", category: "storage", position: Vec3(x: 1, y: 0.5, z: 1), rotation: Rotation(yaw: 90),
                        dimensions: Dimensions(width: 0.8, height: 1.0, depth: 0.4), ownershipType: "RENTAL_OPTION"),
        ]
        let r = room(objects: objs)
        XCTAssertEqual(tops(Rect2D(cx: 0, cz: 0, hx: 0.1, hz: 0.1, yawDeg: 0), height: 0.2, room: r), [0.8])
        let s = CollisionChecker.supports(Rect2D(cx: 1.05, cz: 1.3, hx: 0.1, hz: 0.1, yawDeg: 0), height: 0.2, room: r)
        XCTAssertEqual(s, [CollisionChecker.Support(top: 1.0, id: "o2")])
    }

    /// 저장: 얹힌 가구만 supportedBy 를 쓰고, 숫자 id 로 와도 받는다
    func testPlacementSupportedByCoding() throws {
        let on = Placement(furnitureId: "lamp", position: Vec3(x: 0, y: 0.74, z: 0), rotation: Rotation(yaw: 0),
                           isPlaceable: true, collisions: [], supportedBy: "desk")
        let floor = Placement(furnitureId: "desk", position: Vec3(x: 0, y: 0, z: 0), rotation: Rotation(yaw: 0),
                              isPlaceable: true, collisions: [])
        let obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(PlacementsRequest(placements: [on, floor]))) as? [String: Any]
        let list = obj?["placements"] as? [[String: Any]]
        XCTAssertEqual(list?[0]["supportedBy"] as? String, "desk")
        XCTAssertNil(list?[1]["supportedBy"])
        let json = #"{ "furnitureId": 7, "position": {"x":0,"y":0.74,"z":0}, "rotation": {"yaw":0}, "supportedBy": 12 }"#
        XCTAssertEqual(try JSONDecoder().decode(Placement.self, from: Data(json.utf8)).supportedBy, "12")
        let old = #"{ "furnitureId": "a", "position": {"x":0,"y":0,"z":0}, "rotation": {"yaw":0} }"#
        XCTAssertNil(try JSONDecoder().decode(Placement.self, from: Data(old.utf8)).supportedBy)
    }

    // MARK: - 방 메시에서 찾은 가구 윗면 (가구 목록이 없는 촬영 방, 12.04)

    /// 뷰어가 알려 준 상자는 바닥에서 윗면까지의 기존 가구가 된다. 저장할 받침 id 에서는 빠지고, JSON 은 id 가 scan- 인 것만 받는다
    func testScanSurfaceObjectAndIds() {
        let o = ScanSurface(id: "scan-1", x: 0.5, z: -0.5, yaw: 30, width: 1.2, depth: 2.0, top: 0.52).object(floorY: 0)
        XCTAssertEqual(o?.objectId, "scan-1")
        XCTAssertEqual(o?.position.y ?? 0, 0.26, accuracy: 1e-9)
        XCTAssertEqual(o?.dimensions.height ?? 0, 0.52, accuracy: 1e-9)
        XCTAssertEqual(o?.rotation.yaw, 30)
        XCTAssertEqual(o?.canRemove, false)
        XCTAssertNil(ScanSurface(id: "scan-2", x: 0, z: 0, yaw: 0, width: 1, depth: 1, top: 0.005).object(floorY: 0))
        XCTAssertTrue(ScanSurface.isScan("scan-3"))
        XCTAssertFalse(ScanSurface.isScan("desk"))
        XCTAssertFalse(ScanSurface.isScan(nil))
        XCTAssertNil(ScanSurface.storable("scan-1"))
        XCTAssertEqual(ScanSurface.storable("desk"), "desk")
        XCTAssertNil(ScanSurface.storable(nil))
        XCTAssertEqual(ScanSurface(json: ["id": "scan-1", "x": 1.172, "z": -0.855, "yaw": -31.2, "width": 1.23, "depth": 2.044, "top": -0.934]),
                       ScanSurface(id: "scan-1", x: 1.172, z: -0.855, yaw: -31.2, width: 1.23, depth: 2.044, top: -0.934))
        XCTAssertNil(ScanSurface(json: ["id": "o1", "x": 0.0, "z": 0.0, "width": 1.0, "depth": 1.0, "top": 0.5]))
        XCTAssertNil(ScanSurface(json: ["id": "scan-1", "x": 0.0, "z": 0.0, "width": 0.0, "depth": 1.0, "top": 0.5]))
    }

    /// 뷰어 이벤트: 상자 목록을 읽고 모자란 상자는 버린다
    func testViewerEventScanSurfaces() {
        let boxes: [[String: Any]] = [
            ["id": "scan-1", "x": 1.0, "z": 2.0, "yaw": 10.0, "width": 1.2, "depth": 2.0, "top": 0.5],
            ["id": "scan-2", "x": 0.0],
        ]
        let body: [String: Any] = ["type": "scanSurfaces", "token": 3, "boxes": boxes]
        guard case .scanSurfaces(let list)? = ViewerEvent(body) else { return XCTFail("scanSurfaces 로 읽어야 한다") }
        XCTAssertEqual(list, [ScanSurface(id: "scan-1", x: 1, z: 2, yaw: 10, width: 1.2, depth: 2, top: 0.5)])
    }

    /// 스캔된 침대(윗면 0.52 m)는 얹을 받침이고, 바닥에서 겹치면 기존 가구와 부딪힌다. 그 위에 얹은 것은 부딪히지 않는다.
    /// 가구 자리 찾기도 그 침대를 피한다
    func testScannedSurfaceSupportsAndBlocks() {
        var r = room()
        guard let bedTop = ScanSurface(id: "scan-1", x: 0.5, z: 0, yaw: 0, width: 1.2, depth: 2.0, top: 0.52).object(floorY: 0) else {
            return XCTFail("상자가 있어야 한다")
        }
        r.scanned = [bedTop]
        XCTAssertEqual(r.object("scan-1")?.objectId, "scan-1")
        XCTAssertNil(room().object("scan-1"))
        let lamp = Rect2D(cx: 0.5, cz: 0.3, hx: 0.15, hz: 0.15, yawDeg: 0)
        XCTAssertEqual(CollisionChecker.supports(lamp, height: 0.4, room: r), [CollisionChecker.Support(top: 0.52, id: "scan-1")])
        XCTAssertEqual(CollisionChecker.check(lamp, topY: 0.4, room: r, yRange: 0...0.4).map(\.with), ["scan-1"])
        XCTAssertEqual(CollisionChecker.check(lamp, topY: 0.4, room: r, yRange: 0...0.4).first?.type, "object")
        XCTAssertTrue(CollisionChecker.check(lamp, topY: 0.92, room: r, yRange: 0.52...0.92).isEmpty)
        XCTAssertTrue(CollisionChecker.supports(lamp, height: 0.4, room: room()).isEmpty)
        let desk = Dimensions(width: 1.0, height: 0.75, depth: 0.6)
        guard let fit = CollisionChecker.autoFit(desk, room: r) else { return XCTFail("책상 자리는 있어야 한다") }
        XCTAssertEqual(CollisionChecker.overlap(.furniture(x: fit.x, z: fit.z, yaw: fit.yaw, dims: desk),
                                                .obb(bedTop.position, yaw: 0, dims: bedTop.dimensions)), 0)
    }
}
