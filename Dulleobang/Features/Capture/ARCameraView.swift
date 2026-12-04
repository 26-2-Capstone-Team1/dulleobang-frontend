import ARKit
import Metal
import SceneKit
import SwiftUI

/// 촬영 화면 카메라 (ARSession 화면).
/// - 방 촬영 (RoomPlan): 촬영을 시작하면 카메라 화면을 파랗게 덮는다. LiDAR 가 본 면은 덮개가 걷히고 흰 그물로 보이며, RoomPlan 이 찾은
///   벽, 문, 창, 가구는 굵은 흰 선으로 그린다 (Polycam 의 공간 촬영처럼, 12.04). RoomCaptureView 를 쓰지 않으므로 RoomPlan 의 안내는
///   촬영 화면 가운데 위 짧은 알림으로 띄운다 (CaptureFlowModel.showRoomPlanTip)
/// - 가구 촬영과 LiDAR 없는 방 촬영: 특징점을 보여 추적이 잘 되는지 볼 수 있게 한다
struct ARCameraView: UIViewRepresentable {
    let session: ARSession
    /// 있으면 RoomPlan 방 촬영 화면 (파란 덮개, 흰 그물, 흰 선). 없으면 특징점만
    var roomPlan: RoomPlanController? = nil
    /// 파란 덮개와 흰 그물, 흰 선을 보인다 (촬영 중과 끝내는 동안)
    var covering = false

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> ARSCNView {
        let v = ARSCNView(frame: .zero)
        v.session = session
        v.automaticallyUpdatesLighting = false
        v.rendersCameraGrain = false
        if let roomPlan {
            v.delegate = context.coordinator
            context.coordinator.install(in: v)
            roomPlan.onOutline = { [weak c = context.coordinator] outline in c?.setOutline(outline) }
        } else {
            v.debugOptions = [.showFeaturePoints]
        }
        return v
    }

    func updateUIView(_ uiView: ARSCNView, context: Context) {
        if roomPlan != nil { context.coordinator.setCovering(covering) }
    }

    static func dismantleUIView(_ uiView: ARSCNView, coordinator: Coordinator) {
        uiView.delegate = nil
    }

    /// 일반 촬영 설정: 월드 트래킹 + (가능하면) LiDAR sceneDepth
    static func run(_ session: ARSession) {
        let config = ARWorldTrackingConfiguration()
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            config.frameSemantics.insert(.sceneDepth)
        }
        config.planeDetection = [.horizontal, .vertical]
        config.isAutoFocusEnabled = true
        session.run(config, options: [.resetTracking, .removeExistingAnchors])
    }
}

extension ARCameraView {
    /// 파란 덮개, 흰 그물, 흰 선을 그리는 SceneKit 장면.
    /// 덮개는 카메라에 붙인 큰 판(앞 8 m)이고 깊이 버퍼를 읽는다. 흰 그물(ARMeshAnchor)이 먼저 그려지며 깊이를 쓰므로, 그물이 있는 곳
    /// (LiDAR 가 본 면)에서만 덮개가 가려져 카메라가 보인다. 흰 선은 맨 나중에 깊이와 상관없이 그려 늘 보인다
    final class Coordinator: NSObject, ARSCNViewDelegate {
        static let coverAlpha: CGFloat = 0.62           // 덮개 진하기 (아래 카메라가 비친다)
        static let meshFillAlpha: CGFloat = 0.16        // 흰 그물 면
        static let meshLineAlpha: CGFloat = 0.5         // 흰 그물 선
        static let wallLineWidth: Float = 0.01          // 벽, 문, 창 흰 선 굵기 (m)
        static let objectLineWidth: Float = 0.005       // 가구 상자 선 굵기 (m). 가까이 다가가도 화면을 덮지 않게 벽보다 가늘다
        static let coverDistance: Float = 8             // 덮개 판까지 거리 (m). LiDAR 는 5 m 안쪽만 보므로 그물은 늘 이보다 가깝다
        static let meshLineLift: Float = 0.004          // 그물 선을 면보다 이만큼 (m) 앞으로 띄워 면에 가려 깜빡이지 않게 한다
        /// 덮개를 띄운 뒤 추적이 normal 이 되고 이만큼 (초) 지나도 그물이 하나도 오지 않으면 덮개를 걷는다 (그물을 켜지 못한 경우 화면이
        /// 계속 파랗지 않게). 나중에라도 그물이 오면 덮개를 다시 띄운다 (12.04 녹화: 카메라가 늦게 켜져 덮개를 걷은 뒤 끝까지 안 돌아왔다)
        static let meshWaitS: CFTimeInterval = 6
        static let meshName = "scanMesh"

