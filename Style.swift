import SwiftUI

enum Tone {
    static let mint = Color(red: 0.22, green: 0.96, blue: 0.68)
    static let sky = Color(red: 0.20, green: 0.72, blue: 1.0)
    static let coral = Color(red: 1.0, green: 0.42, blue: 0.33)
    static let deep = Color(red: 0.02, green: 0.07, blue: 0.12)
    static let main = LinearGradient(colors: [mint, sky], startPoint: .topLeading, endPoint: .bottomTrailing)
}

/// The colored light behind Nod's windows, which the glass picks up.
struct Aurora: View {
    var body: some View {
        MeshGradient(width: 3, height: 3,
                     points: [[0, 0], [0.5, 0], [1, 0], [0, 0.45], [0.62, 0.38], [1, 0.5], [0, 1], [0.45, 1], [1, 1]],
                     colors: [Color(red: 0.02, green: 0.42, blue: 0.42), Color(red: 0.02, green: 0.26, blue: 0.42), Color(red: 0.07, green: 0.20, blue: 0.55),
                              Color(red: 0.02, green: 0.20, blue: 0.27), Color(red: 0.03, green: 0.12, blue: 0.24), Color(red: 0.10, green: 0.12, blue: 0.36),
                              Tone.deep, Color(red: 0.02, green: 0.12, blue: 0.18), Color(red: 0.03, green: 0.20, blue: 0.28)])
            .ignoresSafeArea()
    }
}

struct Smile: Shape {
    var mood: CGFloat
    var animatableData: CGFloat { get { mood } set { mood = newValue } }
    func path(in r: CGRect) -> Path {
        Path {
            $0.move(to: CGPoint(x: r.minX, y: r.midY - r.height * mood * 0.25))
            $0.addQuadCurve(to: CGPoint(x: r.maxX, y: r.midY - r.height * mood * 0.25), control: CGPoint(x: r.midX, y: r.midY + r.height * mood * 0.75))
        }
    }
}

/// Nod's own little face: it looks around while searching, beams when it knows you, and frowns when it doesn't.
struct FaceSign: View {
    let phase: Unlocker.Phase
    @Environment(\.accessibilityReduceMotion) private var still
    private var colors: [Color] {
        switch phase { case .welcome: [Tone.mint, Color(red: 0.72, green: 1, blue: 0.5)]; case .failed: [Tone.coral, .orange]; case .looking: [Tone.mint, Tone.sky]; case .resting: [.white, .white] }
    }
    private var mood: CGFloat { switch phase { case .welcome: 1; case .failed: -0.75; default: 0.4 } }
    private var happy: Bool { if case .welcome = phase { true } else { false } }

    var body: some View {
        GeometryReader { g in
            let s = min(g.size.width, g.size.height), line = s * 0.085, looking = phase == .looking && !still
            let paint = LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
            ZStack {
                Circle().strokeBorder(paint.opacity(phase == .looking ? 0.22 : 1), lineWidth: line)
                // a ring that bursts outward when it knows you
                Circle().stroke(paint, lineWidth: line * 0.6).scaleEffect(happy ? 1.45 : 1).opacity(happy ? 0 : phase == .looking ? 0.01 : 0)
                    .animation(.easeOut(duration: 0.6), value: happy)
                TimelineView(.animation(paused: !looking)) { time in
                    let t = looking ? time.date.timeIntervalSinceReferenceDate : 0
                    ZStack {
                        if phase == .looking {
                            Circle().inset(by: line / 2).trim(from: 0, to: 0.3).stroke(paint, style: StrokeStyle(lineWidth: line, lineCap: .round))
                                .rotationEffect(.radians((t * 6).truncatingRemainder(dividingBy: .pi * 2)))
                        }
                        VStack(spacing: s * 0.07) {
                            HStack(spacing: s * 0.17) {
                                ForEach(0..<2) { _ in Capsule().fill(paint).frame(width: s * 0.105, height: s * 0.17 * (looking && t.truncatingRemainder(dividingBy: 1.8) < 0.13 ? 0.2 : 1)).frame(height: s * 0.17) }
                            }
                            Smile(mood: mood).stroke(paint, style: StrokeStyle(lineWidth: line, lineCap: .round)).frame(width: s * 0.36, height: s * 0.2)
                        }.offset(x: looking ? sin(t * 3.2) * s * 0.075 : 0, y: s * 0.03 + (looking ? sin(t * 6.4) * s * 0.025 : 0))
                    }.frame(width: s, height: s)
                }
            }
            .frame(width: s, height: s).position(x: g.size.width / 2, y: g.size.height / 2)
            .shadow(color: phase == .resting ? .clear : colors[0].opacity(0.6), radius: s * 0.1)
        }
        .animation(.spring(duration: 0.4, bounce: 0.45), value: mood)
        .accessibilityHidden(true)
    }
}

/// A floating glass bar of pages; the lit part slides to the one you pick.
struct PageBar: View {
    let pages: [(String, String)]
    @Binding var page: Int
    @Namespace private var space
    var body: some View {
        HStack(spacing: 2) {
            ForEach(pages.indices, id: \.self) { i in
                Button { withAnimation(.spring(duration: 0.32, bounce: 0.3)) { page = i } } label: {
                    VStack(spacing: 4) {
                        Image(systemName: pages[i].1).font(.system(size: 17, weight: .bold)).frame(height: 20)
                        Text(pages[i].0).font(.system(size: 11, weight: .bold, design: .rounded))
                    }
                    .foregroundStyle(page == i ? AnyShapeStyle(Tone.deep) : AnyShapeStyle(.white.opacity(0.8)))
                    .frame(width: 88, height: 50)
                    .background { if page == i { Capsule().fill(Tone.main).shadow(color: Tone.mint.opacity(0.5), radius: 10).matchedGeometryEffect(id: "lit", in: space) } }
                    .contentShape(Capsule())
                }.buttonStyle(.plain).accessibilityAddTraits(page == i ? .isSelected : [])
            }
        }.padding(5).glassEffect(.regular, in: Capsule())
    }
}
