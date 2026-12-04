import Foundation
import ImageIO
import UIKit
import Vision

/// 촬영 폴더 → capture.zip. 외부 라이브러리 없이 NSFileCoordinator(.forUploading) 의 내장 zip 기능을 쓴다.
/// zip 안의 구조:  capture/poses.json, capture/meta.json, capture/frames/000000.jpg, capture/depth/…, capture/confidence/…
///                 (LiDAR + RoomPlan 시) capture/roomplan.json, capture/roomplan_structure.json, capture/roomplan.usdz,
///                 capture/furniture_shots.json (가구별 전체 사진 frameId + 사진 속 상자 위치)
///                 (끝낼 때 0.5× 광각을 고른 경우) capture/wide/NNN.jpg, capture/wide_shots.json
enum CapturePackager {
    static func zip(_ captureDir: URL) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            let dest = captureDir.deletingLastPathComponent().appendingPathComponent("capture.zip")
            try? FileManager.default.removeItem(at: dest)
            var coordError: NSError?
            var copyError: Error?
            NSFileCoordinator().coordinate(readingItemAt: captureDir, options: [.forUploading], error: &coordError) { tmpZip in
                do { try FileManager.default.copyItem(at: tmpZip, to: dest) } catch { copyError = error }
            }
            if let e = coordError ?? copyError { throw e }
            return dest
        }.value
    }

    static func sizeMB(_ url: URL) -> Double {
        let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.doubleValue ?? 0
        return bytes / 1_048_576
    }

    /// 업로드가 끝난 촬영 폴더(+zip) 삭제. captureDir = …/<id>/capture
    static func cleanup(_ captureDir: URL) {
        try? FileManager.default.removeItem(at: captureDir.deletingLastPathComponent())
    }
}

/// 기기에 남아 있는 촬영본: Documents/captures/<captureId>/capture/ (+ capture.zip).
/// 오프라인 촬영 · 업로드에 실패한 촬영본이 남는다 (서버에 올린 것은 지운다). 개발용 '저장된 촬영본 올리기'가 쓴다
struct SavedCapture: Identifiable, Hashable {
    let id: String                  // captureId (폴더 이름)
    let folder: URL                 // …/captures/<captureId>
    let kind: String?               // room | furniture (meta.json)
    let createdAt: Date?
    let frameCount: Int?
    let zipMB: Double?              // capture.zip 이 이미 있으면 그 크기

    var captureDir: URL { folder.appendingPathComponent("capture", isDirectory: true) }
    var zipURL: URL { folder.appendingPathComponent("capture.zip") }
    var isFurniture: Bool { kind == "furniture" }

    /// 최근 것부터
    static func list() -> [SavedCapture] {
        let fm = FileManager.default
        guard let folders = try? fm.contentsOfDirectory(at: CaptureRecorder.root, includingPropertiesForKeys: [.contentModificationDateKey]) else {
            return []
        }
        return folders.compactMap { folder -> SavedCapture? in
            let dir = folder.appendingPathComponent("capture", isDirectory: true), zip = folder.appendingPathComponent("capture.zip")
            let hasDir = fm.fileExists(atPath: dir.appendingPathComponent("meta.json").path), hasZip = fm.fileExists(atPath: zip.path)
            guard hasDir || hasZip else { return nil }
            var kind: String?, created: Date?, frames: Int?
            if let data = try? Data(contentsOf: dir.appendingPathComponent("meta.json")),
               let meta = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                kind = meta["kind"] as? String
                frames = (meta["frameCount"] as? NSNumber)?.intValue
                created = (meta["createdAt"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) }
            }
            if created == nil { created = (try? folder.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate }
            return SavedCapture(id: folder.lastPathComponent, folder: folder, kind: kind, createdAt: created, frameCount: frames,
                                zipMB: hasZip ? CapturePackager.sizeMB(zip) : nil)
        }
        .sorted { ($0.createdAt ?? .distantPast) > ($1.createdAt ?? .distantPast) }
    }
}

// MARK: - 촬영 사진으로 매물 대표 사진 (12.04)

