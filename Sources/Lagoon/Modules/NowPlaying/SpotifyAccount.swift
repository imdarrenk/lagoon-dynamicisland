import AppKit
import CryptoKit
import Network
import Security

/// A link to the user's Spotify account through the Web API, so the Save
/// button can tell whether a song is already in Liked Songs and save it
/// without bringing Spotify forward.
///
/// Spotify only lets an app in Development Mode be used by a few people,
/// so each person brings their own Client ID (from an app they make at
/// developer.spotify.com). Sign-in is Authorization Code with PKCE: no
/// client secret, the browser hands the code back to a one-off listener on
/// 127.0.0.1, and only the refresh token is kept, in a private file.
@MainActor
final class SpotifyAccount: ObservableObject {
    static let shared = SpotifyAccount()

    static let port: UInt16 = 43821
    static let redirectURI = "http://127.0.0.1:\(port)/callback"
    static let dashboardURL = URL(string: "https://developer.spotify.com/dashboard")!
    private static let scopes = "user-library-read user-library-modify user-read-playback-state user-modify-playback-state"
    private static let clientIDKey = "spotifyClientID"
    private static let scopesKey = "spotifyGrantedScopes"

    @Published var clientID: String {
        didSet { UserDefaults.standard.set(clientID, forKey: Self.clientIDKey) }
    }
    @Published private(set) var isConnected = false
    @Published private(set) var isConnecting = false
    @Published private(set) var error: String?
    /// Whether the sign-in covers playback, which Repeat One needs. Accounts
    /// connected before Lagoon asked for it have to connect again.
    @Published private(set) var canControlPlayback = false

    private var accessToken: String?
    private var accessExpiry = Date.distantPast
    private var listener: NWListener?
    private var pending: (verifier: String, state: String, clientID: String)?
    private var timeout: Task<Void, Never>?

    private init() {
        clientID = UserDefaults.standard.string(forKey: Self.clientIDKey) ?? ""
        isConnected = TokenStore.read() != nil && !clientID.isEmpty
        canControlPlayback = isConnected && Self.coversPlayback(UserDefaults.standard.string(forKey: Self.scopesKey))
    }

    private static func coversPlayback(_ scopes: String?) -> Bool {
        let granted = Set((scopes ?? "").split(separator: " "))
        return granted.contains("user-read-playback-state") && granted.contains("user-modify-playback-state")
    }

    // MARK: Sign-in

    func connect() {
        let id = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return }
        clientID = id
        cancelSignIn()
        error = nil

        let verifier = Self.randomURLSafe(64)
        let state = Self.randomURLSafe(16)
        let challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        do {
            try listen()
        } catch {
            self.error = "Lagoon couldn't listen for Spotify's reply on port \(Self.port). Quit any app using it and try again."
            return
        }
        pending = (verifier, state, id)
        isConnecting = true

