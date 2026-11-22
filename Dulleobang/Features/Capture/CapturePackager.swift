import Foundation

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
