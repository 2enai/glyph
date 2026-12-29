import Foundation

/// The newest version on GitHub.
public struct Release: Equatable, Sendable {
    public let version: String
    public let zip: URL
    public let size: Int64

    public static let latest = URL(string: "https://api.github.com/repos/2enai/glyph/releases/latest")!

    /// What GitHub answers. A release without the app in it is none.
    public init?(_ json: Data) {
        struct Answer: Decodable {
            struct Asset: Decodable { let name: String, size: Int64, browser_download_url: URL }
            let tag_name: String, assets: [Asset]
        }
        guard let answer = try? JSONDecoder().decode(Answer.self, from: json), answer.tag_name.hasPrefix("v") else { return nil }
        version = String(answer.tag_name.dropFirst())
        // It becomes part of a file name.
        guard Self.numbers(version) != nil, let app = answer.assets.first(where: { [version] in $0.name == "Glyph-\(version).zip" }) else { return nil }
        zip = app.browser_download_url
        size = app.size
    }

    /// Nil when there is no release that can be read.
    public static func fetch(from url: URL = latest) async throws -> Release? {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: URLRequest(url: url, timeoutInterval: 20))
        if let code = (response as? HTTPURLResponse)?.statusCode, code != 200 { throw ModelStore.Failure.http(code) }
        return Release(data)
    }

    /// Continues what is there already. Who signed it is for the app to check.
    public func download(to file: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        var tries = 0
        while true {
            let had = Self.size(file)
            do {
                return try await Fetcher.fetch(zip, to: file, expected: size) { [size] in progress(Double($0) / Double(size)) }
            } catch {
                try Task.checkCancellation()
                let isDropped = if case ModelStore.Failure.stalled = error { true } else { error is URLError }
                guard isDropped else { throw error }
                // A line that drops all the time still gets there.
                tries = Self.size(file) > had ? 0 : tries + 1
                guard tries < 5 else { throw ModelStore.Failure.stalled }
                try await Task.sleep(for: .seconds(2))
            }
        }
    }

    private static func size(_ file: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0
    }

    public func isNewer(than other: String) -> Bool { Self.isNewer(version, than: other) }

    public static func isNewer(_ version: String, than other: String) -> Bool {
        guard var a = numbers(version), var b = numbers(other) else { return false }
        while a.count < b.count { a.append(0) }
        while b.count < a.count { b.append(0) }
        return b.lexicographicallyPrecedes(a)
    }

    private static func numbers(_ version: String) -> [Int]? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { $0.allSatisfy { ("0"..."9").contains($0) } ? Int($0) : nil }
        return numbers.count == parts.count ? numbers : nil
    }
}
