import AppKit
import Combine
import SwiftUI

enum PillStyle: String, CaseIterable, Identifiable { case original = "Original", minimal = "Minimal", none = "None"; var id: String { rawValue } }

/// Puts windows above the lock screen, which macOS has no public way to do. If Apple changes it, Nod still unlocks,
/// only without showing anything. The way of doing this comes from Glance by Jonathan Zhou (see THIRD-PARTY.md).
@MainActor
final class AboveLock {
    static let shared = AboveLock()
    private typealias One = @convention(c) () -> Int32
    private typealias Three = @convention(c) (Int32, Int32, Int32) -> Int32
    private typealias List = @convention(c) (Int32, CFArray) -> Int32
    private typealias Move = @convention(c) (Int32, Int32, CFArray, Int32) -> Int32
    private var put: ((Int) -> Void)?

    private init() {
        guard let lib = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight", RTLD_NOW),
              let main = dlsym(lib, "SLSMainConnectionID"), let create = dlsym(lib, "SLSSpaceCreate"), let level = dlsym(lib, "SLSSpaceSetAbsoluteLevel"),
              let show = dlsym(lib, "SLSShowSpaces"), let move = dlsym(lib, "SLSSpaceAddWindowsAndRemoveFromSpaces") else { return }
        let me = unsafeBitCast(main, to: One.self)()
        let space = unsafeBitCast(create, to: Three.self)(me, 1, 0)
        _ = unsafeBitCast(level, to: Three.self)(me, space, 400) // where notifications sit on the lock screen
        _ = unsafeBitCast(show, to: List.self)(me, [space] as CFArray)
        put = { _ = unsafeBitCast(move, to: Move.self)(me, space, [$0] as CFArray, 7) }
    }
    func raise(_ window: NSWindow) { put?(window.windowNumber) }
}

/// The black pill at the top of the screen, or around the notch, and the light around the edges.
@MainActor
final class PillWindow {
    private let unlocker: Unlocker
    private let pill: NSPanel, light: NSPanel
    private var watching: Set<AnyCancellable> = []
    private var hovering = false
    static let size = NSSize(width: 460, height: 230)

    init(_ unlocker: Unlocker) {
        self.unlocker = unlocker
        func make(_ view: some View) -> NSPanel {
            let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.contentView = NSHostingView(rootView: view)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.ignoresMouseEvents = true
            p.hidesOnDeactivate = false
            p.level = .screenSaver
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            return p
        }
        pill = make(PillView(unlocker: unlocker, prefs: unlocker.prefs))
        light = make(EdgeLight(unlocker: unlocker))
        Publishers.CombineLatest3(unlocker.$phase, unlocker.$locked, unlocker.$dark).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.update() } }.store(in: &watching)
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.hover() } }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
    }

    /// The built-in screen with the notch if there is one, otherwise the main one.
    static var screen: NSScreen? { NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.screens.first }
    static var notch: CGSize? {
        guard let s = screen, s.safeAreaInsets.top > 0, let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea else { return nil }
        return CGSize(width: s.frame.width - l.width - r.width, height: s.safeAreaInsets.top)
    }

    private func update() {
        guard let screen = PillWindow.screen else { return }
        let prefs = unlocker.prefs
        let ready = unlocker.locked && unlocker.pausedBecause == nil
        if prefs.style != .none, ready || unlocker.phase != .resting {
            let s = PillWindow.size
            pill.setFrame(NSRect(x: screen.frame.midX - s.width / 2, y: screen.frame.maxY - s.height, width: s.width, height: s.height), display: true)
            pill.orderFrontRegardless()
            if unlocker.locked { AboveLock.shared.raise(pill) }
        } else if pill.isVisible {
            // time for the closing animation
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in if unlocker.phase == .resting, !unlocker.locked { pill.orderOut(nil) } }
        }
        if prefs.edgeLight, unlocker.dark, unlocker.phase == .looking {
            light.setFrame(screen.frame, display: true)
            light.orderFrontRegardless()
            if unlocker.locked { AboveLock.shared.raise(light) }
        } else { light.orderOut(nil) }
    }

    /// Resting the mouse on the pill tries again.
    private func hover() {
        guard unlocker.locked, unlocker.prefs.onHover, let screen = PillWindow.screen else { hovering = false; return }
        let inside = NSRect(x: screen.frame.midX - 110, y: screen.frame.maxY - 60, width: 220, height: 61).contains(NSEvent.mouseLocation)
        if inside, !hovering {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            unlocker.start()
        }
        hovering = inside
    }
}