        private weak var view: ARSCNView?
        private let cover = SCNNode()
        private let outline = SCNNode()                // 아래 둘을 묶는다
        private let wallLines = SCNNode()
        private let objectLines = SCNNode()
        private let fill: SCNMaterial
        private let wire: SCNMaterial
        private let line: SCNMaterial
        private let objectLine: SCNMaterial

        // 메인 스레드(setCovering)와 렌더 스레드(그물 갱신)가 함께 본다
        private let lock = NSLock()
        private var covering = false
        private var normalSince: CFTimeInterval?       // 덮개를 띄운 뒤 추적이 처음 normal 이 된 때 (그물을 기다리는 시간을 여기서부터 잰다)
        private var sawMesh = false                    // 덮개를 띄운 뒤 그물이 왔는지
        private var gaveUp = false                     // 그물이 오지 않아 덮개를 걷었는지

        override init() {
            fill = SCNMaterial()
            fill.lightingModel = .constant
            fill.diffuse.contents = UIColor.white.withAlphaComponent(Self.meshFillAlpha)
            fill.isDoubleSided = true
            fill.writesToDepthBuffer = true            // 덮개를 가리는 깊이
            fill.readsFromDepthBuffer = true
            wire = SCNMaterial()
            wire.lightingModel = .constant
            wire.fillMode = .lines
            wire.diffuse.contents = UIColor.white.withAlphaComponent(Self.meshLineAlpha)
            wire.isDoubleSided = true
            wire.writesToDepthBuffer = false
            wire.readsFromDepthBuffer = true
            line = SCNMaterial()
            line.lightingModel = .constant
            line.diffuse.contents = UIColor.white.withAlphaComponent(0.95)
            line.isDoubleSided = true
            line.writesToDepthBuffer = true
            line.readsFromDepthBuffer = false          // 가구 뒤의 벽 선도 보인다
            objectLine = line.copy() as! SCNMaterial
            objectLine.diffuse.contents = UIColor.white.withAlphaComponent(0.75)
            super.init()

            let plane = SCNPlane(width: 60, height: 60)
            let m = SCNMaterial()
            m.lightingModel = .constant
            m.diffuse.contents = UIColor(DB.scanCover).withAlphaComponent(Self.coverAlpha)
            m.isDoubleSided = true
            m.writesToDepthBuffer = false
            m.readsFromDepthBuffer = true              // 흰 그물(가까운 면)이 있는 곳은 그려지지 않는다
            plane.materials = [m]
            cover.geometry = plane
            cover.simdPosition = SIMD3<Float>(0, 0, -Self.coverDistance)
            cover.renderingOrder = 100                 // 그물(-20, -10) 다음, 흰 선(200) 전
            cover.opacity = 0
            cover.isHidden = true
            wallLines.renderingOrder = 200
            objectLines.renderingOrder = 200
            outline.addChildNode(wallLines)
            outline.addChildNode(objectLines)
            outline.isHidden = true
        }

        func install(in view: ARSCNView) {
            self.view = view
            view.scene.rootNode.addChildNode(outline)
            view.pointOfView?.addChildNode(cover)
        }

        /// 촬영을 시작하면 덮개를 천천히 띄우고(지난 촬영의 흰 선은 지운다), 끝나면 걷는다. 메인 스레드
        func setCovering(_ on: Bool) {
            lock.lock()
            let changed = covering != on
            covering = on
            if changed, on {
                normalSince = nil
                sawMesh = false
                gaveUp = false
            }
            lock.unlock()
            guard changed else { return }
            if on {
                wallLines.geometry = nil
                objectLines.geometry = nil
                cover.isHidden = false
            }
            outline.isHidden = !on
            fade(cover, to: on ? 1 : 0, duration: on ? 0.8 : 0.3)
            view?.scene.rootNode.enumerateChildNodes { node, _ in
                if node.name == Self.meshName { node.isHidden = !on }
            }
        }