/// 공간 촬영본에서 매물 대표 사진 고르기 (12.04, 사용자 요청: 매물 카드에 시험용 그림 대신 실제 방 사진을).
/// 서버는 촬영본에서 사진을 따로 만들지 않아서 앱이 고른다. 흔들리지 않고, 수평에 가깝게 보고(위 15°, 아래 20° 안),
/// 바닥이나 천장만 가득하지 않고, 멀리까지 보이는(LiDAR 깊이 중앙값이 큰) 사진을 먼저 고르고, 이미 고른 사진과 바라보는
/// 방향이 60°(모자라면 35°) 넘게 다른 것만 더한다. 사람이 찍힌 사진은 뺀다(Vision). 폰을 든 방향대로 세워 긴 변 1600 px JPEG
enum CoverPhotos {
    struct Config {
        var maxCount = 5
        var sharpBlurPx = 1.5              // 이보다 흔들리면 점수를 깎는다
        var maxBlurPx = 3.0                // 이보다 흔들린 사진은 쓰지 않는다 (저장 한도와 같음)
        var pitchDeg = -20.0...15.0        // 수평에서 아래(-) 위(+) 몇 도까지
        var maxFloorShare = 0.35
        var maxCeilingShare = 0.3
        var yawGapsDeg = [60.0, 35.0]      // 고른 사진끼리 바라보는 방향 차이 (앞 값으로 다 못 채우면 다음 값으로)
        var maxSide: CGFloat = 1600
    }

    struct Candidate: Equatable {
        let frameId: Int
        let rotation: Int                  // 바로 세우려면 시계 방향으로 돌릴 각도 (0, 90, 180, 270)
        let yawDeg: Double
        let score: Double
    }

    /// 고를 차례 (앞에서부터 사람이 없는 사진을 maxCount 장까지 쓴다). ARKit 없이 테스트할 수 있게 포즈와 깊이 중앙값만 받는다
    static func candidates(_ poses: [PoseRecord], depthMedian: [Int: Double], config: Config = Config()) -> [Candidate] {
        var pool: [Candidate] = []
        for p in poses where p.tracking == "normal" && p.torch != true {
            let T = p.T_wc
            guard T.count == 4, T.allSatisfy({ $0.count == 4 }) else { continue }
            let fwd = SIMD3(-T[0][2], -T[1][2], -T[2][2])                 // 카메라가 보는 쪽 (카메라 -z)
            let pitch = asin(max(-1, min(1, fwd.y))) * 180 / .pi
            guard config.pitchDeg.contains(pitch) else { continue }
            if let f = p.floorShare, f > config.maxFloorShare { continue }
            if let c = p.ceilingShare, c > config.maxCeilingShare { continue }
            let blur = p.blurPx ?? config.sharpBlurPx
            guard blur <= config.maxBlurPx else { continue }
            let yaw = atan2(fwd.x, -fwd.z) * 180 / .pi
            let depth = depthMedian[p.frameId] ?? 1.5
            let score = min(depth, 4) - 0.3 * blur - (blur > config.sharpBlurPx ? 1 : 0)   // 방을 가로질러 볼수록 좋다 (4 m 까지)
            pool.append(Candidate(frameId: p.frameId, rotation: uprightRotation(T), yawDeg: yaw, score: score))
        }
        pool.sort { $0.score > $1.score }
        var out: [Candidate] = []
        for gap in config.yawGapsDeg {
            for c in pool where !out.contains(where: { $0.frameId == c.frameId }) {
                if out.allSatisfy({ yawGap($0.yawDeg, c.yawDeg) >= gap }) { out.append(c) }
            }
        }
        out += pool.filter { c in !out.contains { $0.frameId == c.frameId } }       // 사람이 찍혀 빠질 때 채울 나머지 (점수 순)
        return out
    }

    /// 세계의 위쪽이 사진의 어느 쪽인지로 바로 세울 각도를 정한다 (ARKit 컬러 사진은 늘 센서 방향 그대로 가로로 저장된다)
    static func uprightRotation(_ T: [[Double]]) -> Int {
        let ux = T[1][0], uy = T[1][1]                                    // 세계 위쪽(0, 1, 0)을 카메라 x, y 축에 비춘 값
        if abs(uy) >= abs(ux) { return uy >= 0 ? 0 : 180 }
        return ux < 0 ? 90 : 270                                           // 위쪽이 사진 왼쪽이면 시계 방향 90°
    }

