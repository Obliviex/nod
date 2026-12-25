// Updates from the public GitHub releases: a check, a verified download in the background, and the
// install. The new app is copied next to the running one, the two trade places, and the app reopens.
// Where that isn't possible (no write access, or running straight from the DMG) the DMG opens for a
// manual install instead.
import AppKit
import CryptoKit

struct UpdateError: Error { let reason: String }

struct Release: Sendable {
    let version: String
    let url: URL
    let sha256: String
    let notes: [String]
}

enum Updater {
    static let repo = "Obliviex/nod"
    static let asset = "Nod.dmg"
    static let stagePrefix = ".nod-update-"
    static let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"

    // Kept between launches, so closing the app before restarting into the update doesn't mean
    // downloading it again.
    static let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Nod/updates")

    static func isNewer(_ a: String, _ b: String) -> Bool {
        a.compare(b, options: .numeric) == .orderedDescending
    }

    /// The newest release, or nil when this version is already the newest.
    static func check() async throws -> Release? {
        struct Answer: Decodable {
            struct Asset: Decodable { let name: String; let browser_download_url: String; let digest: String? }
            let tag_name: String
            let body: String?
            let assets: [Asset]
        }
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!,
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        try expectOK(response)
        let answer = try JSONDecoder().decode(Answer.self, from: data)
        let version = answer.tag_name.hasPrefix("v") ? String(answer.tag_name.dropFirst()) : answer.tag_name
        guard version.wholeMatch(of: /\d+\.\d+\.\d+/) != nil, isNewer(version, current),
              let file = answer.assets.first(where: { $0.name == asset }),
              file.browser_download_url.hasPrefix("https://github.com/\(repo)/releases/download/"),
              let url = URL(string: file.browser_download_url),
              let digest = file.digest, digest.wholeMatch(of: /sha256:[0-9a-f]{64}/) != nil
        else { return nil }
        // only the "what's new" bullets, not the install notes under them
        let notes = (answer.body ?? "").components(separatedBy: "Good to know")[0]
            .split(whereSeparator: \.isNewline).filter { $0.hasPrefix("- ") }
            .map { $0.dropFirst(2).trimmingCharacters(in: .whitespaces) }
        return Release(version: version, url: url, sha256: String(digest.dropFirst(7)), notes: notes)
    }

    static func download(_ release: Release) async throws -> URL {
        let files = FileManager.default
        let file = folder.appendingPathComponent("Nod-\(release.version).dmg")
        if (try? sha256(of: file)) == release.sha256 { return file }
        let (part, response) = try await URLSession.shared.download(from: release.url)
        defer { try? files.removeItem(at: part) }
        try expectOK(response)
        guard try sha256(of: part) == release.sha256 else { throw UpdateError(reason: "the download was damaged") }
        // anything else in there is an older version
        try? files.removeItem(at: folder)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try files.moveItem(at: part, to: file)
        return file
    }

    /// The app this process runs from, or nil when it can't replace itself: macOS runs quarantined apps
    /// from a read-only copy ("translocated"), and an app opened inside the DMG has nowhere to be replaced.
    static var replaceable: URL? {
        let bundle = Bundle.main.bundleURL.resolvingSymlinksInPath()
        guard bundle.pathExtension == "app", !bundle.path.contains("/AppTranslocation/"),
              !bundle.path.hasPrefix("/Volumes/"),
              FileManager.default.isWritableFile(atPath: bundle.deletingLastPathComponent().path) else { return nil }
        return bundle
    }

    /// Swaps in the new app. If anything goes wrong the current app is left as it was.
    static func replaceSelf(with dmg: URL, version: String) throws -> URL {
        guard let app = replaceable else { throw UpdateError(reason: "the app cannot replace itself from here") }
        let files = FileManager.default
        // a folder beside the app, so that swapping is a rename and can't half-finish
        let stage = app.deletingLastPathComponent().appendingPathComponent(stagePrefix + UUID().uuidString)
        let mount = files.temporaryDirectory.appendingPathComponent("nod-" + UUID().uuidString)
        let fresh = stage.appendingPathComponent("new.app")
        let old = stage.appendingPathComponent("old.app")
        try files.createDirectory(at: stage, withIntermediateDirectories: false)
        do {
            try files.createDirectory(at: mount, withIntermediateDirectories: false)
            defer { try? files.removeItem(at: mount) }
            try run("/usr/bin/hdiutil", "attach", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path, dmg.path)
            defer { try? run("/usr/bin/hdiutil", "detach", "-force", mount.path) }
            try run("/usr/bin/ditto", mount.appendingPathComponent("Nod.app").path, fresh.path)
            try run("/usr/bin/codesign", "--verify", "--deep", "--strict", fresh.path)
            let info = NSDictionary(contentsOf: fresh.appendingPathComponent("Contents/Info.plist"))
            guard info?["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier,
                  info?["CFBundleShortVersionString"] as? String == version
            else { throw UpdateError(reason: "not the expected app") }
            try files.moveItem(at: app, to: old)
            do {
                try files.moveItem(at: fresh, to: app)
            } catch {
                try files.moveItem(at: old, to: app)
                throw error
            }
        } catch {
            // never remove the stage while it holds the only copy of the app
            if files.fileExists(atPath: app.path) { try? files.removeItem(at: stage) }
            throw error
        }
        try? files.removeItem(at: folder)
        return app
    }

    /// Waits for this process to end, then opens the app again.
    static func reopen(_ app: URL) throws {
        let script = "i=0; while kill -0 \"$1\" 2>/dev/null && [ $i -lt 300 ]; do sleep 0.1; i=$((i+1)); done; "
            + "for n in 1 2 3 4 5; do /usr/bin/open \"$2\" && exit 0; sleep 1; done"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, "reopen", String(ProcessInfo.processInfo.processIdentifier), app.path]
        try process.run()
    }

