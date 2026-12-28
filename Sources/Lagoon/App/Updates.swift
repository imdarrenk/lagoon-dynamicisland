import AppKit
import Combine
import CryptoKit
import Security

/// A published version, from Lagoon's releases on GitHub.
struct UpdateRelease: Equatable, Sendable {
    let version: String
    let page: URL
    let download: URL
    let sha256: String
}

/// Looks for a newer Lagoon on GitHub once a day and installs it when asked.
/// Nothing is downloaded until the user chooses to update.
@MainActor
final class Updates: ObservableObject {
    static let shared = Updates()

    enum Status: Equatable {
        case idle, checking, upToDate, installing
        case failed(String)
    }

    @Published private(set) var status: Status = .idle
    /// The newer version, if there is one.
    @Published private(set) var available: UpdateRelease?

    static let currentVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    static let releasesPage = URL(string: "https://github.com/imdarrenk/lagoon-dynamicisland/releases/latest")!

    private static let day: TimeInterval = 24 * 60 * 60
    private static let lastCheckKey = "lastUpdateCheck"
    private var timer: Timer?

    var busy: Bool { status == .checking || status == .installing }

    /// Checks shortly after launch, then looks every hour whether a day has
    /// passed (one long timer would drift while the Mac sleeps).
    func start() {
        let timer = Timer(timeInterval: 60 * 60, repeats: true) { _ in
            MainActor.assumeIsolated { Updates.shared.checkIfDue() }
        }
        timer.tolerance = 10 * 60
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { Updates.shared.checkIfDue(launch: true) }
        #if DEBUG
        // End-to-end test: check a local feed and install what it offers.
        if ProcessInfo.processInfo.environment["LAGOON_UPDATE_TEST"] != nil {
            Task {
                await check()
                NSLog("update test: checked %@ %@", "\(status)", available?.version ?? "none")
                await install()
                NSLog("update test: finished %@", "\(status)")
            }
        }
        #endif
    }

    /// The found version isn't kept between launches, so each launch looks
    /// again.
    private func checkIfDue(launch: Bool = false) {
        guard Preferences.shared.checkForUpdates else { return }
        let last = UserDefaults.standard.double(forKey: Self.lastCheckKey)
        let elapsed = Date().timeIntervalSince1970 - last
        guard launch || elapsed < 0 || elapsed >= Self.day else { return }
        Task { await check(quietly: true) }
    }

    /// `quietly`: a check nobody asked for doesn't report a failure.
    func check(quietly: Bool = false) async {
        guard !busy else { return }
        status = .checking
        do {
            let latest = try await UpdateFeed.latest()
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.lastCheckKey)
            available = UpdateFeed.isNewer(latest.version, than: Self.currentVersion) ? latest : nil
            status = available == nil ? .upToDate : .idle
        } catch {
            status = quietly ? .idle : .failed(Self.message(for: error))
        }
    }

    /// Downloads, verifies and swaps in the new version, then relaunches.
    func install() async {
        guard !busy, let release = available else { return }
        status = .installing
        do {
            try await UpdateInstaller.install(release)
            UpdateInstaller.relaunchAfterExit()
            NSApp.terminate(nil)
        } catch {
            status = .failed(Self.message(for: error))
        }
    }

    private static func message(for error: Error) -> String {
        if let error = error as? UpdateError { return error.message }
        if let error = error as? URLError {
            return error.code == .notConnectedToInternet
                ? "Your Mac isn’t connected to the internet."
                : "Couldn’t reach GitHub. Try again later."
        }
        return "The update couldn’t be installed. \(error.localizedDescription)"
    }
}

enum UpdateError: Error {
    case unavailable, busyServer, damaged, untrusted, needsNewerSystem(String), location, readOnly

    var message: String {
        switch self {
        case .unavailable: "GitHub has no version to download right now. Try again later."
        case .busyServer: "GitHub is limiting requests from your network. Try again in an hour."
        case .damaged: "The download was incomplete or damaged, so it wasn’t installed. Try again."
        case .untrusted: "The download isn’t signed by Lagoon’s developer, so it wasn’t installed."
        case .needsNewerSystem(let v): "This version needs macOS \(v) or later."
        case .location: "Move Lagoon to the Applications folder, open it again, then update."
        case .readOnly: "Lagoon can’t replace itself in this folder. Download the new version from GitHub instead."
        }
    }
}