    static func yawGap(_ a: Double, _ b: Double) -> Double {
        let d = abs((a - b).truncatingRemainder(dividingBy: 360))
        return min(d, 360 - d)
    }

    /// 촬영 폴더(poses.json, depth.json, frames/)에서 대표 사진을 dest 에 cover_0.jpg … 로 쓴다. 쓴 파일 (순서대로)
    static func prepare(captureDir: URL, into dest: URL, config: Config = Config()) -> [URL] {
        let dec = JSONDecoder()
        guard let data = try? Data(contentsOf: captureDir.appendingPathComponent("poses.json")),
              let poses = try? dec.decode([PoseRecord].self, from: data) else { return [] }
        var depth: [Int: Double] = [:]
        if let d = try? Data(contentsOf: captureDir.appendingPathComponent("depth.json")),
           let file = try? dec.decode(DepthMedians.self, from: d) {
            for f in file.frames { if let m = f.medianM { depth[f.frameId] = m } }
        }
        let fm = FileManager.default
        try? fm.removeItem(at: dest)
        do { try fm.createDirectory(at: dest, withIntermediateDirectories: true) } catch { return [] }
        var out: [URL] = []
        for c in candidates(poses, depthMedian: depth, config: config) {
            if out.count >= config.maxCount { break }
            let src = captureDir.appendingPathComponent(String(format: "frames/%06d.jpg", c.frameId))
            guard let image = upright(src, rotation: c.rotation, maxSide: config.maxSide), !hasPeople(image),
                  let jpeg = UIImage(cgImage: image).jpegData(compressionQuality: 0.85) else { continue }
            let url = dest.appendingPathComponent("cover_\(out.count).jpg")
            if (try? jpeg.write(to: url)) != nil { out.append(url) }
        }
        return out
    }

    private struct DepthMedians: Decodable {
        struct Frame: Decodable {
            let frameId: Int
            let medianM: Double?
        }
        let frames: [Frame]
    }

    /// 줄여 읽고(긴 변 maxSide) 시계 방향으로 rotation 만큼 돌린다
    static func upright(_ url: URL, rotation: Int, maxSide: CGFloat) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxSide,
              ] as CFDictionary) else { return nil }
        return rotate(image, clockwise: rotation)
    }

    static func rotate(_ image: CGImage, clockwise degrees: Int) -> CGImage? {
        let d = ((degrees % 360) + 360) % 360
        guard d != 0 else { return image }
        let w = image.width, h = image.height
        let (ow, oh) = d == 180 ? (w, h) : (h, w)
        guard let ctx = CGContext(data: nil, width: ow, height: oh, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        switch d {                                                          // CG 좌표는 왼쪽 아래가 원점, y 가 위
        case 90:
            ctx.translateBy(x: 0, y: CGFloat(oh))
            ctx.rotate(by: -.pi / 2)
        case 180:
            ctx.translateBy(x: CGFloat(ow), y: CGFloat(oh))
            ctx.rotate(by: .pi)
        default:
            ctx.translateBy(x: CGFloat(ow), y: 0)
            ctx.rotate(by: .pi / 2)
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    /// 사람이 찍혔는지 (매물 사진에 사람이 나오지 않게)
    static func hasPeople(_ image: CGImage) -> Bool {
        let request = VNDetectHumanRectanglesRequest()
        request.upperBodyOnly = false
        guard (try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])) != nil else { return false }
        return (request.results ?? []).contains { $0.confidence > 0.5 && $0.boundingBox.width * $0.boundingBox.height > 0.01 }
    }

    // MARK: 매물별로 기기에 남겨 두기 (상세 화면의 '매물 사진 바꾸기')

    static func folder(listingId: String) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("CoverPhotos/\(listingId)", isDirectory: true)
    }

    static func saved(listingId: String) -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder(listingId: listingId), includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.lastPathComponent.hasPrefix("cover_") }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    static func clear(listingId: String) {
        try? FileManager.default.removeItem(at: folder(listingId: listingId))
    }
}
