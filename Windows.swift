import AVFoundation
import CoreLocation
import ServiceManagement
import SwiftUI

/// In newer SDKs `@State` is a macro, which needs all of Xcode to build. This is the same thing under another name.
typealias Kept<Value> = SwiftUI.State<Value>

@MainActor
final class Shared: ObservableObject {
    let updates = UpdateMenu()
    let prefs = Prefs(), vault = Vault(), places = Places()
    lazy var unlocker = Unlocker(prefs: prefs, vault: vault, places: places)
    func openVault(_ why: String) async -> String? {
        do { try await vault.open(why); return nil } catch { return error.localizedDescription }
    }
}

// ---- learning a face ----
@MainActor
final class Lesson: ObservableObject {
    @Published var parts: Set<Int> = []     // the 8 directions already seen
    @Published var straight = false
    @Published var hint = "Look straight at the camera"
    private(set) var samples: [[Float]] = []
    private var rest = CGPoint.zero
    private var steady = 0
    var done: Bool { straight && parts.count == 8 }
    var enough: Bool { straight && parts.count >= 4 }

    func add(_ look: Look?) {
        guard !done else { return }
        guard let look else { steady = 0; hint = "Move so the camera can see your face"; return }
        if look.brightness < 0.12 { hint = "It's too dark here"; return }
        if !straight {
            // a moment of holding still, facing the camera
            steady = abs(look.turn.x) < 0.12 ? steady + 1 : 0
            hint = steady > 0 ? "Hold still" : "Look straight at the camera"
            if steady >= 6 { rest = look.turn; samples.append(look.print); straight = true; hint = "Now slowly roll your head in a circle" }
            return
        }
        // someone else walking into view shouldn't end up in your face
        guard Match.alike(look.print, samples[0]) > 0.3 else { hint = "Keep your face in view"; return }
        hint = "Now slowly roll your head in a circle"
        guard let part = Lesson.direction(look.turn, from: rest), !parts.contains(part) else { return }
        parts.insert(part)
        samples.append(look.print)
    }
    /// 0 is to the right on screen, counting clockwise. The preview is a mirror, so left and right swap.
    static func direction(_ turn: CGPoint, from rest: CGPoint) -> Int? {
        let x = -(turn.x - rest.x), y = (turn.y - rest.y) * 1.3
        guard hypot(x, y) > 0.1 else { return nil }
        return (Int((atan2(y, x) / (.pi / 4)).rounded()) + 8) % 8
    }
}

struct LessonView: View {
    let shared: Shared
    let onDone: ([[Float]]) -> Void
    @StateObject private var lesson = Lesson()
    /// Why there is nothing to see, or nil when the camera works.
    @Kept private var trouble: Trouble?
    @Kept private var attempt = 0
    enum Trouble { case notAllowed, noPicture, noModel }

