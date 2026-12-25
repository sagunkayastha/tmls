import Foundation

/// A place in the files panel
enum FileStop: Hashable {
    case folder(String)
    case file(HostFile)
    /// As a reply wrote it: what it is, the host has to say
    case named(String)
}

extension HostFile {
    var name: String { (path as NSString).lastPathComponent }
}

/// A path in a text as a link that only this app opens
enum FileLink {
    private static let scheme = "tmls-file"

    static func url(_ path: String) -> URL? {
        var parts = URLComponents()
        (parts.scheme, parts.host) = (scheme, "open")
        parts.queryItems = [URLQueryItem(name: "path", value: path)]
        return parts.url
    }

    static func path(of url: URL) -> String? {
        guard url.scheme == scheme else { return nil }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value
    }

    /// Makes links of the files that the text names, shows or already links to
    static func added(to text: AttributedString) -> AttributedString {
        let local = { (url: URL) -> URL? in
            (url.scheme == nil || url.isFileURL) && !url.path(percentEncoded: false).isEmpty ? Self.url(url.path(percentEncoded: false)) : url
        }
        var text = text.transformingAttributes(\.link) { link in
            if let url = link.value { link.value = local(url) }
        }
        let pictures = text.runs.compactMap { run in run.imageURL.map { (run.range, $0) } }
        for (range, url) in pictures { text[range].link = local(url) }
        // The longest first: `main.rs` is also in `src/main.rs`
        for path in pathsIn(text: String(text.characters)).sorted(by: { $0.count > $1.count }) {
            var from = text.startIndex
            while from < text.endIndex, let range = text[from...].range(of: path) {
                if text[range].runs.allSatisfy({ $0.link == nil }) { text[range].link = url(path) }
                from = range.upperBound
            }
        }
        return text
    }
}

/// Files read from hosts, on this iPad until the app starts again
enum FileStore {
    private static let folder = FileManager.default.temporaryDirectory.appending(path: "files")

    static func clear() { try? FileManager.default.removeItem(at: folder) }

    /// Where the file goes. It keeps its name, which Share shows. One whose age is not known is
    /// read anew each time.
    static func place(for file: HostFile, of host: UUID) throws -> URL {
        let version = file.modified == 0 ? UUID().uuidString : "\(host) \(file.modified) \(file.size) \(file.path)"
        let key = Data(version.utf8).reduce(into: UInt64(14_695_981_039_346_656_037)) { $0 = ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
        let place = folder.appending(path: String(key, radix: 16))
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        return place.appending(path: file.name)
    }
}