struct EdgeLight: View {
    @ObservedObject var unlocker: Unlocker
    var body: some View {
        ZStack {
            Rectangle().strokeBorder(Color(red: 1, green: 0.96, blue: 0.88), lineWidth: 100).blur(radius: 26)
            Rectangle().strokeBorder(.white, lineWidth: 30).blur(radius: 8)
        }.ignoresSafeArea()
            .opacity(unlocker.dark ? 1 : 0).animation(.easeInOut(duration: 0.25), value: unlocker.dark)
    }
}

struct PillView: View {
    @ObservedObject var unlocker: Unlocker
    @ObservedObject var prefs: Prefs
    private var phase: Unlocker.Phase { unlocker.phase }

    var body: some View {
        let notch = PillWindow.notch
        let big = prefs.style == .original && phase != .resting
        let base = notch ?? CGSize(width: 92, height: 38)
        let words: String? = switch phase { case .failed(let why): why; case .welcome(let name): "Hi, \(name)"; default: nil }
        let width = big ? (words == nil ? max(base.width, 132) : 290) : phase == .resting ? base.width : base.width + (notch == nil ? 24 : 80)
        let height = big ? (words == nil ? 132 : 158) + (notch?.height ?? 0) * 0.5 : base.height
        let radius: CGFloat = big ? 44 : notch != nil ? 11 : 19
        ZStack {
            if big {
                VStack(spacing: 11) {
                    FaceSign(phase: phase).frame(width: 76, height: 76)
                    if let words {
                        Text(words).font(.system(size: 19, weight: .heavy, design: .rounded)).foregroundStyle(.white)
                            .lineLimit(1).minimumScaleFactor(0.6).padding(.horizontal, 20).shadow(color: .black.opacity(0.35), radius: 4)
                    }
                }.padding(.top, (notch?.height ?? 0) * 0.5).transition(.scale(scale: 0.4).combined(with: .opacity))
            } else {
                HStack { FaceSign(phase: phase).frame(width: 22, height: 22); if notch != nil { Spacer() } }.padding(.horizontal, 12)
                    .transition(.opacity)
            }
        }
        .frame(width: width, height: height)
        .modifier(PillBack(radius: radius, notch: notch != nil, glow: glow))
        .modifier(Shake(amount: isFailed ? 1 : 0)).animation(.linear(duration: isFailed ? 0.45 : 0), value: isFailed)
        .padding(.top, notch == nil ? 10 : 0)
        .frame(width: PillWindow.size.width, height: PillWindow.size.height, alignment: .top)
        .opacity(phase == .resting && !unlocker.locked ? 0 : 1)
        .animation(.spring(duration: 0.38, bounce: 0.36), value: phase)
        .environment(\.colorScheme, .dark)
    }
    private var isFailed: Bool { if case .failed = phase { true } else { false } }
    private var glow: Color? { switch phase { case .resting: nil; case .looking: Tone.sky; case .welcome: Tone.mint; case .failed: Tone.coral } }
}

/// Glass that takes on the color of what's happening. Around a real notch it has to be black, to blend in.
struct PillBack: ViewModifier {
    let radius: CGFloat, notch: Bool, glow: Color?
    func body(content: Content) -> some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: notch ? 0 : radius, bottomLeadingRadius: radius, bottomTrailingRadius: radius, topTrailingRadius: notch ? 0 : radius, style: .continuous)
        if notch { content.background(.black, in: shape) }
        else {
            content
                .background { shape.fill(LinearGradient(colors: [.black.opacity(0.62), (glow ?? .black).mix(with: .black, by: 0.55).opacity(0.6)], startPoint: .top, endPoint: .bottom)) }
                .glassEffect(.regular.tint(.black.opacity(0.3)), in: shape)
                .overlay { shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.55), .white.opacity(0.06), (glow ?? .white).opacity(0.7)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1.2) }
                .shadow(color: (glow ?? .clear).opacity(0.55), radius: 18, y: 4)
        }
    }
}

struct Shake: GeometryEffect {
    var amount: CGFloat
    var animatableData: CGFloat { get { amount } set { amount = newValue } }
    func effectValue(size: CGSize) -> ProjectionTransform { ProjectionTransform(CGAffineTransform(translationX: amount < 1 ? 11 * sin(amount * .pi * 6) : 0, y: 0)) }
}