        /// RoomPlan 이 찾은 벽, 문, 창, 가구의 흰 선 (월드 좌표). 메인 스레드
        func setOutline(_ outline: RoomPlanExport.Outline) {
            lock.lock()
            let on = covering
            lock.unlock()
            guard on else { return }
            let walls = Self.bars(outline.walls, width: Self.wallLineWidth)
            walls?.materials = [line]
            wallLines.geometry = walls
            let objects = Self.bars(outline.objects, width: Self.objectLineWidth)
            objects?.materials = [objectLine]
            objectLines.geometry = objects
        }

        private func fade(_ node: SCNNode, to opacity: CGFloat, duration: CFTimeInterval) {
            SCNTransaction.begin()
            SCNTransaction.animationDuration = duration
            SCNTransaction.completionBlock = { [weak self, weak node] in
                guard let self, let node, opacity == 0 else { return }
                self.lock.lock()
                let showing = self.covering && !self.gaveUp
                self.lock.unlock()
                if !showing { node.isHidden = true }
            }
            node.opacity = opacity
            SCNTransaction.commit()
        }

        // MARK: ARSCNViewDelegate (렌더 스레드)

        func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
            if let pov = renderer.pointOfView, cover.parent !== pov { pov.addChildNode(cover) }
            var tracking = false
            if case .normal? = (renderer as? ARSCNView)?.session.currentFrame?.camera.trackingState { tracking = true }
            let now = CACurrentMediaTime()
            lock.lock()
            if covering, tracking, normalSince == nil { normalSince = now }
            let stale = covering && !sawMesh && !gaveUp && now - (normalSince ?? now) > Self.meshWaitS
            if stale { gaveUp = true }
            lock.unlock()
            if stale { fade(cover, to: 0, duration: 0.6) }
        }

        func renderer(_ renderer: SCNSceneRenderer, nodeFor anchor: ARAnchor) -> SCNNode? {
            guard let mesh = anchor as? ARMeshAnchor else { return nil }
            let node = SCNNode()
            node.name = Self.meshName
            node.renderingOrder = -20
            let lines = SCNNode()
            lines.renderingOrder = -10
            node.addChildNode(lines)
            apply(mesh.geometry, to: node)
            return node
        }

        func renderer(_ renderer: SCNSceneRenderer, didUpdate node: SCNNode, for anchor: ARAnchor) {
            guard let mesh = anchor as? ARMeshAnchor else { return }
            apply(mesh.geometry, to: node)
        }

        private func apply(_ geometry: ARMeshGeometry, to node: SCNNode) {
            guard let built = Self.meshGeometries(geometry, lift: Self.meshLineLift) else { return }
            built.fill.materials = [fill]
            built.lines.materials = [wire]
            node.geometry = built.fill
            node.childNodes.first?.geometry = built.lines
            lock.lock()
            sawMesh = true
            let on = covering
            let revive = on && gaveUp                  // 그물이 늦게 왔다: 걷었던 덮개를 다시 띄운다
            if revive { gaveUp = false }
            lock.unlock()
            node.isHidden = !on
            if revive {
                cover.isHidden = false
                fade(cover, to: 1, duration: 0.8)
            }
        }

