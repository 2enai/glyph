import AppKit
import GlyphCore
import Observation
import Security

/// Puts a newer Glyph in the place of this one. Whoever signed this one must have signed that one, too.
/// So nobody else can slip in a program of their own, and macOS keeps the permissions.
@MainActor @Observable
final class Updater {
    enum State: Equatable { case idle, checking, current, downloading(Double), failed(String) }

    enum Failure: LocalizedError {
        case unpacking, signature, version, needsSystem(String), notInApplications
        var errorDescription: String? {
            switch self {
            case .unpacking: L("新版本解压不了，可能是磁盘空间不够")
            case .signature: L("下载的文件不是 Glyph 签名的，没有安装")
            case .version: L("下载的文件不是新版本，没有安装")
            case .needsSystem(let version): L("新版本需要 macOS \(version)")
            case .notInApplications: L("先退出 Glyph，把它移到“应用程序”文件夹，从那里打开再更新")
            }
        }
    }

    private(set) var state = State.idle
    private(set) var newer: Release?
    let version: String

    private let app: URL, source: URL
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var daily: Task<Void, Never>?
    /// False while somebody is talking.
    @ObservationIgnored var isGoodMoment: () -> Bool = { true }
    @ObservationIgnored var onFailure: (String) -> Void = { _ in }
    /// The new one is in place.
    @ObservationIgnored var onReplaced: () -> Void = {}

    /// The checks in `Dev` bring an app and an answer of their own.
    init(app: URL = Bundle.main.bundleURL, source: URL = Release.latest) {
        self.app = app
        self.source = source
        version = Self.info(app, "CFBundleShortVersionString") ?? ""
    }

    /// Without a signature there is no telling where a new version comes from. Such a Glyph shows the page instead.
    @ObservationIgnored private(set) lazy var canReplace = Self.signer(of: app) != nil

    /// For the checks and the pictures in `Dev`.
    func offer(_ release: Release?, _ state: State = .idle) { (newer, self.state) = (release, state) }

    // MARK: Looking

    /// Once a day, and sooner when there was no connection.
    func checkDaily(_ isOn: Bool) {
        daily?.cancel()
        daily = !isOn ? nil : Task { [weak self] in
            while !Task.isCancelled {
                let isDone = await self?.check(quietly: true) ?? true
                try? await Task.sleep(for: .seconds(isDone ? 86_400 : 1_800), tolerance: .seconds(600))
            }
        }
    }

    @discardableResult
    func check(quietly: Bool = false) async -> Bool {
        switch state {
        case .checking, .downloading: return true
        default: break
        }
        if !quietly { state = .checking }
        do {
            let release = try await Release.fetch(from: source)
            // Somebody clicked in the meantime.
            guard work == nil else { return true }
            newer = release.flatMap { $0.isNewer(than: version) ? $0 : nil }
            if !quietly { state = newer == nil ? .current : .idle } else if newer != nil, state == .current { state = .idle }
            return true
        } catch {
            if !quietly, work == nil { state = .failed(error.localizedDescription) }
            return false
        }
    }

    // MARK: Replacing

    static let page = URL(string: "https://github.com/2enai/glyph/releases/latest")!

