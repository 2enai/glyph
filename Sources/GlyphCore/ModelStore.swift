import CryptoKit
import Foundation

public enum DownloadSource: String, Codable, CaseIterable, Sendable {
    case automatic, huggingFace, modelScope

    func url(_ spec: ModelSpec, _ path: String) -> URL {
        switch self {
        case .modelScope: URL(string: "https://modelscope.cn/models/\(spec.repo)/resolve/master/\(path)")!
        default: URL(string: "https://huggingface.co/\(spec.repo)/resolve/\(spec.revision)/\(path)")!
        }
    }
}

/// Installs models under ~/Library/Application Support/Glyph/Models.
public final class ModelStore: Sendable {
    public enum Failure: LocalizedError {
        case checksum(String), http(Int), stalled, noSpace(needed: Int64, free: Int64)
        public var errorDescription: String? {
            switch self {
            case .checksum(let f): L("\(f) 校验不通过，已删除，请重新下载")
            case .http(let code): L("下载服务器返回错误 \(code)")
            case .stalled: L("下载中断，再点一次会从断点继续")
            case .noSpace(let needed, let free):
                L("磁盘空间不够：还要 \(needed.formatted(.byteCount(style: .file)))，只剩 \(free.formatted(.byteCount(style: .file)))")
            }
        }
    }

    public let root: URL
    public init(root: URL? = nil) {
        self.root = root ?? URL.applicationSupportDirectory.appending(path: "Glyph/Models", directoryHint: .isDirectory)
    }

    public func directory(_ spec: ModelSpec) -> URL { root.appending(path: spec.id, directoryHint: .isDirectory) }
    private func marker(_ spec: ModelSpec) -> URL { directory(spec).appending(path: ".verified") }

    /// Installed means every checksum matched at install time and the sizes still do.
    public func isInstalled(_ spec: ModelSpec) -> Bool {
        guard (try? String(contentsOf: marker(spec), encoding: .utf8)) == spec.revision else { return false }
        return spec.files.allSatisfy { size(directory(spec).appending(path: $0.path)) == $0.size }
    }

    /// How much of it is here already, finished or not.
    public func downloaded(_ spec: ModelSpec) -> Int64 {
        spec.files.reduce(0) { sum, file in
            let target = directory(spec).appending(path: file.path)
            return sum + min(size(target) ?? size(target.appendingPathExtension("partial")) ?? 0, file.size)
        }
    }

    public func remove(_ spec: ModelSpec) throws {
        try FileManager.default.removeItem(at: directory(spec))
    }

    /// Downloads whatever is missing. Safe to cancel and call again: it resumes.
    public func install(
        _ spec: ModelSpec, from source: DownloadSource = .automatic,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let dir = directory(spec)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Better now than after half an hour.
        let needed = spec.totalSize - downloaded(spec)
        if let free = freeSpace(dir), free < needed { throw Failure.noSpace(needed: needed, free: free) }
        var sources = source == .automatic ? await Self.rankSources(spec) : [source]
        var done: Int64 = 0

        for file in spec.files {
            let target = dir.appending(path: file.path)
            if size(target) == file.size, try Self.sha256(target) == file.sha256 {
                done += file.size
                continue
            }
            let partial = dir.appending(path: file.path + ".partial")
            let before = done
            var failures = 0
            while true {
                let had = size(partial) ?? 0
                do {
                    try await Fetcher.fetch(sources[0].url(spec, file.path), to: partial, expected: file.size) {
                        progress(Double(before + $0) / Double(spec.totalSize))
                    }
                    if try Self.sha256(partial) == file.sha256 { break }
                    try? FileManager.default.removeItem(at: partial)
                    throw Failure.checksum(file.path)
                } catch {
                    try Task.checkCancellation()
                    if (error as? CocoaError)?.code == .fileWriteOutOfSpace {
                        // Do not leave the disk full.
                        try? FileManager.default.removeItem(at: partial)
                        throw error
                    }
                    let isDropped = if case Failure.stalled = error { true } else { error is URLError }
                    if isDropped, (size(partial) ?? 0) > had {
                        // Half an hour of downloading survives a bad connection.
                        failures = 0
                    } else if sources.count > 1 {
                        // Same bytes on both hosts, so the other one can continue this file.
                        sources.removeFirst()
                        continue
                    } else {
                        guard isDropped else { throw error }
                        failures += 1
                        guard failures < 5 else { throw Failure.stalled }
                    }
                    try await Task.sleep(for: .seconds(3))
                }
            }
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.moveItem(at: partial, to: target)
            done += file.size
        }
        try spec.revision.write(to: marker(spec), atomically: true, encoding: .utf8)
        progress(1)
    }