    var body: some View {
        VStack(spacing: 18) {
            ZStack {
                if trouble != nil { Image(systemName: "video.slash.fill").font(.system(size: 52, weight: .bold)).foregroundStyle(.white.opacity(0.6)).accessibilityHidden(true) }
                CameraPreview(session: shared.unlocker.session.session).frame(width: 220, height: 220).clipShape(Circle()).opacity(trouble == nil ? 1 : 0)
                ForEach(0..<8) { i in
                    Circle().trim(from: 0.008, to: 0.117).stroke(lesson.parts.contains(i) ? AnyShapeStyle(Tone.mint) : AnyShapeStyle(.white.opacity(0.18)), style: StrokeStyle(lineWidth: 11, lineCap: .round))
                        .rotationEffect(.degrees(Double(i) * 45 - 22.5)).frame(width: 250, height: 250)
                }.animation(.spring(duration: 0.35, bounce: 0.4), value: lesson.parts).shadow(color: Tone.mint.opacity(lesson.parts.isEmpty ? 0 : 0.5), radius: 10)
            }.frame(height: 262)
            switch trouble {
            case nil:
                Text(lesson.done ? "Got it" : lesson.hint).font(.system(size: 17, weight: .bold, design: .rounded))
                Button("That's enough") { finish() }.buttonStyle(.glass).disabled(!lesson.enough)
            case .notAllowed:
                explain("Nod isn't allowed to use the camera", "Turn Nod on in the Camera list. Already on? Turn it off and on again. macOS forgets this after an update.")
                Button("Open the Camera list") { openPrivacy("Privacy_Camera") }.buttonStyle(.glass)
            case .noPicture:
                explain("No picture from the camera", "Another app may be using it. You can pick a different camera on the Recognition page.")
                Button("Try again") { shared.unlocker.session.stop(); attempt += 1 }.buttonStyle(.glass)
            case .noModel:
                explain("The face model didn't load", "Download Nod again to fix this.")
            }
        }
        // allowed in System Settings in the meantime
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in if trouble == .notAllowed, Camera.allowed { attempt += 1 } }
        .task(id: attempt) {
            guard let reader = shared.unlocker.faceReader else { trouble = .noModel; return }
            guard await Camera.ask() else { trouble = .notAllowed; return }
            trouble = nil
            let patience = Task { try await Task.sleep(for: .seconds(6)); trouble = .noPicture }
            defer { patience.cancel() }
            for await look in shared.unlocker.looks(reader, smallest: 0.12, checks: true, endless: true) {
                patience.cancel()
                trouble = nil
                lesson.add(look)
                if lesson.done { finish(); break }
            }
        }
        .onDisappear { shared.unlocker.session.stop() }
    }
    private func explain(_ title: String, _ more: String) -> some View {
        VStack(spacing: 6) {
            Text(title).font(.system(size: 17, weight: .bold, design: .rounded))
            Text(more).font(.system(size: 13, design: .rounded)).foregroundStyle(.white.opacity(0.75))
        }.multilineTextAlignment(.center).frame(width: 270).fixedSize(horizontal: false, vertical: true)
    }
    private func finish() { shared.unlocker.session.stop(); onDone(lesson.samples) }
}

// ---- first time ----
struct Welcome: View {
    let shared: Shared
    let close: () -> Void
    @ObservedObject var vault: Vault
    @ObservedObject var prefs: Prefs
    @Kept private var step = 0
    @Kept private var problem = ""
    @Kept private var trusted = AXIsProcessTrusted()

    var body: some View {
        VStack(spacing: 20) {
            HStack(spacing: 6) {
                ForEach(0..<6) { i in Capsule().fill(i <= step ? AnyShapeStyle(Tone.main) : AnyShapeStyle(.white.opacity(0.18))).frame(width: i == step ? 28 : 8, height: 8) }
            }.animation(.spring(duration: 0.35, bounce: 0.3), value: step).accessibilityHidden(true)
            switch step {
            case 0:
                FaceSign(phase: .looking).frame(width: 104, height: 104).padding(26).glassEffect(.regular, in: Circle())
                title("Unlock your Mac with your face")
                Text("Nod sees you at the lock screen and types your password for you. Everything stays on this Mac.")
                Label("It's handy, not extra safe. A Mac's camera sees a flat picture, so this is weaker than Touch ID or Face ID. A good video of you, or someone who looks a lot like you, could get in.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color(red: 1, green: 0.8, blue: 0.45)).padding(16).glassEffect(.regular.tint(.orange.opacity(0.18)), in: RoundedRectangle(cornerRadius: 20))
                next("I understand") { step = Camera.allowed ? 2 : 1 }
            case 1:
                symbol("camera.fill"); title("Let Nod use the camera")
                Text("Pictures are looked at for a moment and never saved.")
                next("Allow the camera") {
                    if AVCaptureDevice.authorizationStatus(for: .video) == .denied { openPrivacy("Privacy_Camera") }
                    else if await AVCaptureDevice.requestAccess(for: .video) { step = 2 } else { problem = "Turn Nod on in System Settings, Privacy & Security, Camera." }
                }
            case 2:
                title("Show Nod your face")
                LessonView(shared: shared) { samples in
                    act { try start(); try vault.save(vault.people + [Person(name: NSFullUserName().split(separator: " ").first.map(String.init) ?? "Me", samples: samples)]); step = 3 }
                }
            case 3:
                symbol("key.fill"); title("Your Mac's password")
                Text("macOS doesn't let apps unlock it any other way, so Nod types it for you. It's locked with your Mac's security chip and Touch ID, and never leaves this Mac.")
                PasswordField(vault: vault) { step = 4 }
            case 4:
                symbol("keyboard.fill"); title("Let Nod type at the lock screen")
                Text("Turn Nod on in the Accessibility list. It's the only way to type there.")
                if trusted { Label("Nod is allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                next(trusted ? "Continue" : "Open the list") {
                    if trusted { prefs.ready = true; step = 5 } else { _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) }
                }
            default:
                FaceSign(phase: .welcome("")).frame(width: 104, height: 104).padding(26).glassEffect(.regular, in: Circle())
                title("You're ready")
                Text("Lock your Mac with Control, Command and Q, then press any key and look at the camera. Blink, or turn your head a little.")
                next("Done", close)
            }
            if !problem.isEmpty { Text(problem).foregroundStyle(.red) }
        }
        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        .font(.system(size: 14, design: .rounded)).padding(.horizontal, 36).padding(.top, 14).padding(.bottom, 34).frame(width: 480)
        .background { Aurora() }.preferredColorScheme(.dark).tint(Tone.mint)
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in trusted = AXIsProcessTrusted() }
        .task { if vault.exists, !vault.isOpen { problem = await shared.openVault("finish setting up Nod") ?? "" } }
    }
    private func start() throws { if !vault.exists { try vault.create() } }
    private func title(_ t: String) -> some View { Text(t).font(.system(size: 30, weight: .heavy, design: .rounded)) }
    private func symbol(_ s: String) -> some View { Image(systemName: s).font(.system(size: 44, weight: .bold)).foregroundStyle(Tone.main).frame(width: 104, height: 104).glassEffect(.regular, in: Circle()) }
    private func next(_ t: String, _ action: @escaping () async -> Void) -> some View {
        Button { problem = ""; Task { await action() } } label: { Text(t).font(.system(size: 15, weight: .heavy, design: .rounded)).foregroundStyle(Tone.deep).frame(minWidth: 160).padding(.vertical, 5) }.controlSize(.large).buttonStyle(.glassProminent).keyboardShortcut(.defaultAction)
    }
    private func act(_ work: () throws -> Void) { do { try work(); problem = "" } catch { problem = error.localizedDescription } }
}

