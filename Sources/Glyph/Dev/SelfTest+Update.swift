import AppKit
import CryptoKit
import GlyphCore
import Security

/// Replaces a copy of Glyph with copies that call themselves newer, are changed or come from somebody else.
extension SelfTest {
    static func update() async {
        app.onPhaseChange = nil  // no floating window
        let files = FileManager.default, root = URL(fileURLWithPath: folder), old = root.appending(path: "Glyph.app")
        let source = root.appending(path: "latest.json")
        guard let (identity, home) = identity(of: Bundle.main.bundleURL) else { return note("     NOT TESTED, this Glyph is not signed with a certificate") }

        func version(_ app: URL) -> String { NSDictionary(contentsOf: app.appending(path: "Contents/Info.plist"))?["CFBundleShortVersionString"] as? String ?? "none" }
        /// Offers a copy of this app as a release.
        func offer(_ number: String, inside: String? = nil, needs system: String = "26.0", signedBy identity: String?, change: ((URL) -> Void)? = nil) throws {
            let made = root.appending(path: "made-\(UUID().uuidString)"), copy = made.appending(path: "Glyph.app"), zip = root.appending(path: "Glyph-\(number).zip")
            try files.createDirectory(at: made, withIntermediateDirectories: true)
            defer { try? files.removeItem(at: made) }
            try files.copyItem(at: Bundle.main.bundleURL, to: copy)
            // The shaders are most of the size and make no difference here.
            try Data("small".utf8).write(to: copy.appending(path: "Contents/Resources/mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib"))
            run("/usr/bin/plutil", "-replace", "CFBundleShortVersionString", "-string", inside ?? number, copy.appending(path: "Contents/Info.plist").path)
            run("/usr/bin/plutil", "-replace", "LSMinimumSystemVersion", "-string", system, copy.appending(path: "Contents/Info.plist").path)
            if let identity { run("/usr/bin/env", "HOME=\(home)", "codesign", "--force", "--options", "runtime", "--timestamp=none", "--sign", identity, copy.path) }
            change?(copy)
            try? files.removeItem(at: zip)
            run("/usr/bin/ditto", "-c", "-k", "--keepParent", copy.path, zip.path)
            let size = try files.attributesOfItem(atPath: zip.path)[.size] as? Int ?? 0
            try Data(#"{"tag_name": "v\#(number)", "assets": [{"name": "Glyph-\#(number).zip", "size": \#(size), "browser_download_url": "\#(zip.absoluteString)"}]}"#.utf8).write(to: source)
        }
        /// Looks for the offer, takes it, and says what became of it.
        func take(when isGoodMoment: @escaping () -> Bool = { true }) async -> (updater: Updater, replaced: Bool) {
            let updater = Updater(app: old, source: source)
            var replaced = false
            updater.onReplaced = { replaced = true }
            updater.isGoodMoment = isGoodMoment
            await updater.check()
            updater.update()
            await wait(20) { if case .failed = updater.state { true } else { replaced } }
            return (updater, replaced)
        }
        func leftovers() -> [String] { (try? files.contentsOfDirectory(atPath: URL.cachesDirectory.appending(path: "com.2en.glyph").path).filter { $0.hasPrefix("Glyph-9") }) ?? [] }

        do {
            try files.copyItem(at: Bundle.main.bundleURL, to: old)
            let before = version(old)

            try offer(before, signedBy: identity)
            var updater = Updater(app: old, source: source)
            await updater.check()
            check("the same version is not an update", updater.newer == nil && updater.state == .current, "\(updater.state)")
            try Data(#"{"message": "Not Found"}"#.utf8).write(to: source)
            await updater.check()
            check("no release is not an update", updater.newer == nil && updater.state == .current, "\(updater.state)")
            try files.removeItem(at: source)
            await updater.check()
            check("without a connection it says so", { if case .failed = updater.state { true } else { false } }(), "\(updater.state)")
            updater = Updater(app: old, source: source)
            await updater.check(quietly: true)
            check("but not when nobody asked", updater.state == .idle, "\(updater.state)")

            try offer("98.0", signedBy: "-")
            var (tried, replaced) = await take()
            check("somebody else's app is refused", !replaced && version(old) == before && tried.state == .failed(Updater.Failure.signature.localizedDescription), "\(tried.state)")
            check("and nothing of it stays", leftovers().isEmpty, "\(leftovers())")
            try offer("98.1", signedBy: identity) { copy in
                try? Data("changed".utf8).write(to: copy.appending(path: "Contents/Resources/en.lproj/Localizable.strings"))
            }
            (tried, replaced) = await take()
            check("a changed app is refused", !replaced && version(old) == before && tried.state == .failed(Updater.Failure.signature.localizedDescription), "\(tried.state)")
            try offer("98.2", inside: "1.0", signedBy: identity)
            (tried, replaced) = await take()
            check("an old version under a new name is refused", !replaced && version(old) == before && tried.state == .failed(Updater.Failure.version.localizedDescription), "\(tried.state)")
            try offer("98.3", needs: "99.0", signedBy: identity)
            (tried, replaced) = await take()
            check("one for a newer macOS is refused", !replaced && version(old) == before && tried.state == .failed(Updater.Failure.needsSystem("99.0").localizedDescription), "\(tried.state)")

            try offer("98.4", signedBy: identity) { copy in
                let real = copy.deletingLastPathComponent().appending(path: "Real.app")
                try? files.moveItem(at: copy, to: real)
                try? files.createSymbolicLink(at: copy, withDestinationURL: Bundle.main.bundleURL)
            }
            (tried, replaced) = await take()
            check("a link instead of an app is refused", !replaced && version(old) == before && { if case .failed = tried.state { true } else { false } }(), "\(tried.state)")
            try offer("98.5", signedBy: identity)
            let handle = try FileHandle(forWritingTo: root.appending(path: "Glyph-98.5.zip"))
            try handle.write(contentsOf: Data(repeating: 0, count: 4096))
            try handle.close()
            (tried, replaced) = await take()
            check("a broken archive is refused", !replaced && version(old) == before && tried.state == .failed(Updater.Failure.unpacking.localizedDescription), "\(tried.state)")

            // A check that is still waiting for an answer leaves a running update alone.
            let slow = Updater(app: old, source: URL(string: "http://127.0.0.1:9/")!)
            slow.offer(tried.newer)
            async let answered = slow.check(quietly: true)
            slow.update()
            _ = await answered
            check("a failed look does not touch the update", { if case .downloading = slow.state { true } else if case .failed = slow.state { true } else { false } }(), "\(slow.state)")
            slow.cancel()

            let dictation = app.dictation
            check("a quiet moment is a good one", dictation.isSettled, "\(dictation.phase)")
            dictation.start()
            await wait(8) { dictation.recorder.count >= 16_000 }
            check("while somebody talks it is not", !dictation.isSettled)
            dictation.cancel()
            check("nor while the words can still be recovered", dictation.phase == .idle && dictation.unfinished != nil && !dictation.isSettled, "\(dictation.phase)")
            let board = NSPasteboard.withUniqueName()
            board.setString("before", forType: .string)
            TextInserter.lend("text", on: board)
            check("nor while the clipboard is borrowed", TextInserter.isLending(on: board))
            board.clearContents()
            check("until somebody copies something", !TextInserter.isLending(on: board))
            board.releaseGlobally()

            try offer("99.0", signedBy: identity)
            app.updater.offer(tried.newer)
            check("the menu offers it", line("update")?.title == "更新到 98.5" && line("update")?.image != nil, "\(menu().items.map(\.title))")
            app.updater.offer(tried.newer, .downloading(0.43))
            check("and says how far it is", line("updating")?.title == "正在更新，43%" && line("update") == nil, "\(menu().items.map(\.title))")
            app.updater.offer(nil)
            check("and only when there is one", line("update") == nil, "\(menu().items.map(\.title))")

            // A cancelled update leaves its download behind.
            try Data("part".utf8).write(to: URL.cachesDirectory.appending(path: "com.2en.glyph/Glyph-98.9.zip"))
            var isTalking = true
            Task { await pause(3); isTalking = false }
            let start = Date()
            (tried, replaced) = await take { !isTalking }
            let took = Date().timeIntervalSince(start)
            check("the new version is in place", replaced && version(old) == "99.0", "\(tried.state) \(version(old))")
            check("but not before the dictation is over", took >= 3, "\(took) s")
            check("nothing is left over", leftovers().isEmpty, "\(leftovers())")
            check("macOS takes it for the same app", Updater.signer(of: Bundle.main.bundleURL).map { Updater.isSigned(old, by: $0) } == true)

            // It opens once the old one is gone.
            let running = Process(), said = root.appending(path: "said.txt")
            running.executableURL = URL(filePath: "/bin/sleep")
            running.arguments = ["2"]
            try running.run()
            try Updater.open(old, after: running.processIdentifier, ["-g", "-n", "--stdout", said.path], ["--args", "--version"])
            await pause(1)
            let early = files.fileExists(atPath: said.path)
            await wait(15) { (try? String(contentsOf: said, encoding: .utf8))?.isEmpty == false }
            let answer = (try? String(contentsOf: said, encoding: .utf8)) ?? ""
            check("the new version opens after the old one", !early && answer == "99.0\n", "\(early) \(answer)")
        } catch { check("could prepare the versions", false, "\(error)") }
    }

    /// The certificate this app is signed with, the way `codesign` wants it, and the home folder where `codesign` finds it.
    /// The one for downloads has a keychain of its own, see scripts/build.sh.
    private static func identity(of app: URL) -> (String, home: String)? {
        var code: SecStaticCode?, info: CFDictionary?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let leaf = ((info as? [CFString: Any])?[kSecCodeInfoCertificates] as? [SecCertificate])?.first else { return nil }
        let forDownloads = (SecCertificateCopySubjectSummary(leaf) as String?)?.hasPrefix("Developer ID") == true
        let home = URL.homeDirectory.appending(path: forDownloads ? ".glyph-signing" : "").path
        return (Insecure.SHA1.hash(data: SecCertificateCopyData(leaf) as Data).map { String(format: "%02X", $0) }.joined(), home)
    }

    private static func run(_ tool: String, _ arguments: String...) {
        let process = Process()
        process.executableURL = URL(filePath: tool)
        process.arguments = arguments
        process.standardError = nil
        try? process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 { note("     \(tool) \(arguments.first ?? "") ended with \(process.terminationStatus)") }
    }
}