        var c = URLComponents(string: "https://accounts.spotify.com/authorize")!
        c.queryItems = [
            .init(name: "client_id", value: id),
            .init(name: "response_type", value: "code"),
            .init(name: "redirect_uri", value: Self.redirectURI),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "code_challenge", value: challenge),
            .init(name: "scope", value: Self.scopes),
            .init(name: "state", value: state),
        ]
        if let url = c.url { NSWorkspace.shared.open(url) }
        // Nobody finished signing in: stop listening.
        timeout = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300 * 1_000_000_000)
            guard !Task.isCancelled else { return }
            self?.cancelSignIn()
        }
    }

    func cancelSignIn() {
        timeout?.cancel()
        listener?.cancel()
        listener = nil
        pending = nil
        isConnecting = false
    }

    func disconnect() {
        cancelSignIn()
        TokenStore.delete()
        accessToken = nil
        accessExpiry = .distantPast
        isConnected = false
        canControlPlayback = false
        UserDefaults.standard.removeObject(forKey: Self.scopesKey)
        error = nil
    }

    private func listen() throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Self.port)!)
        params.allowLocalEndpointReuse = true
        let l = try NWListener(using: params)
        l.newConnectionHandler = { [weak self] conn in
            conn.start(queue: .main)
            conn.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, _, _ in
                let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                MainActor.assumeIsolated { self?.handle(request, on: conn) }
            }
        }
        l.stateUpdateHandler = { [weak self] state in
            guard case .failed = state else { return }
            MainActor.assumeIsolated {
                self?.error = "Lagoon couldn't listen for Spotify's reply on port \(Self.port)."
                self?.cancelSignIn()
            }
        }
        l.start(queue: .main)
        listener = l
    }

    private func handle(_ request: String, on conn: NWConnection) {
        // "GET /callback?code=…&state=… HTTP/1.1"
        let target = request.split(separator: " ").dropFirst().first.map(String.init) ?? ""
        guard target.hasPrefix("/callback"), let items = URLComponents(string: target)?.queryItems else {
            respond(conn, status: "404 Not Found", body: "")
            return
        }
        let value = { (name: String) in items.first { $0.name == name }?.value }
        guard let pending, value("state") == pending.state else {
            respond(conn, status: "400 Bad Request", body: Self.page("This sign-in has expired. Try connecting again from Lagoon's settings."))
            return
        }
        guard let code = value("code") else {
            respond(conn, status: "200 OK", body: Self.page("Spotify wasn't connected. You can close this tab."))
            error = value("error") == "access_denied" ? nil : "Spotify didn't allow the connection (\(value("error") ?? "unknown error"))."
            cancelSignIn()
            return
        }
        respond(conn, status: "200 OK", body: Self.page("Lagoon is connected to Spotify. You can close this tab."))
        let (verifier, id) = (pending.verifier, pending.clientID)
        cancelSignIn()
        isConnecting = true
        Task {
            defer { isConnecting = false }
            let ok = await token([
                "grant_type": "authorization_code",
                "code": code,
                "redirect_uri": Self.redirectURI,
                "client_id": id,
                "code_verifier": verifier,
            ])
            isConnected = ok
            if !ok, error == nil { error = "Spotify didn't finish signing in. Check the Client ID and redirect URI, then try again." }
        }
    }

    private func respond(_ conn: NWConnection, status: String, body: String) {
        let bytes = Data(body.utf8)
        let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(bytes.count)\r\nConnection: close\r\n\r\n"
        conn.send(content: Data(head.utf8) + bytes, completion: .contentProcessed { _ in conn.cancel() })
    }

    private static func page(_ message: String) -> String {
        """
        <!doctype html><meta charset="utf-8"><title>Lagoon</title>
        <body style="font:15px -apple-system,system-ui;display:grid;place-items:center;height:90vh;color:#1d1d1f">
        <p>\(message)</p></body>
        """
    }

    // MARK: Tokens

    /// Posts to Spotify's token endpoint; keeps what comes back.
    private func token(_ form: [String: String]) async -> Bool {
        var req = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data(form.map { "\($0.key)=\(Self.formEncode($0.value))" }.joined(separator: "&").utf8)
        guard let (data, response) = try? await URLSession.shared.data(for: req),
              let http = response as? HTTPURLResponse else { return false }
        guard http.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let access = json["access_token"] as? String else {
            // A revoked or expired refresh token: sign in again.
            if http.statusCode == 400, form["grant_type"] == "refresh_token" {
                TokenStore.delete()
                isConnected = false
                error = "Spotify signed Lagoon out. Connect again to see your Liked Songs."
            }
            return false
        }
        accessToken = access
        let expires = (json["expires_in"] as? Double) ?? 3600
        accessExpiry = Date().addingTimeInterval(expires - 60)
        if let refresh = json["refresh_token"] as? String { TokenStore.save(refresh) }
        if let scope = json["scope"] as? String {
            UserDefaults.standard.set(scope, forKey: Self.scopesKey)
            canControlPlayback = Self.coversPlayback(scope)
        }
        error = nil
        return true
    }

    private func validToken() async -> String? {
        if let accessToken, Date() < accessExpiry { return accessToken }
        guard let refresh = TokenStore.read(), !clientID.isEmpty else { return nil }
        guard await token(["grant_type": "refresh_token", "refresh_token": refresh, "client_id": clientID]) else { return nil }
        return accessToken
    }

    // MARK: Library

    /// Whether the item (a `spotify:track:…` or `spotify:episode:…` URI) is
    /// in the library; nil if Spotify couldn't say.
    func isSaved(_ uri: String) async -> Bool? {
        guard let data = await call("GET", "me/library/contains", uri: uri),
              let flags = try? JSONSerialization.jsonObject(with: data) as? [Bool] else { return nil }
        return flags.first
    }

    /// Saves or removes the item. True if Spotify accepted it.
    func setSaved(_ uri: String, _ on: Bool) async -> Bool {
        await call(on ? "PUT" : "DELETE", "me/library", uri: uri) != nil
    }

    private func call(_ method: String, _ path: String, uri: String) async -> Data? {
        guard let (status, data) = await request(method, path, query: [.init(name: "uris", value: uri)]) else { return nil }
        if status == 403 {
            error = "Spotify refused the request. Check that your Spotify account is added under User Management in your Spotify app."
        }
        return (200..<300).contains(status) ? data : nil
    }

    private func request(_ method: String, _ path: String, query: [URLQueryItem],
                         retry: Bool = true) async -> (Int, Data)? {
        guard isConnected, let token = await validToken() else { return nil }
        var c = URLComponents(string: "https://api.spotify.com/v1/\(path)")!
        c.queryItems = query.isEmpty ? nil : query
        guard let url = c.url else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 5
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        guard let (data, response) = try? await URLSession.shared.data(for: req),
              let http = response as? HTTPURLResponse else { return nil }
        if http.statusCode == 401, retry {
            accessToken = nil
            return await request(method, path, query: query, retry: false)
        }
        return (http.statusCode, data)
    }

    // MARK: Playback

    /// Spotify's repeat, including Repeat One, which its scripting can't
    /// see. Nil when the sign-in doesn't cover playback, nothing is
    /// playing, or the account isn't Premium.
    func repeatMode() async -> RepeatMode? {
        guard canControlPlayback,
              let (status, data) = await request("GET", "me/player", query: []), status == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let state = json["repeat_state"] as? String else { return nil }
        switch state {
        case "track": return .one
        case "context": return .all
        default: return .off
        }
    }

    /// Sets repeat, Repeat One included. False if Spotify didn't take it.
    func setRepeat(_ mode: RepeatMode) async -> Bool {
        guard canControlPlayback else { return false }
        let state = mode == .one ? "track" : mode == .all ? "context" : "off"
        guard let (status, _) = await request("PUT", "me/player/repeat", query: [.init(name: "state", value: state)]) else { return false }
        return (200..<300).contains(status)
    }

    // MARK: Helpers

    private static func randomURLSafe(_ bytes: Int) -> String {
        var b = [UInt8](repeating: 0, count: bytes)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes, &b)
        return base64URL(Data(b))
    }

    private static func base64URL(_ d: Data) -> String {
        d.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func formEncode(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    /// The refresh token, in a file only you can read (Application
    /// Support/Lagoon, owner read and write only). Not the Keychain: Lagoon
    /// has no Team ID, so the Keychain ties "Always Allow" to one exact
    /// build and asks again after every update.
    private enum TokenStore {
        static var url: URL {
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Lagoon", isDirectory: true)
                .appendingPathComponent("spotify-token")
        }

        static func read() -> String? {
            guard let data = try? Data(contentsOf: url),
                  let s = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !s.isEmpty else { return nil }
            return s
        }

        static func save(_ token: String) {
            let fm = FileManager.default
            let dir = url.deletingLastPathComponent()
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
            // Created private before the token goes in, then swapped in whole.
            let tmp = dir.appendingPathComponent(".spotify-token-\(UUID().uuidString)")
            guard fm.createFile(atPath: tmp.path, contents: Data(token.utf8),
                                attributes: [.posixPermissions: 0o600]) else { return }
            if fm.fileExists(atPath: url.path) {
                _ = try? fm.replaceItemAt(url, withItemAt: tmp)
            } else {
                try? fm.moveItem(at: tmp, to: url)
            }
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }

        static func delete() {
            try? FileManager.default.removeItem(at: url)
        }
    }
}
