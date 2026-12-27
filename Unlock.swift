import AppKit
import ApplicationServices
import SwiftUI

@MainActor
final class Prefs: ObservableObject {
    @AppStorage("on") var on = true
    @AppStorage("alike") var alike = 0.63
    @AppStorage("strictness") var strictness = Strictness.heavy
    @AppStorage("smallest") var smallest = 0.15
    @AppStorage("onWake") var onWake = true
    @AppStorage("onLock") var onLock = false
    @AppStorage("onKey") var onKey = true
    @AppStorage("onHover") var onHover = true
    @AppStorage("seconds") var seconds = 8
    @AppStorage("style") var style = PillStyle.original
    @AppStorage("sound") var sound = true
    @AppStorage("edgeLight") var edgeLight = true
    @AppStorage("camera") var camera = ""
    @AppStorage("closeAfter") var closeAfter = 30 // days without use, 0 for never
    @AppStorage("menuBar") var menuBar = true
    @AppStorage("ready") var ready = false
}

enum LockScreen {
    static var isUp: Bool { (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false }

    /// Types the password into the lock screen and presses Return. The keys go to macOS's login window alone, never to
    /// whatever is in front, and it checks before each one that the screen is still locked.
    /// The way of doing this comes from Glance by Jonathan Zhou (see THIRD-PARTY.md).
    static func type(_ password: Data) throws {
        guard AXIsProcessTrusted() else { throw Problem(text: "Nod needs Accessibility to type your password") }
        guard let window = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.loginwindow").first?.processIdentifier,
              let text = String(data: password, encoding: .utf8) else { throw Problem(text: "Couldn't find the lock screen") }
        let source = CGEventSource(stateID: .hidSystemState)
        func press(_ key: CGKeyCode, _ flags: CGEventFlags = [], _ letters: [UInt16] = []) throws {
            for down in [true, false] {
                guard isUp else { throw Problem(text: "Already unlocked") }
                guard let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down) else { throw Problem(text: "Couldn't type") }
                event.flags = flags
                if !letters.isEmpty { event.keyboardSetUnicodeString(stringLength: letters.count, unicodeString: letters) }
                event.postToPid(window)
                Thread.sleep(forTimeInterval: 0.005)
            }
        }
        // clear anything half typed: to the end of the line, then delete back to its start
        try press(0x7C, .maskCommand)
        try press(0x33, .maskCommand)
        for letter in text { try press(0, [], Array(String(letter).utf16)) }
        try press(0x24)
    }
}

/// Watches for the lock screen, looks for a known face, and unlocks.
@MainActor
final class Unlocker: ObservableObject {
    enum Phase: Equatable { case resting, looking, welcome(String), failed(String) }
    @Published private(set) var phase = Phase.resting
    @Published private(set) var locked = false
    /// The Mac didn't take the password. Trying again could get the account locked, so wait for a normal unlock.
    @Published private(set) var refused = false
    @Published private(set) var dark = false

    let prefs: Prefs, vault: Vault, places: Places
    private let camera = Camera()
    private let reader: FaceReader?
    let chime = Chime()
    private var round = 0
    private var keyAge = Double.infinity
    private var typing = false