enum UpdateFeed {
    private struct Payload: Decodable {
        struct Asset: Decodable {
            let name: String
            let digest: String?
            let browser_download_url: URL
        }
        let tag_name: String
        let html_url: URL
        let assets: [Asset]
    }

    /// GitHub's "latest" leaves out drafts and pre-releases.
    private static var endpoint: URL {
        #if DEBUG
        if let test = ProcessInfo.processInfo.environment["LAGOON_UPDATE_TEST"], let url = URL(string: test) { return url }
        #endif
        return URL(string: "https://api.github.com/repos/imdarrenk/lagoon-dynamicisland/releases/latest")!
    }

    static func latest() async throws -> UpdateRelease {
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: break
        case 403, 429: throw UpdateError.busyServer
        default: throw UpdateError.unavailable
        }
        guard let payload = try? JSONDecoder().decode(Payload.self, from: data) else { throw UpdateError.unavailable }
        let tag = payload.tag_name
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        guard let asset = payload.assets.first(where: { $0.name == "Lagoon-\(version).zip" }),
              let digest = asset.digest, digest.hasPrefix("sha256:") else { throw UpdateError.unavailable }
        return UpdateRelease(version: version, page: payload.html_url, download: asset.browser_download_url,
                             sha256: String(digest.dropFirst("sha256:".count)).lowercased())
    }

    /// Compares by number, so 1.10 comes after 1.9 and 1.3 equals 1.3.0.
    static func isNewer(_ a: String, than b: String) -> Bool {
        func parts(_ s: String) -> [Int]? {
            let p = s.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
            return p.contains(nil) ? nil : p.compactMap { $0 }
        }
        guard let x = parts(a), let y = parts(b) else { return false }
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }
}

enum UpdateInstaller {
    static func install(_ release: UpdateRelease) async throws {
        let files = FileManager.default
        let app = Bundle.main.bundleURL
        // Run straight from Downloads, macOS shows the app a read-only copy.
        guard app.pathExtension == "app", !app.path.contains("/AppTranslocation/") else { throw UpdateError.location }
        guard files.isWritableFile(atPath: app.deletingLastPathComponent().path),
              files.isWritableFile(atPath: app.path) else { throw UpdateError.readOnly }

        let (zip, response) = try await URLSession.shared.download(from: release.download)
        defer { try? files.removeItem(at: zip) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateError.unavailable }
        let hash = SHA256.hash(data: try Data(contentsOf: zip, options: .mappedIfSafe))
            .map { String(format: "%02x", $0) }.joined()
        guard hash == release.sha256 else { throw UpdateError.damaged }

        // On the app's own disk, so the swap is a rename.
        let staging = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        defer { try? files.removeItem(at: staging) }
        guard try await run("/usr/bin/ditto", ["-x", "-k", zip.path, staging.path]) == 0 else { throw UpdateError.damaged }
        let new = staging.appendingPathComponent("Lagoon.app")
        try verify(new, version: release.version)
        _ = try files.replaceItemAt(app, withItemAt: new)
    }

    /// The copy must be intact, signed with the developer's certificate
    /// (pinned in Info.plist), and the version it claims to be.
    private static func verify(_ app: URL, version: String) throws {
        guard let pin = Bundle.main.infoDictionary?["LagoonUpdateCertificate"] as? String else { throw UpdateError.untrusted }
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let rule = "identifier \"app.lagoon.Lagoon\" and certificate leaf = H\"\(pin)\""
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess else { throw UpdateError.untrusted }

        guard let data = try? Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              info["CFBundleShortVersionString"] as? String == version else { throw UpdateError.damaged }
        if let needed = info["LSMinimumSystemVersion"] as? String {
            let os = ProcessInfo.processInfo.operatingSystemVersion
            if UpdateFeed.isNewer(needed, than: "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)") {
                throw UpdateError.needsNewerSystem(needed)
            }
        }
    }

    /// A small helper outlives Lagoon and opens the new copy once it quits.
    @MainActor
    static func relaunchAfterExit() {
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; exec /usr/bin/open \"$2\"",
                            "lagoon-update", "\(ProcessInfo.processInfo.processIdentifier)", Bundle.main.bundlePath]
        try? helper.run()
    }

    private static func run(_ tool: String, _ arguments: [String]) async throws -> Int32 {
        try await withCheckedThrowingContinuation { done in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = arguments
            process.terminationHandler = { done.resume(returning: $0.terminationStatus) }
            do { try process.run() } catch {
                process.terminationHandler = nil
                done.resume(throwing: error)
            }
        }
    }
}
