import Foundation
import CryptoKit

struct PelotonAuth: Identifiable {
    let id = UUID()
    let clientID: String
    let callback: URL
    let verifier = UUID().uuidString + UUID().uuidString

    var url: URL {
        let digest = Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
        let challenge = digest.replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        var parts = URLComponents(string: "https://auth.onepeloton.com/oauth/authorize")!
        parts.percentEncodedQuery = Self.encode([
            "client_id": clientID, "redirect_uri": callback.absoluteString,
            "scope": "openid offline_access 3p.profile:r 3p.workout:r",
            "audience": "https://api-3p.onepeloton.com/", "response_type": "code",
            "approval_prompt": "force", "state": id.uuidString,
            "code_challenge": challenge, "code_challenge_method": "S256"
        ])
        return parts.url!
    }

    static func encode(_ fields: [String: String]) -> String {
        var safe = CharacterSet.alphanumerics
        safe.insert(charactersIn: "-._~")
        return fields.map { key, value in
            key + "=" + (value.addingPercentEncoding(withAllowedCharacters: safe) ?? "")
        }.joined(separator: "&")
    }

    func matches(_ url: URL) -> Bool {
        callback.scheme == "https" && url.scheme == callback.scheme &&
        url.host == callback.host && url.port == callback.port && url.path == callback.path &&
        url.user == nil && url.password == nil
    }

    func code(from url: URL) -> String? {
        guard matches(url), let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              items.first(where: { $0.name == "state" })?.value == id.uuidString,
              let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty else { return nil }
        return code
    }
}