        /// ARMeshGeometry → (흰 면, 흰 선). 선은 정점을 법선 쪽으로 lift (m) 만큼 띄운 같은 삼각형이다 (fillMode .lines)
        static func meshGeometries(_ g: ARMeshGeometry, lift: Float) -> (fill: SCNGeometry, lines: SCNGeometry)? {
            let vs = g.vertices, ns = g.normals, fs = g.faces
            guard vs.count > 0, fs.count > 0, vs.format == .float3, ns.format == .float3, ns.count == vs.count,
                  fs.indexCountPerPrimitive == 3 else { return nil }
            let vBase = vs.buffer.contents().advanced(by: vs.offset)
            let nBase = ns.buffer.contents().advanced(by: ns.offset)
            var packed = [Float](repeating: 0, count: vs.count * 3)
            var lifted = [Float](repeating: 0, count: vs.count * 3)
            for i in 0..<vs.count {
                let p = vBase.advanced(by: i * vs.stride).assumingMemoryBound(to: Float.self)
                let n = nBase.advanced(by: i * ns.stride).assumingMemoryBound(to: Float.self)
                for k in 0..<3 {
                    packed[i * 3 + k] = p[k]
                    lifted[i * 3 + k] = p[k] + n[k] * lift
                }
            }
            let indices = Data(bytes: fs.buffer.contents(), count: fs.count * fs.indexCountPerPrimitive * fs.bytesPerIndex)
            func source(_ values: [Float]) -> SCNGeometrySource {
                let data = values.withUnsafeBufferPointer { Data(buffer: $0) }
                return SCNGeometrySource(data: data, semantic: .vertex, vectorCount: vs.count, usesFloatComponents: true,
                                         componentsPerVector: 3, bytesPerComponent: MemoryLayout<Float>.size,
                                         dataOffset: 0, dataStride: MemoryLayout<Float>.size * 3)
            }
            func element() -> SCNGeometryElement {
                SCNGeometryElement(data: indices, primitiveType: .triangles, primitiveCount: fs.count,
                                   bytesPerIndex: fs.bytesPerIndex)
            }
            return (SCNGeometry(sources: [source(packed)], elements: [element()]),
                    SCNGeometry(sources: [source(lifted)], elements: [element()]))
        }

        /// 선분(점 두 개씩)마다 굵기 width (m) 의 네모 막대. 한 도형으로 묶어 한 번에 그린다. 끝을 굵기 절반만큼 늘여 모서리가 맞물린다
        static func bars(_ points: [SIMD3<Float>], width: Float) -> SCNGeometry? {
            var vertices: [SCNVector3] = []
            var indices: [UInt32] = []
            let h = width / 2
            var i = 0
            while i + 1 < points.count {
                let a = points[i], b = points[i + 1]
                i += 2
                let d = b - a
                let length = simd_length(d)
                guard length > 0.001 else { continue }
                let dir = d / length
                let helper: SIMD3<Float> = abs(dir.y) < 0.9 ? SIMD3<Float>(0, 1, 0) : SIMD3<Float>(1, 0, 0)
                let u = simd_normalize(simd_cross(dir, helper)) * h
                let v = simd_normalize(simd_cross(dir, u)) * h
                let offsets: [SIMD3<Float>] = [u + v, u - v, -u - v, v - u]
                let base = UInt32(vertices.count)
                for end in [a - dir * h, b + dir * h] {
                    for o in offsets {
                        let p = end + o
                        vertices.append(SCNVector3(p.x, p.y, p.z))
                    }
                }
                func tri(_ x: UInt32, _ y: UInt32, _ z: UInt32) {
                    indices.append(base + x)
                    indices.append(base + y)
                    indices.append(base + z)
                }
                for k in UInt32(0)..<4 {
                    let k1 = (k + 1) % 4
                    tri(k, k1, 4 + k1)
                    tri(k, 4 + k1, 4 + k)
                }
                tri(0, 1, 2); tri(0, 2, 3); tri(4, 6, 5); tri(4, 7, 6)
            }
            guard !vertices.isEmpty else { return nil }
            return SCNGeometry(sources: [SCNGeometrySource(vertices: vertices)],
                               elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)])
        }
    }
}

// MARK: - 끝내기 전 3D 미리보기