    /// The replaced version stays until the new one has started, then goes. So does a download that has
    /// been installed by now, whichever way that happened.
    static func removeOldVersion() {
        let files = FileManager.default
        for name in (try? files.contentsOfDirectory(atPath: folder.path)) ?? [] {
            if let match = name.wholeMatch(of: /Nod-(\d+\.\d+\.\d+)\.dmg/), !isNewer(String(match.1), current) {
                try? files.removeItem(at: folder.appendingPathComponent(name))
            }
        }
        guard let parent = replaceable?.deletingLastPathComponent() else { return }
        for name in (try? files.contentsOfDirectory(atPath: parent.path)) ?? [] where name.hasPrefix(stagePrefix) {
            let stage = parent.appendingPathComponent(name)
            if files.fileExists(atPath: stage.appendingPathComponent("old.app").path) { try? files.removeItem(at: stage) }
        }
    }

    private static func expectOK(_ response: URLResponse) throws {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw UpdateError(reason: "GitHub answered \(status)") }
    }

    private static func sha256(of file: URL) throws -> String {
        SHA256.hash(data: try Data(contentsOf: file, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined()
    }

    private static func run(_ tool: String, _ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw UpdateError(reason: "\(tool) failed") }
    }
}

/// Checks by itself every hour and when the Mac wakes, and puts what it finds in the menu and the settings.
@MainActor
final class UpdateMenu: NSObject, ObservableObject {
    let status = NSMenuItem(title: "", action: #selector(act), keyEquivalent: "")
    /// Called when an update is ready, or no longer is.
    var onReady: (Bool) -> Void = { _ in }

    private enum State { case idle, checking, downloading, failed, installing, ready(Release, URL) }
    private var state = State.idle { didSet { show() } }
    private var nextCheck: Timer?

    func start() {
        status.target = self
        show()
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.schedule(after: 15) } } // time for Wi-Fi to come back
        Task.detached { Updater.removeOldVersion() }
        check()
    }

    private func schedule(after seconds: TimeInterval) {
        nextCheck?.invalidate()
        nextCheck = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
    }

    private func check() {
        let before = state
        switch state {
        case .checking, .downloading, .installing: return
        case .ready: break // stays ready while looking for something newer
        case .idle, .failed: state = .checking
        }
        Task {
            do {
                if let release = try await Updater.check() {
                    if case .ready(let known, _) = before, known.version == release.version {} else {
                        state = .downloading
                        state = .ready(release, try await Updater.download(release))
                    }
                } else {
                    state = .idle
                }
                schedule(after: 3600)
            } catch {
                NSLog("Update check failed: %@", String(describing: error))
                if case .ready = before { state = before } else { state = .failed }
                schedule(after: 300)
            }
        }
    }

    @objc func act() {
        guard case .ready(let release, let dmg) = state else { return check() }
        guard Updater.replaceable != nil else { return installByHand(dmg) }
        state = .installing
        Task {
            do {
                let app = try await Task.detached { try Updater.replaceSelf(with: dmg, version: release.version) }.value
                try Updater.reopen(app)
                NSApp.terminate(nil)
            } catch {
                NSLog("Automatic install failed: %@", String(describing: error))
                state = .ready(release, dmg)
                installByHand(dmg)
            }
        }
    }

    /// The app has to be closed before Finder can replace it.
    private func installByHand(_ dmg: URL) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Drag the new version into Applications"
        alert.informativeText = "Nod can't replace itself from where it is now. It will close and open the download. Drag Nod into Applications, then open it from there."
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Not Now")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let copy = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(dmg.lastPathComponent)
        try? FileManager.default.copyItem(at: dmg, to: copy) // already there from last time is fine
        if NSWorkspace.shared.open(copy) { NSApp.terminate(nil) }
    }

    private func show() {
        var ready = false
        status.isEnabled = true
        status.toolTip = nil
        switch state {
        case .idle: status.title = "Up to Date (\(Updater.current)). Check Again"
        case .failed: status.title = "Couldn't Check for Updates. Try Again"
        case .checking: status.title = "Checking for Updates…"; status.isEnabled = false
        case .downloading: status.title = "Downloading an Update…"; status.isEnabled = false
        case .installing: status.title = "Updating…"; status.isEnabled = false
        case .ready(let release, _):
            ready = true
            status.title = "Restart to Update to \(release.version)"
            status.toolTip = release.notes.isEmpty ? nil : "What's new:\n" + release.notes.map { "• \($0)" }.joined(separator: "\n")
        }
        onReady(ready)
        objectWillChange.send()
    }
}