    init(prefs: Prefs, vault: Vault, places: Places) {
        if prefs.alike < 0.58 { prefs.alike = 0.58 }
        self.prefs = prefs; self.vault = vault; self.places = places
        reader = try? FaceReader()
        let all = DistributedNotificationCenter.default()
        all.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.didLock() } }
        all.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.didUnlock() } }
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.didWakeNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if self?.prefs.onWake == true { self?.wake() } }
            }
        }
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.stop() } }
        }
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.watchKeys() } }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
    }

    /// Why it wouldn't unlock right now, or nil when it's ready.
    var pausedBecause: String? {
        if !prefs.on { return "Turned off" }
        if reader == nil { return "The face model didn't load" }
        if !vault.exists || !prefs.ready { return "Not set up yet" }
        if !vault.isOpen { return "Waiting for Touch ID" }
        if vault.people.contains(where: \.outdated), !vault.people.contains(where: { $0.on && !$0.outdated }) { return "Scan your face again on the Faces page" }
        if !vault.people.contains(where: \.on) { return "No face turned on" }
        if !vault.hasPassword { return "No Mac password saved" }
        if !Camera.allowed { return "Needs the camera" }
        if !AXIsProcessTrusted() { return "Needs Accessibility" }
        if refused { return "Your Mac didn't accept the saved password" }
        if !places.trustedNow { return "Not in a trusted place" }
        return nil
    }

    /// The Mac can wake a moment before it says that it's locked.
    private func wake() {
        camera.prepare(prefs.camera)
        Task {
            for _ in 0..<30 where !LockScreen.isUp { try? await Task.sleep(for: .milliseconds(50)) }
            start()
        }
    }
    private func didLock() {
        locked = true
        // everything slow happens now, so that looking starts at once later
        camera.prepare(prefs.camera)
        if let reader { Task.detached { reader.warmUp() } }
        places.refresh()
        if prefs.onLock { start(after: 1.5) }
    }
    private func didUnlock() {
        locked = false
        refused = false
        if !typing { stop() }
    }
    /// Any key at the lock screen, without needing to know which one.
    private func watchKeys() {
        guard locked, prefs.onKey else { return }
        let age = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown)
        if age < keyAge, keyAge > 1, phase != .looking { start() }
        keyAge = age
    }

    func stop() {
        round += 1
        camera.stop()
        chime.rest()
        phase = .resting
        dark = false
    }

    func start(after wait: Double = 0) {
        guard LockScreen.isUp, phase != .looking else { return }
        round += 1
        let mine = round
        Task {
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard mine == round, LockScreen.isUp else { return }
            if let days = Optional(prefs.closeAfter), days > 0, Date().timeIntervalSince(vault.lastUsed) > Double(days) * 86400 { vault.close() }
            guard let reader, pausedBecause == nil else { return }
            phase = .looking
            if prefs.sound { chime.prepare() }
            let answer = await search(reader, mine)
            guard mine == round else { return }
            camera.stop()
            dark = false
            switch answer {
            case .success(let person): await unlock(as: person, mine)
            case .failure(let problem): phase = .failed(problem.text); chime.rest(); rest(mine, after: 2.5)
            }
        }
    }

    private func search(_ reader: FaceReader, _ mine: Int) async -> Result<Person, Problem> {
        let people = vault.people, smallest = prefs.smallest, need = Float(prefs.alike)
        var live = Liveness(prefs.strictness), inARow: (UUID, Int)?, sawFace = false
        let end = Date().addingTimeInterval(Double(prefs.seconds))
        for await look in looks(reader, smallest: smallest) {
            guard mine == round, Date() < end else { break }
            guard let look else { inARow = nil; continue }
            sawFace = true
            dark = look.brightness < 0.18
            let answer = live.add(look)
            if case .fake(let why) = answer { return .failure(Problem(text: why)) }
            guard let best = Match.best(look.print, among: people), best.score >= need else { inARow = nil; continue }
            inARow = (best.person.id, inARow?.0 == best.person.id ? inARow!.1 + 1 : 1)
            // the same person twice in a row, and really there
            if inARow!.1 >= 2, answer == .real { return .success(best.person) }
        }
        return .failure(Problem(text: !sawFace ? "Didn't see anyone" : inARow != nil ? "Blink or turn your head" : "Didn't recognize you"))
    }

    /// What the camera sees, look by look. nil means no face. Ends by itself when the time is up.
    func looks(_ reader: FaceReader, smallest: Double, checks: Bool = true, endless: Bool = false) -> AsyncStream<Look?> {
        let (stream, out) = AsyncStream.makeStream(of: Look?.self, bufferingPolicy: .bufferingNewest(1))
        camera.start(prefs.camera) { picture in out.yield((try? reader.look(at: picture, smallest: smallest, checks: checks)) ?? nil) }
        let seconds = Double(prefs.seconds) + 1
        // a camera that never starts would otherwise leave this waiting for ever
        let limit = !endless ? Task { try? await Task.sleep(for: .seconds(seconds)); out.finish() } : nil
        out.onTermination = { _ in limit?.cancel() }
        return stream
    }
    var session: Camera { camera }
    var faceReader: FaceReader? { reader }

    private func unlock(as person: Person, _ mine: Int) async {
        typing = true
        defer { typing = false }
        do {
            let password = try vault.password()
            try await Task.detached { try LockScreen.type(password) }.value
        } catch {
            phase = .failed(error.localizedDescription)
            return rest(mine, after: 2.5)
        }
        for _ in 0..<160 {
            if !LockScreen.isUp {
                vault.used()
                phase = .welcome(person.name)
                if prefs.sound { chime.play() }
                return rest(round, after: 1.6)
            }
            try? await Task.sleep(for: .milliseconds(25))
        }
        refused = true
        phase = .failed("Your Mac didn't accept the password")
        rest(round, after: 3)
    }
    private func rest(_ mine: Int, after seconds: Double) {
        Task { try? await Task.sleep(for: .seconds(seconds)); if mine == round { phase = .resting } }
    }

    /// Plays through the animation without the camera or the lock screen.
    func preview() {
        guard !locked else { return }
        round += 1
        let mine = round
        Task {
            for (next, wait) in [(Phase.looking, 1.8), (.welcome(vault.people.first?.name ?? "you"), 1.8), (.looking, 1.2), (.failed("Didn't recognize you"), 1.8), (.resting, 0)] {
                guard mine == round else { return }
                phase = next
                if case .welcome = next, prefs.sound { chime.play() }
                try? await Task.sleep(for: .seconds(wait))
            }
        }
    }
}