func openPrivacy(_ part: String) { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(part)")!) }

struct PasswordField: View {
    @ObservedObject var vault: Vault
    let onSaved: () -> Void
    @Kept private var password = ""
    @Kept private var message = ""
    @Kept private var checking = false
    var body: some View {
        VStack {
            HStack {
                SecureField("Mac password", text: $password).textFieldStyle(.plain).padding(.horizontal, 14).frame(width: 230, height: 34).glassEffect(.regular, in: Capsule()).onSubmit(save)
                Button("Save", action: save).buttonStyle(.glass).controlSize(.large).disabled(password.isEmpty || checking)
            }
            if !message.isEmpty { Text(message).foregroundStyle(.red) }
        }
    }
    private func save() {
        let typed = password
        checking = true
        Task {
            let right = await Task.detached { Vault.isMacPassword(typed) }.value
            checking = false
            guard right else { message = "That isn't this Mac's password."; return }
            do { try vault.setPassword(typed); password = ""; message = ""; onSaved() } catch { message = error.localizedDescription }
        }
    }
}

// ---- settings ----
struct UpdateRow: View {
    @ObservedObject var updates: UpdateMenu
    var body: some View {
        LabeledContent("Updates") { Button(updates.status.title) { updates.act() }.disabled(!updates.status.isEnabled) }
        Text("macOS asks for the camera and Accessibility again after each update.").font(.caption).foregroundStyle(.secondary)
    }
}

struct Settings: View {
    let shared: Shared
    @ObservedObject var vault: Vault
    @ObservedObject var prefs: Prefs
    @ObservedObject var places: Places
    @ObservedObject var unlocker: Unlocker
    @Kept private var learning: UUID?
    @Kept private var problem = ""
    @Kept private var login = SMAppService.mainApp.status == .enabled
    @Kept private var trying: String?
    @Kept private var sure = false
    @Kept private var newPassword = false
    @Kept private var renaming: UUID?
    @Kept private var renameOpen = false
    @Kept private var newName = ""
    @Kept private var page = 0
    @Kept private var tick = 0

    var body: some View {
        VStack(spacing: 0) {
            PageBar(pages: [("General", "gearshape.fill"), ("Faces", "face.smiling.inverse"), ("Recognition", "eye.fill"), ("Places", "location.fill"), ("Privacy", "lock.fill")], page: $page).padding(.top, 42).padding(.bottom, 14)
            hero.padding(.horizontal, 20)
            Group {
                switch page {
                case 0: general
                case 1: if vault.isOpen { faces } else { closed }
                case 2: recognition
                case 3: placesPage
                default: privacy
                }
            }.formStyle(.grouped).scrollContentBackground(.hidden).fontDesign(.rounded).frame(maxHeight: .infinity).transition(.opacity).id(page)
            if !problem.isEmpty { Text(problem).foregroundStyle(Tone.coral).padding(10) }
        }.frame(width: 520, height: 700).ignoresSafeArea(edges: .top).tag(tick)
        .background { Aurora() }.preferredColorScheme(.dark).tint(Tone.mint)
        // permissions change in System Settings without telling anyone
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in tick += 1 }
        .sheet(item: Binding(get: { learning.map { Wrapped(id: $0) } }, set: { learning = $0?.id })) { who in
            VStack {
                LessonView(shared: shared) { samples in
                    learning = nil
                    var list = vault.people
                    if let i = list.firstIndex(where: { $0.id == who.id }) {
                        if list[i].outdated { list[i].samples = samples; list[i].model = Person.current } else { list[i].samples += samples }
                    } else { list.append(Person(name: "Face \(list.count + 1)", samples: samples)) }
                    act { try vault.save(list) }
                }
                Button("Cancel") { learning = nil }
            }.padding(28).background { Aurora() }.preferredColorScheme(.dark).tint(Tone.mint)
        }
    }
    struct Wrapped: Identifiable { let id: UUID }

    /// The state of things at a glance, with the main switch.
    private var hero: some View {
        let paused = unlocker.pausedBecause
        return HStack(spacing: 18) {
            FaceSign(phase: paused == nil ? .welcome("") : prefs.on ? .failed("") : .resting).frame(width: 62, height: 62)
            VStack(alignment: .leading, spacing: 3) {
                Text(paused == nil ? "Ready" : "Paused").font(.system(size: 28, weight: .heavy, design: .rounded))
                Text(paused ?? "Look at your Mac to unlock it").font(.system(size: 13, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.75))
            }
            Spacer()
            Toggle("Unlock with my face", isOn: $prefs.on).labelsHidden().toggleStyle(.switch).controlSize(.extraLarge)
        }.padding(20).glassEffect(.regular.tint((paused == nil ? Tone.mint : prefs.on ? Tone.coral : .gray).opacity(0.14)), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
    }
    private func askForCamera() {
        if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined { Task { _ = await AVCaptureDevice.requestAccess(for: .video); tick += 1 } }
        else { openPrivacy("Privacy_Camera") }
    }

    private var closed: some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.fill").font(.system(size: 40, weight: .bold)).foregroundStyle(Tone.main).frame(width: 96, height: 96).glassEffect(.regular, in: Circle())
            Text("Nod is locked").font(.system(size: 24, weight: .heavy, design: .rounded))
            Button { Task { problem = await shared.openVault("open Nod") ?? "" } } label: { Label("Open with Touch ID", systemImage: "touchid").font(.system(size: 14, weight: .heavy, design: .rounded)).foregroundStyle(Tone.deep) }.controlSize(.large).buttonStyle(.glassProminent)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var general: some View {
        Form {
            Section {
                if !vault.isOpen, vault.exists { Button("Open with Touch ID") { Task { problem = await shared.openVault("turn on face unlock") ?? "" } } }
                if !AXIsProcessTrusted() { Button("Allow Nod in Accessibility") { openPrivacy("Privacy_Accessibility") }
                    Text("Already on in the list? Remove Nod with the minus button, then add it again. macOS asks for this after each new version.").font(.caption).foregroundStyle(.secondary) }
                if !Camera.allowed { Button("Allow the camera") { askForCamera() } }
            }
            Section("Start looking") {
                Toggle("When the Mac wakes", isOn: $prefs.onWake)
                Toggle("When I press a key at the lock screen", isOn: $prefs.onKey)
                Toggle("When my mouse is on the pill", isOn: $prefs.onHover)
                Toggle("As soon as it locks", isOn: $prefs.onLock)
                if prefs.onLock { Text("If you're still sitting there, your Mac will unlock again right away.").font(.caption).foregroundStyle(.secondary) }
            }
            Section("Animation") {
                Picker("Style", selection: $prefs.style) { ForEach(PillStyle.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
                Button("Preview") { unlocker.preview() }.disabled(prefs.style == .none)
                Toggle("Play a sound when it unlocks", isOn: $prefs.sound).onChange(of: prefs.sound) { _, on in if on { unlocker.chime.play() } }
                Toggle("Light up the edges of the screen when it's dark", isOn: $prefs.edgeLight)
            }
            Section {
                Toggle("Open at login", isOn: Binding(get: { login }, set: { on in
                    act { try on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() }
                    login = SMAppService.mainApp.status == .enabled
                }))
                Toggle("Show in the menu bar", isOn: $prefs.menuBar)
                UpdateRow(updates: shared.updates)
            }
        }
    }

    private var faces: some View {
        Form {
            Section {
                ForEach(vault.people) { person in
                    HStack {
                        Text(person.name).lineLimit(1)
                        Button("Rename \(person.name)", systemImage: "pencil") { rename(person) }.labelStyle(.iconOnly).buttonStyle(.borderless).help("Rename")
                        Spacer()
                        if person.outdated { Button("Scan again") { learn(person.id) }.buttonStyle(.glass) }
                        else { Text("\(person.samples.count) \(person.samples.count == 1 ? "look" : "looks")").foregroundStyle(.secondary) }
                        Toggle("On", isOn: Binding(get: { person.on }, set: { on in change(person) { $0.on = on } })).labelsHidden().toggleStyle(.switch)
                        Menu("More", systemImage: "ellipsis.circle") {
                            Button("Rename…") { rename(person) }
                            if !person.outdated { Button("Add glasses, a hat or other light…") { learn(person.id) } }
                            Button("Delete", role: .destructive) { act { try vault.save(vault.people.filter { $0.id != person.id }) } }
                        }.labelStyle(.iconOnly).menuStyle(.borderlessButton).fixedSize()
                    }
                }
                Button("Add a face…") { learn(UUID()) }
            } footer: { Text("Everyone here can unlock your Mac and see everything on it.") }
            Section("Try it") {
                Button(trying == nil ? "Check that it knows me" : "Stop") { trying == nil ? test() : stopTest() }
                if let trying { Text(trying).monospacedDigit() }
            }
        }.onDisappear(perform: stopTest)
        .alert("Rename this face", isPresented: $renameOpen) {
            TextField("Name", text: $newName)
            Button("Save", action: saveName)
            Button("Cancel", role: .cancel) {}
        }
    }
    private func rename(_ person: Person) { newName = person.name; renaming = person.id; renameOpen = true }
    /// An empty name keeps the old one.
    private func saveName() {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let person = vault.people.first(where: { $0.id == renaming }) else { return }
        change(person) { $0.name = name }
    }
    /// Someone at an unlocked Mac shouldn't be able to add themselves.
    private func learn(_ id: UUID) { Task { if let p = await shared.openVault("add a face") { problem = p } else { problem = ""; learning = id } } }
    private func change(_ person: Person, _ edit: (inout Person) -> Void) {
        var list = vault.people
        guard let i = list.firstIndex(where: { $0.id == person.id }) else { return }
        edit(&list[i])
        act { try vault.save(list) }
    }
    private func test() {
        guard let reader = unlocker.faceReader else { return }
        trying = "Looking…"
        Task {
            guard await Camera.ask() else { trying = "Nod isn't allowed to use the camera. Turn it on under General."; return }
            var live = Liveness(prefs.strictness)
            for await look in unlocker.looks(reader, smallest: prefs.smallest, checks: true, endless: true) {
                guard trying != nil else { break }
                guard let look else { trying = "No face, or too far away"; continue }
                let answer = live.add(look)
                let best = Match.best(look.print, among: vault.people)
                let known = (best?.score ?? 0) >= Float(prefs.alike)
                let real = switch answer { case .real: "real"; case .unsure: "blink or turn your head"; case .fake(let why): why.lowercased() }
                trying = "\(known ? best!.person.name : "Not sure who this is"), \(Int((best?.score ?? 0) * 100))% alike (needs \(Int(prefs.alike * 100))%)\nReal face check: \(real)"
            }
        }
    }
    private func stopTest() { if trying != nil { trying = nil; unlocker.session.stop() } }

    private var recognition: some View {
        Form {
            Section("How alike it has to be") {
                Picker("Match", selection: $prefs.alike) { Text("Relaxed").tag(0.58); Text("Standard").tag(0.63); Text("Strict").tag(0.7) }.pickerStyle(.segmented)
                Text("Strict makes it harder for someone who looks like you, and it may miss you more often.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Tell a face from a photo") {
                Picker("Checks", selection: $prefs.strictness) { ForEach(Strictness.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
                Text(checksMean).font(.caption).foregroundStyle(prefs.strictness == .off ? .red : .secondary)
            }
            Section("Camera") {
                Picker("Use", selection: $prefs.camera) { Text("Automatic").tag(""); ForEach(Camera.all, id: \.uniqueID) { Text($0.localizedName).tag($0.uniqueID) } }
                Picker("How close", selection: $prefs.smallest) { Text("Close").tag(0.22); Text("Normal").tag(0.15); Text("Far").tag(0.08) }.pickerStyle(.segmented)
                Stepper("Look for \(prefs.seconds) seconds", value: $prefs.seconds, in: 3...20)
            }
        }
    }

    private var checksMean: String {
        switch prefs.strictness {
        case .off: "A photo of you can unlock your Mac."
        case .light: "Turns away phones, prints and screen glare. Doesn't need you to move."
        case .heavy: "Also waits for a blink or a small turn of your head. A video of you could still get in."
        }
    }

    private var placesPage: some View {
        Form {
            Section {
                Toggle("Only in places I trust", isOn: $places.on)
                if places.on {
                    LabeledContent("Right now") { Text(places.trustedNow ? "Trusted" : "Not trusted, so paused").foregroundStyle(places.trustedNow ? Tone.mint : .orange) }
                    if places.status == .denied { Button("Allow location") { openPrivacy("Privacy_LocationServices") } }
                }
            } footer: { Text("Uses your location to know the Wi-Fi's name and where you are. It stays on this Mac.") }
            if places.on {
                Section("Wi-Fi") {
                    ForEach(places.networks, id: \.self) { n in row(n, "wifi") { places.networks.removeAll { $0 == n } } }
                    if let now = places.network, !places.networks.contains(now) { Button("Trust “\(now)”") { places.networks.append(now) } }
                    else if places.network == nil { Text("Not on Wi-Fi, or location isn't allowed yet.").foregroundStyle(.secondary) }
                }
                Section("Within 100 meters of") {
                    ForEach(places.spots) { s in row(s.name, "location.fill") { places.spots.removeAll { $0.id == s.id } } }
                    if let here = places.here {
                        Button("Trust where I am now") { places.spots.append(Spot(name: "Place \(places.spots.count + 1)", latitude: here.coordinate.latitude, longitude: here.coordinate.longitude)) }
                    } else { Text("Waiting for your location.").foregroundStyle(.secondary) }
                }
            }
        }
    }
    private func row(_ name: String, _ symbol: String, remove: @escaping () -> Void) -> some View {
        HStack { Label(name, systemImage: symbol); Spacer(); Button("Remove", systemImage: "minus.circle", action: remove).labelStyle(.iconOnly).buttonStyle(.plain) }
    }

    private var privacy: some View {
        Form {
            Section("Mac password") {
                LabeledContent("Saved") { Text(vault.hasPassword ? "Yes" : "No") }
                if vault.isOpen {
                    if newPassword || !vault.hasPassword { PasswordField(vault: vault) { newPassword = false } }
                    else {
                        Button("Change…") { newPassword = true }
                        Button("Delete the password", role: .destructive) { act { try vault.removePassword() } }
                    }
                } else { Button("Open with Touch ID") { Task { problem = await shared.openVault("change your saved password") ?? "" } } }
            }
            Section("Ask for Touch ID again") {
                Picker("After this long without unlocking", selection: $prefs.closeAfter) { Text("7 days").tag(7); Text("14 days").tag(14); Text("30 days").tag(30); Text("Never").tag(0) }
                Text("It also asks each time Nod starts, such as after a restart.").font(.caption).foregroundStyle(.secondary)
                if vault.isOpen { Button("Lock Nod now") { vault.close() } }
            }
            Section {
                Button("Delete everything…", role: .destructive) { sure = true }
                    .confirmationDialog("Delete your faces and your saved password?", isPresented: $sure) {
                        Button("Delete everything", role: .destructive) { act { try vault.deleteEverything(); prefs.ready = false } }
                    } message: { Text("This can't be undone.") }
            } footer: { Text("Your face is kept as numbers, not pictures. Faces and password are encrypted, and nothing is sent anywhere.") }
        }
    }
    private func act(_ work: () throws -> Void) { do { try work(); problem = "" } catch { problem = error.localizedDescription } }
}