/// 완료를 누른 순간까지 찍은 것 (끝내기 전 3D 미리보기에 그린다). LiDAR 그물, RoomPlan 이 찾은 벽과 가구 선, 사진을 찍은 자리
struct ScanPreviewContent {
    struct Mesh {
        var transform: simd_float4x4                // 그물 조각의 월드 자리 (ARMeshAnchor.transform)
        var vertices: [SIMD3<Float>]
        var normals: [SIMD3<Float>]
        var indices: [UInt32]                       // 삼각형 셋씩. 법선 쪽에서 보아 반시계 (SceneKit 의 앞면)
    }
    var meshes: [Mesh] = []
    var outline = RoomPlanExport.Outline()
    var path: [SIMD3<Float>] = []                   // 사진을 찍은 자리 (찍은 차례)

    var isEmpty: Bool { meshes.isEmpty && outline.isEmpty && path.count < 2 }

    /// 세션의 LiDAR 그물 조각을 복사한다 (그물을 켜지 않았으면 빈 배열)
    static func meshes(from anchors: [ARAnchor]) -> [Mesh] {
        anchors.compactMap { anchor in (anchor as? ARMeshAnchor).flatMap { Self.mesh($0) } }
    }

    static func mesh(_ anchor: ARMeshAnchor) -> Mesh? {
        let g = anchor.geometry
        let vs = g.vertices, ns = g.normals, fs = g.faces
        guard vs.count > 0, fs.count > 0, vs.format == .float3, ns.format == .float3, ns.count == vs.count,
              fs.indexCountPerPrimitive == 3, fs.bytesPerIndex == 4 || fs.bytesPerIndex == 2 else { return nil }
        func points(_ s: ARGeometrySource) -> [SIMD3<Float>] {
            let base = s.buffer.contents().advanced(by: s.offset)
            return (0..<s.count).map { i in
                let p = base.advanced(by: i * s.stride).assumingMemoryBound(to: Float.self)
                return SIMD3<Float>(p[0], p[1], p[2])
            }
        }
        let vertices = points(vs), normals = points(ns)
        let n = fs.count * 3
        let raw = fs.buffer.contents()
        var indices: [UInt32]
        if fs.bytesPerIndex == 4 {
            let p = raw.assumingMemoryBound(to: UInt32.self)
            indices = (0..<n).map { p[$0] }
        } else {
            let p = raw.assumingMemoryBound(to: UInt16.self)
            indices = (0..<n).map { UInt32(p[$0]) }
        }
        orientTriangles(&indices, vertices: vertices, normals: normals)
        return Mesh(transform: anchor.transform, vertices: vertices, normals: normals, indices: indices)
    }

    /// 삼각형마다 꼭짓점 법선 쪽에서 보아 반시계가 되게 감는 방향을 맞춘다. 그러면 뒷면을 그리지 않을 때 위에서 본 천장과 카메라 쪽
    /// 벽의 바깥 면이 사라져 방 안이 보인다 (인형 집처럼)
    static func orientTriangles(_ indices: inout [UInt32], vertices: [SIMD3<Float>], normals: [SIMD3<Float>]) {
        var t = 0
        while t + 2 < indices.count {
            let a = Int(indices[t]), b = Int(indices[t + 1]), c = Int(indices[t + 2])
            if a < vertices.count, b < vertices.count, c < vertices.count, a < normals.count, b < normals.count, c < normals.count {
                let face = simd_cross(vertices[b] - vertices[a], vertices[c] - vertices[a])
                var n = normals[a]
                n += normals[b]
                n += normals[c]
                if simd_dot(face, n) < 0 { indices.swapAt(t + 1, t + 2) }
            }
            t += 3
        }
    }

    /// 그릴 것 전체의 범위 (월드 좌표). 그물이 있으면 그물로, 없으면 선과 사진 자리로
    var bounds: (min: SIMD3<Float>, max: SIMD3<Float>)? {
        var lo = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var hi = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        var any = false
        func add(_ p: SIMD3<Float>) {
            lo = simd_min(lo, p)
            hi = simd_max(hi, p)
            any = true
        }
        for m in meshes {
            for v in m.vertices {
                let w = m.transform * SIMD4<Float>(v.x, v.y, v.z, 1)
                add(SIMD3<Float>(w.x, w.y, w.z))
            }
        }
        if !any {
            for p in outline.walls + outline.objects + path { add(p) }
        }
        guard any else { return nil }
        return (min: lo, max: hi)
    }
}

