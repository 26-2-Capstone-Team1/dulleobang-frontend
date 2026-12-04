import CryptoKit
import Foundation
import Network

/// 서버의 3D 파일(방 메시 GLB · 가구 GLB · PLY)을 Caches/viewer-assets 에 내려받고, 뷰어가 읽을 dulleobang://app/assets/… URL 을 돌려준다.
/// 같은 URI 는 한 번만 받는다 (pre-signed URL 처럼 쿼리가 바뀌는 경우를 위해 쿼리는 키에서 제외).
/// 기기 안의 파일(데모 데이터 · 불러온 AI 결과)은 내려받지 않고 캐시 폴더에 이어 붙이기만 한다.
enum AssetCache {
    static let dir: URL = {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("viewer-assets", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    private static let knownExt: Set<String> = ["ply", "splat", "ksplat", "spz", "glb", "gltf", "obj"]

    /// downloading: 이 기기에 없어 서버에서 내려받기 시작할 때 한 번 (이미 있거나 기기 안의 파일이면 부르지 않는다)
    static func viewerURL(for uri: String, defaultExt: String,
                          progress: (@Sendable (Double) -> Void)? = nil,
                          downloading: (@Sendable () -> Void)? = nil) async throws -> String {
        var uri = uri
        if uri.hasPrefix(AssetRef.scheme) {                 // 서버가 AssetRef 에 url 을 안 준 파일 → 다운로드 주소를 받아서
            uri = try await AssetAPI.downloadURL(fileId: String(uri.dropFirst(AssetRef.scheme.count)))
        }
        guard let remote = AssetURL.resolve(uri) else { throw URLError(.badURL) }
        var keyComps = URLComponents(url: remote, resolvingAgainstBaseURL: false)
        keyComps?.query = nil
        var key = keyComps?.string ?? remote.absoluteString
        let fm = FileManager.default
        if remote.isFileURL {                               // 같은 경로의 파일이 바뀌면 새로 잇도록 크기 · 수정 시각을 키에 넣는다
            let attrs = try fm.attributesOfItem(atPath: remote.path)
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            let modified = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            key += "|\(size)|\(Int(modified))"
        }
        let hash = SHA256.hash(data: Data(key.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        let ext = knownExt.contains(remote.pathExtension.lowercased()) ? remote.pathExtension.lowercased() : defaultExt
        let name = "\(hash).\(ext)"
        let local = dir.appendingPathComponent(name)
        if !fm.fileExists(atPath: local.path) {
            if remote.isFileURL {
                do { try fm.linkItem(at: remote, to: local) }           // 같은 저장소면 복사 없이 이어 붙인다
                catch { try fm.copyItem(at: remote, to: local) }
                progress?(1)
            } else {
                downloading?()
                // 상세 화면이 미리 받는 중에 뷰어를 열면 같은 받기에 붙는다 (같은 파일을 두 번 받거나, 한쪽이 받아 둔 파일을 다른 쪽이 지우지 않게)
                try await SharedDownloads.shared.run(name, progress: progress) { report in
                    if FileManager.default.fileExists(atPath: local.path) { return }
                    try await APIClient.shared.download(remote, to: local, progress: report)
                }
            }
        }
        return ViewerAssetHandler.assetURL(name)
    }

    /// 작은 JSON 파일(거울 mirror.json 등)을 같은 방식으로 받아 내용을 돌려준다
    static func data(for uri: String) async throws -> Data {
        let url = try await viewerURL(for: uri, defaultExt: "json")
        return try Data(contentsOf: dir.appendingPathComponent((url as NSString).lastPathComponent))
    }

    /// 기기 안의 3D 파일(파일 앱 · AirDrop 으로 받은 room.glb 등)을 캐시에 복사하고 뷰어 URL 을 돌려준다.
    /// 같은 이름 · 같은 크기의 파일은 다시 복사하지 않는다
    static func importLocal(_ file: URL) throws -> String {
        let fm = FileManager.default
        let size = ((try? fm.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.int64Value ?? 0
        let key = "local|\(file.lastPathComponent)|\(size)"
        let hash = SHA256.hash(data: Data(key.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        let ext = knownExt.contains(file.pathExtension.lowercased()) ? file.pathExtension.lowercased() : "glb"
        let name = "\(hash).\(ext)"
        let local = dir.appendingPathComponent(name)
        if !fm.fileExists(atPath: local.path) { try fm.copyItem(at: file, to: local) }
        return ViewerAssetHandler.assetURL(name)
    }

    static func clear() {
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    static var sizeMB: Double {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        let bytes = files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        return Double(bytes) / 1_048_576
    }
}

// MARK: - 같은 파일 함께 받기 (12.04)

/// 같은 파일을 여러 곳(상세 화면의 3D 미리 받기, 뷰어)이 함께 받으려 하면 한 번만 받고 진행률을 모두에게 알린다.
/// 기다리는 쪽이 모두 그만두면(화면을 닫음) graceSeconds 동안 기다렸다가 그때도 아무도 없으면 받기를 멈춘다.
/// 상세 화면에서 뷰어를 여는 사이에 상세 화면의 기다림이 먼저 끝나도 받던 것을 버리지 않게
final class SharedDownloads: @unchecked Sendable {
    static let shared = SharedDownloads()

    private final class Job: @unchecked Sendable {
        var task: Task<Void, Error>?
        var waiters: Set<Int> = []
        var listeners: [Int: @Sendable (Double) -> Void] = [:]
        var last: Double?
    }

    let graceSeconds: Double
    private let lock = NSLock()
    private var jobs: [String: Job] = [:]
    private var serial = 0

    init(graceSeconds: Double = 3) { self.graceSeconds = graceSeconds }

    /// key 로 받는 중인 일이 있으면 거기에 붙고, 없으면 work 를 시작한다. work 가 report 로 알린 진행률(0…1)은 붙은 모두가 받는다.
    /// 일이 끝나면(성공, 실패, 멈춤) 다음 부름은 새로 시작한다
    func run(_ key: String, progress: (@Sendable (Double) -> Void)? = nil,
             work: @escaping @Sendable (_ report: @escaping @Sendable (Double) -> Void) async throws -> Void) async throws {
        let (job, id, last) = lock.withLock { () -> (Job, Int, Double?) in
            serial += 1
            let job: Job
            if let running = jobs[key] {
                job = running
            } else {
                job = Job()
                jobs[key] = job
                job.task = Task.detached(priority: .userInitiated) { [self] in
                    defer { finish(key, job) }
                    try await work { p in self.report(job, p) }
                }
            }
            job.waiters.insert(serial)
            if let progress { job.listeners[serial] = progress }
            return (job, serial, job.last)
        }
        if let progress, let last { progress(last) }
        guard let task = lock.withLock({ job.task }) else { return }
        defer { leave(key, job, id, cancelled: false) }
        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            self.leave(key, job, id, cancelled: true)
        }
    }

    /// 받는 중인 일 수 (테스트용)
    var activeCount: Int { lock.withLock { jobs.count } }

    private func report(_ job: Job, _ p: Double) {
        let listeners = lock.withLock { () -> [@Sendable (Double) -> Void] in
            job.last = p
            return Array(job.listeners.values)
        }
        for l in listeners { l(p) }
    }

    private func finish(_ key: String, _ job: Job) {
        lock.withLock { if jobs[key] === job { jobs[key] = nil } }
    }

    /// 기다리던 쪽 하나가 빠진다. 그만둔 것(cancelled)이고 남은 쪽이 없으면, 잠깐 뒤에도 아무도 없을 때 일을 멈춘다
    private func leave(_ key: String, _ job: Job, _ id: Int, cancelled: Bool) {
        let idle = lock.withLock { () -> Bool in
            guard job.waiters.remove(id) != nil else { return false }
            job.listeners[id] = nil
            return cancelled && job.waiters.isEmpty
        }
        guard idle else { return }
        let grace = graceSeconds
        Task.detached { [self] in
            try? await Task.sleep(for: .seconds(grace))
            let task = lock.withLock { () -> Task<Void, Error>? in
                guard job.waiters.isEmpty, jobs[key] === job else { return nil }
                jobs[key] = nil
                return job.task
            }
            task?.cancel()
        }
    }
}

// MARK: - 연결 종류 (12.04)

/// 지금 연결이 Wi-Fi 처럼 데이터 걱정이 없는지 (셀룰러, 개인용 핫스팟, 저데이터 모드가 아님). 3D 미리 받기에만 쓴다
enum NetworkCost {
    static func isUnmetered(timeout: Double = 2) async -> Bool {
        await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            let monitor = NWPathMonitor()
            let once = Once()
            let finish: @Sendable (Bool) -> Void = { ok in
                guard once.take() else { return }
                monitor.cancel()
                cont.resume(returning: ok)
            }
            monitor.pathUpdateHandler = { path in
                finish(path.status == .satisfied && !path.isExpensive && !path.isConstrained)
            }
            monitor.start(queue: .global(qos: .utility))
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) { finish(false) }
        }
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func take() -> Bool { lock.withLock { defer { done = true }; return !done } }
    }
}

// MARK: - 3D 미리 받기 (12.04)

/// 매물 상세에서 3D 를 미리 받아 둔다 (사용자 요청: 3D 를 준비하는 동안 사진 자리에 방 미리보기 영상, 그 사이 받아 두어 바로 열리게).
/// 뷰어가 처음 여는 것과 같은 방 파일(폰용 메시, 대체 메시, 3DGS, 점 순서. SpaceViewerModel.load 와 같다)과 따로 온 가구 모델을
/// 같은 캐시에 받는다. 받아 둔 파일은 건너뛰고, 실제로 받는 동안에만 progress(0…1)를 부른다.
/// Wi-Fi 가 아니거나 저데이터 모드면 받지 않는다 (그때는 전처럼 뷰어를 열 때 받는다)
enum SpacePrefetch {
    /// 뷰어가 처음 받는 방 파일 (주소, 주소에 확장자가 없을 때 붙일 확장자)
    static func roomFile(_ space: SpaceResponse) -> (uri: String, ext: String)? {
        let hasPoints = space.threeDgsUri != nil || space.pointsUri != nil
        if let m = SpaceViewerModel.pickMesh(space.phoneMeshCandidates, failed: [], hasPoints: hasPoints).mesh { return (m, "glb") }
        if let s = space.threeDgsUri { return (s, "ply") }
        if let p = space.pointsUri { return (p, "ply") }
        return nil
    }

    /// 다 받았으면(이미 있었어도) true
    @discardableResult
    static func run(_ space: SpaceResponse, progress: @escaping @Sendable (Double) -> Void) async -> Bool {
        guard let room = roomFile(space), await NetworkCost.isUnmetered() else { return false }
        let models = space.objects.compactMap(\.modelUri)
        let roomShare = models.isEmpty ? 1.0 : 0.85
        // 서버에서 실제로 받기 시작한 뒤에만 알린다. 이미 받아 둔 파일, 기기 안의 파일(데모 데이터는 이어 붙이기만 하고
        // 바로 1 을 알린다)로는 '3D 준비 중'이 잠깐 깜빡이지 않게. 크기를 모르는 파일도 받기 시작하면 바로 0 을 알린다
        let started = Latch()
        do {
            _ = try await AssetCache.viewerURL(for: room.uri, defaultExt: room.ext,
                                               progress: { p in if started.isSet { progress(p * roomShare) } },
                                               downloading: { started.set(); progress(0) })
        } catch {
            return false
        }
        for (i, uri) in models.enumerated() {
            if Task.isCancelled { return false }
            let from = roomShare + (1 - roomShare) * Double(i) / Double(models.count)
            let share = (1 - roomShare) / Double(models.count)
            _ = try? await AssetCache.viewerURL(for: uri, defaultExt: "glb",
                                                progress: { p in if started.isSet { progress(from + share * p) } },
                                                downloading: { started.set(); progress(from) })
        }
        return !Task.isCancelled
    }

    private final class Latch: @unchecked Sendable {
        private let lock = NSLock()
        private var on = false
        func set() { lock.withLock { on = true } }
        var isSet: Bool { lock.withLock { on } }
    }
}