    /// Counts what macOS would clear away for it. Only the system disk knows about that.
    private func freeSpace(_ url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        return values?.volumeAvailableCapacity.map { max(Int64($0), values?.volumeAvailableCapacityForImportantUsage ?? 0) }
    }

    private func size(_ url: URL) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
    }

    static func sha256(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try autoreleasepool(invoking: { try handle.read(upToCount: 4 << 20) }), !chunk.isEmpty {
            hash.update(data: chunk)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Pulls a few seconds from both hosts and puts the faster one first.
    static func rankSources(_ spec: ModelSpec) async -> [DownloadSource] {
        guard let big = spec.files.max(by: { $0.size < $1.size }) else { return [.huggingFace] }
        @Sendable func speed(_ source: DownloadSource) async -> Double {
            var request = URLRequest(url: source.url(spec, big.path), timeoutInterval: 6)
            request.setValue("bytes=0-2097151", forHTTPHeaderField: "Range")
            let start = Date()
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 206 else { return 0 }
            return Double(data.count) / Date().timeIntervalSince(start)
        }
        async let hf = speed(.huggingFace), ms = speed(.modelScope)
        let (a, b) = await (hf, ms)
        return a >= b ? [.huggingFace, .modelScope] : [.modelScope, .huggingFace]
    }
}

/// Streams one URL into a file, continuing after whatever is already there.
final class Fetcher: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let file: URL
    private let expected: Int64
    private let report: @Sendable (Int64) -> Void
    private var handle: FileHandle?
    private var written: Int64
    private var lastReport = Date.distantPast
    private var failure: Error?
    private var continuation: CheckedContinuation<Void, Error>?

    static func fetch(_ url: URL, to file: URL, expected: Int64, report: @escaping @Sendable (Int64) -> Void) async throws {
        let existing = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0
        if existing == expected { return }
        if existing > expected { try FileManager.default.removeItem(at: file) }
        let fetcher = Fetcher(file: file, expected: expected, written: existing > expected ? 0 : existing, report: report)
        try await fetcher.run(url)
    }

    private init(file: URL, expected: Int64, written: Int64, report: @escaping @Sendable (Int64) -> Void) {
        self.file = file
        self.expected = expected
        self.written = written
        self.report = report
    }

    private func run(_ url: URL) async throws {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        if written > 0 { request.setValue("bytes=\(written)-", forHTTPHeaderField: "Range") }
        let task = session.dataTask(with: request)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation = $0; task.resume() }
        } onCancel: { task.cancel() }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse) async -> URLSession.ResponseDisposition {
        let code = (response as? HTTPURLResponse)?.statusCode ?? 200  // from a file, in tests
        guard code == 200 || code == 206 else { failure = ModelStore.Failure.http(code); return .cancel }
        do {
            // 200 means the server ignored the range and is sending everything again.
            if code == 200 || !FileManager.default.fileExists(atPath: file.path) {
                written = 0
                guard FileManager.default.createFile(atPath: file.path, contents: nil) else {
                    throw CocoaError(.fileWriteUnknown)
                }
            }
            handle = try FileHandle(forWritingTo: file)
            try handle?.seekToEnd()
            return .allow
        } catch {
            failure = error
            return .cancel
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        do {
            try handle?.write(contentsOf: data)
            written += Int64(data.count)
            if Date().timeIntervalSince(lastReport) > 0.1 { lastReport = Date(); report(written) }
        } catch {
            failure = error
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        try? handle?.close()
        if let error = failure ?? error {
            continuation?.resume(throwing: error)
        } else if written != expected {
            continuation?.resume(throwing: ModelStore.Failure.stalled)
        } else {
            continuation?.resume()
        }
        continuation = nil
    }
}