/// 끝내기 전 3D 미리보기 (Polycam 이 처리 전에 보여 주는 미리보기처럼). LiDAR 그물은 회색 점토처럼, RoomPlan 이 찾은 벽은 흰 선,
/// 가구는 가는 흰 선, 사진을 찍은 자리는 초록 선으로 그린다. 위에서 비스듬히 내려다보며 시작하고, 손가락으로 돌리고 벌려 볼 수 있다
struct ScanPreviewView: UIViewRepresentable {
    let content: ScanPreviewContent

    func makeUIView(context: Context) -> SCNView {
        let v = SCNView(frame: .zero)
        v.backgroundColor = UIColor(DB.night)
        v.antialiasingMode = .multisampling4X
        let built = Self.scene(for: content)
        v.scene = built.scene
        v.pointOfView = built.camera
        v.allowsCameraControl = true
        v.defaultCameraController.interactionMode = .orbitTurntable
        v.defaultCameraController.target = SCNVector3(built.target.x, built.target.y, built.target.z)
        v.isAccessibilityElement = true
        v.accessibilityLabel = "지금까지 찍은 방 3D 미리보기"
        v.accessibilityHint = "손가락으로 밀면 돌아가요"
        return v
    }

    func updateUIView(_ uiView: SCNView, context: Context) {}

    static func scene(for c: ScanPreviewContent) -> (scene: SCNScene, camera: SCNNode, target: SIMD3<Float>) {
        let scene = SCNScene()
        let clay = SCNMaterial()
        clay.lightingModel = .lambert
        clay.diffuse.contents = UIColor(white: 0.86, alpha: 1)
        clay.isDoubleSided = false                 // 뒷면(위에서 본 천장, 카메라 쪽 벽의 바깥)은 그리지 않는다
        for m in c.meshes {
            let g = SCNGeometry(sources: [SCNGeometrySource(vertices: m.vertices.map { SCNVector3($0.x, $0.y, $0.z) }),
                                          SCNGeometrySource(normals: m.normals.map { SCNVector3($0.x, $0.y, $0.z) })],
                                elements: [SCNGeometryElement(indices: m.indices, primitiveType: .triangles)])
            g.materials = [clay]
            let node = SCNNode(geometry: g)
            node.simdTransform = m.transform
            scene.rootNode.addChildNode(node)
        }
        func lines(_ points: [SIMD3<Float>], width: Float, color: UIColor) {
            guard let g = ARCameraView.Coordinator.bars(points, width: width) else { return }
            let m = SCNMaterial()
            m.lightingModel = .constant
            m.diffuse.contents = color
            m.isDoubleSided = true
            g.materials = [m]
            scene.rootNode.addChildNode(SCNNode(geometry: g))
        }
        lines(c.outline.walls, width: 0.02, color: .white)
        lines(c.outline.objects, width: 0.012, color: UIColor.white.withAlphaComponent(0.8))
        var walk: [SIMD3<Float>] = []
        for i in c.path.indices.dropFirst() { walk += [c.path[i - 1], c.path[i]] }
        lines(walk, width: 0.025, color: UIColor(DB.accent))

        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 350
        scene.rootNode.addChildNode(ambient)
        let sun = SCNNode()
        sun.light = SCNLight()
        sun.light?.type = .directional
        sun.light?.intensity = 800
        sun.simdEulerAngles = SIMD3<Float>(-1.0, 0.6, 0)         // 위에서 비스듬히
        scene.rootNode.addChildNode(sun)

        let b = c.bounds ?? (min: SIMD3<Float>(-1, 0, -1), max: SIMD3<Float>(1, 2, 1))
        let center = (b.min + b.max) / 2
        let size = max(b.max.x - b.min.x, b.max.z - b.min.z, 2)
        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.camera?.fieldOfView = 50
        camera.camera?.zNear = 0.05
        camera.camera?.zFar = 200
        camera.simdPosition = center + SIMD3<Float>(0, size * 1.1, size * 0.8)
        camera.simdLook(at: center)
        scene.rootNode.addChildNode(camera)
        return (scene, camera, center)
    }
}
