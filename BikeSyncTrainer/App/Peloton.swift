import Foundation
import Security
import SwiftUI
import WebKit

enum ConnectionError: Error {
    case signIn, request, storage
}

struct Login: Codable, Equatable {
    let clientID: String
    let access: String
    let refresh: String?
    let expires: Date

    private static func query(_ id: UUID? = nil) -> [String: Any] {
        var attributes: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                         kSecAttrService as String: "BikeSyncTrainer.Peloton"]
        if let id { attributes[kSecAttrAccount as String] = id.uuidString }
        return attributes
    }

    static func unclaimed(excluding riders: [Rider]) -> [UUID] {
        var request = query()
        request[kSecReturnAttributes as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess,
              let attributes = result as? [[String: Any]] else { return [] }
        let current = Set(riders.map(\.id))
        return attributes.compactMap { row in
            guard let account = row[kSecAttrAccount as String] as? String,
                  let id = UUID(uuidString: account), !current.contains(id) else { return nil }
            return id
        }
    }

    static func stored(for id: UUID) throws -> Self? {
        var request = query(id)
        request[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw ConnectionError.storage }
        return try JSONDecoder().decode(Self.self, from: data)
    }

    static func remove(for id: UUID) throws {
        let status = SecItemDelete(query(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw ConnectionError.storage }
    }

    func save(for id: UUID) throws {
        let data = try JSONEncoder().encode(self)
        let request = Self.query(id)
        let attributes: [String: Any] = [kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let status = SecItemUpdate(request as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            let item = request.merging(attributes) { _, rhs in rhs }
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw ConnectionError.storage }
        } else if status != errSecSuccess {
            throw ConnectionError.storage
        }
    }
}

@MainActor
final class Peloton {
    private static var refreshes: [UUID: Task<Void, Error>] = [:]
    private let network = URLSession(configuration: .ephemeral)
    private let riderID: UUID
    private var login: Login?
    private var cached: Ride?

    init(riderID: UUID) { self.riderID = riderID }

    func restore() throws -> Bool {
        login = try Login.stored(for: riderID)
        return login != nil
    }

    func disconnect() throws {
        try Login.remove(for: riderID)
        login = nil
        cached = nil
    }

    func connect(_ auth: PelotonAuth, code: String) async throws {
        let result = try await authorize(clientID: auth.clientID, parameters: [
            "code": code, "grant_type": "authorization_code", "redirect_uri": auth.callback.absoluteString,
            "code_verifier": auth.verifier
        ])
        try Task.checkCancellation()
        try result.save(for: riderID)
        login = result
        cached = nil
    }

    private func authorize(clientID: String, parameters: [String: String]) async throws -> Login {
        struct Response: Decodable {
            let access_token: String
            let refresh_token: String?
            let expires_in: Double?
        }
        var fields = parameters
        fields["client_id"] = clientID
        var request = URLRequest(url: URL(string: "https://auth.onepeloton.com/oauth/token")!, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(PelotonAuth.encode(fields).utf8)
        let (data, response) = try await network.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode
        if status == 400 || status == 401 || status == 403 { throw ConnectionError.signIn }
        guard status == 200 else { throw ConnectionError.request }
        let result = try JSONDecoder().decode(Response.self, from: data)
        guard !result.access_token.isEmpty else { throw ConnectionError.signIn }
        return Login(clientID: clientID, access: result.access_token,
                     refresh: result.refresh_token ?? parameters["refresh_token"],
                     expires: Date().addingTimeInterval(result.expires_in ?? 3600))
    }

    private func refresh() async throws {
        guard let previous = login, let token = previous.refresh else { throw ConnectionError.signIn }
        // A poll can be cancelled by scene or rider changes. Finish a rotating token exchange
        // independently, sharing it across every session for this rider. Never undo sign-out.
        if Self.refreshes[riderID] == nil {
            Self.refreshes[riderID] = Task {
                defer { Self.refreshes[riderID] = nil }
                guard try Login.stored(for: riderID) == previous else { return }
                let result = try await authorize(clientID: previous.clientID, parameters: [
                    "grant_type": "refresh_token", "refresh_token": token
                ])
                try await saveRotation(result, replacing: previous)
            }
        }
        try await Self.refreshes[riderID]?.value
        try Task.checkCancellation()
        login = try Login.stored(for: riderID)
    }

    private func saveRotation(_ result: Login, replacing previous: Login) async throws {
        // Keep the result in this rider's refresh task while the device is locked.
        // A sign-out or a new connection during the wait takes precedence.
        while true {
            while !UIApplication.shared.isProtectedDataAvailable {
                try await Task.sleep(for: .seconds(1))
            }
            do {
                guard try Login.stored(for: riderID) == previous else { return }
                try result.save(for: riderID)
                return
            } catch ConnectionError.storage {
                if UIApplication.shared.isProtectedDataAvailable { throw ConnectionError.storage }
            }
        }
    }

    private func get<T: Decodable>(_ path: String, retry: Bool = true) async throws -> T {
        try Task.checkCancellation()
        guard let url = URL(string: "https://api-3p.onepeloton.com/api/v1/" + path) else { throw ConnectionError.request }
        if let login, login.expires.timeIntervalSinceNow < 30 { try await refresh() }
        guard let login else { throw ConnectionError.signIn }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("Bearer \(login.access)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await network.data(for: request)
        try Task.checkCancellation()
        let status = (response as? HTTPURLResponse)?.statusCode
        if status == 401, retry {
            try await refresh()
            return try await get(path, retry: false)
        }
        if status == 401 || status == 403 { throw ConnectionError.signIn }
        guard status == 200 else { throw ConnectionError.request }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func targets(at path: String) async throws -> [Cue] {
        do {
            let targets: PelotonTargets = try await get(path)
            return targets.cues
        } catch ConnectionError.signIn { throw ConnectionError.signIn }
        catch ConnectionError.storage { throw ConnectionError.storage }
        catch {
            try Task.checkCancellation()
            return []
        }
    }

    func currentRide() async throws -> Ride? {
        let list: WorkoutList = try await get("user/workouts?sort_by=-created&page=0&limit=1")
        guard let workout = list.current, let start = workout.start_time else {
            cached = nil
            return nil
        }
        if let cached, cached.id == workout.id, !cached.cues.isEmpty { return cached }
        let details: WorkoutDetails = try await get("workout/\(workout.id)")
        guard let info = details.ride, info.fitness_discipline == "cycling", (1...86400).contains(info.duration)
            else { return nil }
        var cues = try await targets(at: "ride/\(info.id)/details?stream_source=multichannel")
        if cues.isEmpty {
            cues = try await targets(at: "workout/\(workout.id)/performance_graph?every_n=5")
        }
        let duration = max(info.duration, cues.last?.end ?? 0)
        let result = Ride(id: workout.id, title: info.title, start: Date(timeIntervalSince1970: start),
                          duration: duration, cues: cues)
        cached = result
        return result
    }
}

struct LoginWebView: UIViewRepresentable {
    let auth: PelotonAuth
    let completion: @MainActor (String?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(owner: self) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.navigationDelegate = context.coordinator
        web.load(URLRequest(url: auth.url))
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        private let owner: LoginWebView
        private var done = false
        init(owner: LoginWebView) { self.owner = owner }

        private func finish(_ code: String?) {
            guard !done else { return }
            done = true
            owner.completion(code)
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = action.request.url else { return .cancel }
            if owner.auth.matches(url) {
                if action.targetFrame?.isMainFrame == true { finish(owner.auth.code(from: url)) }
                return .cancel
            }
            return url.scheme == "https" || url.scheme == "about" ? .allow : .cancel
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            let failure = error as NSError
            if failure.domain == NSURLErrorDomain && failure.code == NSURLErrorCancelled { return }
            if failure.domain == "WebKitErrorDomain" && failure.code == 102 { return }
            finish(nil)
        }
    }
}
