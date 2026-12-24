import Foundation
import GlyphCore
import Testing

struct ModelStoreTests {
    @Test func countsWhatIsHere() throws {
        let store = ModelStore(root: URL.temporaryDirectory.appending(path: UUID().uuidString)), spec = ModelSpec.asrSmall
        defer { try? FileManager.default.removeItem(at: store.root) }
        #expect(store.downloaded(spec) == 0)
        try FileManager.default.createDirectory(at: store.directory(spec), withIntermediateDirectories: true)
        try Data(count: 100).write(to: store.directory(spec).appending(path: "config.json"))
        try Data(count: 1000).write(to: store.directory(spec).appending(path: "model.safetensors.partial"))
        #expect(store.downloaded(spec) == 1100)
        #expect(!store.isInstalled(spec))
        // Larger than it should be: the download starts over, and the bar must not go beyond the end.
        try Data(count: 10_000).write(to: store.directory(spec).appending(path: "config.json"))
        #expect(store.downloaded(spec) == 7187 + 1000)
    }
}
