import Foundation

/// tmls://session/COMPUTER/SESSION, from the browser or another app. It only names a session to
/// look at. Both names come from outside, so they are compared with what the app knows and never
/// become part of a command.
struct SessionLink: Equatable {
    let host: String
    let name: String

    init?(_ url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "tmls", parts.host?.lowercased() == "session",
              parts.user == nil, parts.password == nil, parts.port == nil, parts.query == nil, parts.fragment == nil
        else { return nil }
        // Split first: a name may have a slash of its own, written %2F
        let names = parts.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
            .map { String($0).removingPercentEncoding ?? "" }
        guard names.count == 2, names.allSatisfy(Self.canBeName) else { return nil }
        (host, name) = (names[0], names[1])
    }

    private static func canBeName(_ text: String) -> Bool {
        !text.isEmpty && text.count <= 100
            && !text.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) }
    }
}