    func update() {
        guard let newer, work == nil else { return }
        guard let signer = Self.signer(of: app) else { NSWorkspace.shared.open(Self.page); return }
        state = .downloading(0)
        work = Task {
            let downloads = URL.cachesDirectory.appending(path: "com.2en.glyph"), zip = downloads.appending(path: "Glyph-\(newer.version).zip")
            // Nobody comes back for what is here of another version.
            for name in (try? FileManager.default.contentsOfDirectory(atPath: downloads.path)) ?? [] where name.hasPrefix("Glyph-") && !name.hasPrefix(zip.lastPathComponent) {
                try? FileManager.default.removeItem(at: downloads.appending(path: name))
            }
            do {
                // macOS runs a download from a read-only place until it is moved.
                if app.path.contains("/AppTranslocation/") { throw Failure.notInApplications }
                try await newer.download(to: zip) { part in
                    Task { @MainActor in if case .downloading = self.state { self.state = .downloading(part) } }
                }
                let folder = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
                defer { try? FileManager.default.removeItem(at: folder) }
                let fresh = try await Self.unpack(zip, in: folder, version: newer.version, signer: signer)
                while !isGoodMoment() { try await Task.sleep(for: .milliseconds(200)) }
                try Task.checkCancellation()
                _ = try FileManager.default.replaceItemAt(app, withItemAt: fresh, options: .usingNewMetadataOnly)
                try? FileManager.default.removeItem(at: zip)
                onReplaced()
            } catch {
                // What is here of a download stays for the next try. What came out wrong does not.
                if error is Failure { try? FileManager.default.removeItem(at: zip) }
                if Task.isCancelled {
                    state = .idle
                } else {
                    state = .failed(error.localizedDescription)
                    onFailure(error.localizedDescription)
                }
            }
            work = nil
        }
    }

    func cancel() { work?.cancel() }

    @concurrent
    private static func unpack(_ zip: URL, in folder: URL, version: String, signer: SecRequirement) async throws -> URL {
        let ditto = Process()
        ditto.executableURL = URL(filePath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", zip.path, folder.path]
        ditto.standardError = nil
        try ditto.run()
        ditto.waitUntilExit()
        let fresh = folder.appending(path: "Glyph.app", directoryHint: .isDirectory)
        guard ditto.terminationStatus == 0 else { throw Failure.unpacking }
        // A link would be checked at its other end.
        guard try FileManager.default.attributesOfItem(atPath: fresh.path)[.type] as? FileAttributeType == .typeDirectory,
              isSigned(fresh, by: signer) else { throw Failure.signature }
        // An old version is signed as well, but what was wrong with it would be back.
        guard info(fresh, "CFBundleShortVersionString") == version else { throw Failure.version }
        if let needed = info(fresh, "LSMinimumSystemVersion") {
            let parts = needed.split(separator: ".").compactMap { Int($0) } + [0, 0, 0]
            let system = OperatingSystemVersion(majorVersion: parts[0], minorVersion: parts[1], patchVersion: parts[2])
            guard ProcessInfo.processInfo.isOperatingSystemAtLeast(system) else { throw Failure.needsSystem(needed) }
        }
        return fresh
    }

    /// Opens the app again as soon as the process is gone. macOS can need a moment to notice that.
    static func open(_ app: URL, after process: pid_t, _ options: [String] = [], _ arguments: [String] = []) throws {
        let shell = Process()
        shell.executableURL = URL(filePath: "/bin/sh")
        shell.arguments = ["-c", #"while kill -0 "$1" 2>/dev/null; do sleep 0.1; done; shift; for i in 1 2 3 4 5; do /usr/bin/open "$@" && exit; sleep 1; done"#, "sh", "\(process)"] + options + [app.path] + arguments
        try shell.run()
    }

    // MARK: Signatures

    /// What every version by the same developer satisfies, or nil when nobody signed this one.
    nonisolated static func signer(of app: URL) -> SecRequirement? {
        var code: SecStaticCode?, info: CFDictionary?, requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let certificates = (info as? [CFString: Any])?[kSecCodeInfoCertificates] as? [SecCertificate], !certificates.isEmpty,
              SecCodeCopyDesignatedRequirement(code, [], &requirement) == errSecSuccess else { return nil }
        return requirement
    }

    nonisolated static func isSigned(_ app: URL, by signer: SecRequirement) -> Bool {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return false }
        let flags = kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: flags), signer) == errSecSuccess
    }

    /// From the file, because a `Bundle` remembers what it has read.
    nonisolated private static func info(_ app: URL, _ key: String) -> String? {
        NSDictionary(contentsOf: app.appending(path: "Contents/Info.plist"))?[key] as? String
    }
}
