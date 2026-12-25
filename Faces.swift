import AppKit
import CoreML
import Vision

/// What one camera picture says about the face in it. Points are in pixels, from the top left.
struct Look {
    let box: CGRect            // 0...1, from the top left
    let size: CGSize
    let leftEye, rightEye, nose, mouthLeft, mouthRight: CGPoint
    let outline: [CGPoint]     // brows, eyes and lips: roughly one flat plane
    let noseTip: [CGPoint]     // sticks out of that plane
    let openness: Double       // of the eyes, height over width
    let brightness: Double     // of the whole picture, 0...1
    let glare: Double          // part of the face that is pure white
    let framed: Bool           // something phone-shaped sits around the face
    var print: [Float] = []

    private var eyes: CGPoint { CGPoint(x: (leftEye.x + rightEye.x) / 2, y: (leftEye.y + rightEye.y) / 2) }
    var eyeGap: Double { max(1, hypot(rightEye.x - leftEye.x, rightEye.y - leftEye.y)) }
    /// How open the eyes are against the shape of the whole face. Tilting a photo squashes both alike, so this stays put.
    var wideness: Double {
        let mouth = CGPoint(x: (mouthLeft.x + mouthRight.x) / 2, y: (mouthLeft.y + mouthRight.y) / 2)
        return openness / max(0.3, hypot(mouth.x - eyes.x, mouth.y - eyes.y) / eyeGap)
    }
    /// How far the nose points to a side (right of the picture is positive) and down, against the eyes and mouth.
    var turn: CGPoint {
        let mouth = CGPoint(x: (mouthLeft.x + mouthRight.x) / 2, y: (mouthLeft.y + mouthRight.y) / 2)
        // measured along the face's own axes, so tilting the head doesn't count as turning it
        let across = CGVector(dx: (rightEye.x - leftEye.x) / eyeGap, dy: (rightEye.y - leftEye.y) / eyeGap)
        let n = CGVector(dx: nose.x - eyes.x, dy: nose.y - eyes.y), m = CGVector(dx: mouth.x - eyes.x, dy: mouth.y - eyes.y)
        let down = max(1, -m.dx * across.dy + m.dy * across.dx)
        return CGPoint(x: (n.dx * across.dx + n.dy * across.dy) / eyeGap, y: (-n.dx * across.dy + n.dy * across.dx) / down)
    }
}

final class FaceReader: @unchecked Sendable {
    private let model: MLModel
    static let side = 112
    /// Where the model expects eyes, nose and mouth corners.
    private static let places = [CGPoint(x: 38.2946, y: 51.6963), CGPoint(x: 73.5318, y: 51.5014), CGPoint(x: 56.0252, y: 71.7366),
                                 CGPoint(x: 41.5493, y: 92.3655), CGPoint(x: 70.7299, y: 92.2041)]

    init(model url: URL? = Bundle.main.url(forResource: "AuraFace", withExtension: "mlmodelc")) throws {
        guard let url else { throw Problem(text: "The face model is missing from the app.") }
        model = try MLModel(contentsOf: url)
    }

    /// The first look is slower than the rest, so take it before anyone is waiting.
    func warmUp() {
        guard let c = CGContext(data: nil, width: 1280, height: 720, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let empty = c.makeImage() else { return }
        _ = try? look(at: empty, smallest: 0.1)
        let p = FaceReader.places
        _ = try? fingerprint(empty, Look(box: .zero, size: .zero, leftEye: p[0], rightEye: p[1], nose: p[2], mouthLeft: p[3], mouthRight: p[4], outline: [], noseTip: [], openness: 0, brightness: 0, glare: 0, framed: false))
    }

    /// The biggest face close enough to matter, or nil. `checks` adds the slower tests against photos.
    func look(at image: CGImage, smallest: Double, checks: Bool = true) throws -> Look? {
        let size = CGSize(width: image.width, height: image.height)
        let handler = VNImageRequestHandler(cgImage: image)
        let marks = VNDetectFaceLandmarksRequest()
        let shapes = VNDetectRectanglesRequest()
        shapes.minimumAspectRatio = 0.4
        shapes.maximumAspectRatio = 1
        shapes.minimumSize = 0.2
        shapes.minimumConfidence = 0.85
        shapes.maximumObservations = 6
        try handler.perform(checks ? [marks, shapes] : [marks])
        let faces = (marks.results ?? []).filter { $0.boundingBox.width >= smallest && $0.confidence > 0.5 }
        guard let face = faces.max(by: { $0.boundingBox.width < $1.boundingBox.width }), let l = face.landmarks else { return nil }

        func points(_ r: VNFaceLandmarkRegion2D?) -> [CGPoint] { (r?.pointsInImage(imageSize: size) ?? []).map { CGPoint(x: $0.x, y: size.height - $0.y) } }
        func middle(_ p: [CGPoint]) -> CGPoint { CGPoint(x: p.map(\.x).reduce(0, +) / Double(max(1, p.count)), y: p.map(\.y).reduce(0, +) / Double(max(1, p.count))) }
        let eyeA = points(l.leftEye), eyeB = points(l.rightEye), nose = points(l.nose), lips = points(l.outerLips)
        guard eyeA.count > 2, eyeB.count > 2, !nose.isEmpty, let mouthL = lips.min(by: { $0.x < $1.x }), let mouthR = lips.max(by: { $0.x < $1.x }) else { return nil }
        let pupils = [points(l.leftPupil).first ?? middle(eyeA), points(l.rightPupil).first ?? middle(eyeB)].sorted { $0.x < $1.x }
        func open(_ eye: [CGPoint]) -> Double {
            let xs = eye.map(\.x), ys = eye.map(\.y)
            return (ys.max()! - ys.min()!) / max(1, xs.max()! - xs.min()!)
        }
        let b = face.boundingBox
        let box = CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height)
        let light = checks ? FaceReader.light(image, face: box) : (0.5, 0)
        // a phone or a print is only a bit bigger than the face on it; a door or a window behind you is much bigger
        let framed = checks && (shapes.results ?? []).contains { $0.boundingBox.insetBy(dx: -0.01, dy: -0.01).contains(b) && $0.boundingBox.width < b.width * 2.6 }

        var look = Look(box: box, size: size, leftEye: pupils[0], rightEye: pupils[1], nose: middle(nose), mouthLeft: mouthL, mouthRight: mouthR,
                        outline: points(l.leftEyebrow) + points(l.rightEyebrow) + eyeA + eyeB + lips, noseTip: nose,
                        openness: (open(eyeA) + open(eyeB)) / 2, brightness: light.0, glare: light.1, framed: framed)
        look.print = try fingerprint(image, look)
        return look
    }

    private func fingerprint(_ image: CGImage, _ look: Look) throws -> [Float] {
        let from = [look.leftEye, look.rightEye, look.nose, look.mouthLeft, look.mouthRight]
        let h = Double(image.height), side = Double(FaceReader.side)
        // Core Graphics counts from the bottom
        guard let move = FaceReader.fit(from.map { CGPoint(x: $0.x, y: h - $0.y) }, FaceReader.places.map { CGPoint(x: $0.x, y: side - $0.y) }) else { throw Problem(text: "Couldn't line up the face.") }
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, FaceReader.side, FaceReader.side, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        guard let buffer else { throw Problem(text: "Out of memory.") }
        CVPixelBufferLockBaseAddress(buffer, [])
        let c = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: FaceReader.side, height: FaceReader.side, bitsPerComponent: 8,
                          bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        c?.setFillColor(.black)
        c?.fill(CGRect(x: 0, y: 0, width: side, height: side))
        c?.interpolationQuality = .high
        c?.concatenate(move)
        c?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        CVPixelBufferUnlockBaseAddress(buffer, [])
        let out = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["input_image": MLFeatureValue(pixelBuffer: buffer)]))
        guard let v = out.featureValue(for: "embedding")?.multiArrayValue, v.count == 512 else { throw Problem(text: "The face model gave no answer.") }
        return Match.unit((0..<v.count).map { v[$0].floatValue })
    }

    /// The turn, size and shift that best carry one set of points onto another (least squares).
    static func fit(_ a: [CGPoint], _ b: [CGPoint]) -> CGAffineTransform? {
        let n = Double(a.count)
        let ma = CGPoint(x: a.map(\.x).reduce(0, +) / n, y: a.map(\.y).reduce(0, +) / n), mb = CGPoint(x: b.map(\.x).reduce(0, +) / n, y: b.map(\.y).reduce(0, +) / n)
        var same = 0.0, cross = 0.0, spread = 0.0
        for (p, q) in zip(a, b) {
            let px = p.x - ma.x, py = p.y - ma.y, qx = q.x - mb.x, qy = q.y - mb.y
            same += px * qx + py * qy; cross += px * qy - py * qx; spread += px * px + py * py
        }
        guard spread > 1e-6 else { return nil }
        let u = same / spread, v = cross / spread
        return CGAffineTransform(a: u, b: v, c: -v, d: u, tx: mb.x - u * ma.x + v * ma.y, ty: mb.y - v * ma.x - u * ma.y)
    }

    /// How bright the picture is, and how much of the face is blown out, from a small copy.
    private static func light(_ image: CGImage, face: CGRect) -> (Double, Double) {
        let w = 160, h = max(1, 160 * image.height / image.width)
        var px = [UInt8](repeating: 0, count: w * h)
        guard let c = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return (0.5, 0) }
        c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let all = px.reduce(0.0) { $0 + Double($1) } / Double(px.count) / 255
        var white = 0, total = 0
        for y in max(0, Int(face.minY * Double(h)))..<min(h, max(1, Int(face.maxY * Double(h)))) {
            for x in max(0, Int(face.minX * Double(w)))..<min(w, max(1, Int(face.maxX * Double(w)))) { total += 1; if px[y * w + x] >= 252 { white += 1 } }
        }
        return (all, total > 0 ? Double(white) / Double(total) : 0)
    }
}

enum Match {
    static func unit(_ v: [Float]) -> [Float] {
        let length = v.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return length > 0 ? v.map { $0 / length } : v
    }
    static func alike(_ a: [Float], _ b: [Float]) -> Float { a.count == b.count ? zip(a, b).reduce(0) { $0 + $1.0 * $1.1 } : 0 }

    /// Has to be like the person on average and like at least one of their samples; the lower of the two counts.
    static func score(_ print: [Float], _ person: Person) -> Float {
        guard let first = person.samples.first else { return 0 }
        var sum = [Float](repeating: 0, count: first.count)
        for s in person.samples where s.count == sum.count { for i in s.indices { sum[i] += s[i] } }
        return min(alike(print, unit(sum)), person.samples.map { alike(print, $0) }.max() ?? 0)
    }
    static func best(_ print: [Float], among people: [Person]) -> (person: Person, score: Float)? {
        people.filter { $0.on && !$0.outdated }.map { ($0, score(print, $0)) }.max { $0.1 < $1.1 }
    }
}

enum Strictness: String, CaseIterable, Identifiable {
    case off = "Off", light = "Light", heavy = "Heavy"
    var id: String { rawValue }
}

/// Tells a face from a picture of one, over a few seconds of looks.
struct Liveness {
    enum Answer: Equatable { case unsure, real, fake(String) }
    let strictness: Strictness
    private(set) var seen = 0
    private var framed = 0, glare = 0, depth = 0
    private(set) var blinked = false
    private var wide: [Double] = [], shutAt: Int?, shutFrom: Look?
    private var before: [Look] = []
    /// How far the nose has to move against the face, in eye distances. Flat photos stay under half of this.
    static let limit = 0.055
    private(set) var parallax = 0.0

    init(_ strictness: Strictness) { self.strictness = strictness }
    var hasDepth: Bool { depth >= 2 }

    mutating func add(_ look: Look) -> Answer {
        seen += 1
        if strictness == .off { return .real }
        framed = look.framed ? framed + 1 : 0
        glare = look.glare > 0.05 ? glare + 1 : 0
        if framed >= 3 { return .fake("That looks like a photo or a screen") }
        if glare >= 3 { return .fake("Too much glare on your face") }

        // a blink: usually open, then clearly shut, then open again soon after, with the head in about the same place
        let usual = wide.sorted().dropFirst(wide.count / 2).first ?? 0
        if wide.count >= 3, usual > 0.12, look.wideness < usual * 0.5 {
            if shutAt == nil { shutAt = seen; shutFrom = look }
        } else {
            if let at = shutAt, let from = shutFrom, look.wideness > usual * 0.75 {
                let moved = hypot(look.turn.x - from.turn.x, look.turn.y - from.turn.y)
                if seen - at <= 15, moved < 0.12 { blinked = true }
                shutAt = nil
            }
            wide.append(look.wideness)
            if wide.count > 15 { wide.removeFirst() }
        }
        // turning your head moves your nose against the rest of your face; on a flat picture everything moves together
        // measured against a few earlier looks, so a turn counts from wherever your head was
        parallax = before.map { Liveness.bend(from: $0, to: look) }.max() ?? 0
        depth = parallax > Liveness.limit ? depth + 1 : 0
        if before.isEmpty || seen % 6 == 0 && before.count < 5 { before.append(look) }

        if strictness == .light { return seen >= 3 ? .real : .unsure }
        return seen >= 3 && (blinked || hasDepth) ? .real : .unsure
    }

    /// Fits the flat part of the face from one look onto another, with any stretch and slant a tilted picture could
    /// show, and measures how far the nose is from where a picture's nose would be. In eye distances.
    static func bend(from a: Look, to b: Look) -> Double {
        guard a.outline.count == b.outline.count, a.outline.count > 8, a.noseTip.count == b.noseTip.count,
              let x = plane(a.outline, b.outline.map { Double($0.x) }), let y = plane(a.outline, b.outline.map { Double($0.y) }) else { return 0 }
        var dx = 0.0, dy = 0.0
        for (p, q) in zip(a.noseTip, b.noseTip) {
            let flatX: Double = x.0 * p.x + x.1 * p.y + x.2, flatY: Double = y.0 * p.x + y.1 * p.y + y.2
            dx += q.x - flatX
            dy += q.y - flatY
        }
        let n = Double(max(1, a.noseTip.count))
        return hypot(dx / n, dy / n) / b.eyeGap
    }
    private static func plane(_ p: [CGPoint], _ v: [Double]) -> (Double, Double, Double)? {
        let n = Double(p.count)
        var mx = 0.0, my = 0.0
        for q in p { mx += q.x / n; my += q.y / n }
        let mv: Double = v.reduce(0, +) / n
        var xx = 0.0, xy = 0.0, yy = 0.0, xv = 0.0, yv = 0.0
        for (q, w) in zip(p, v) {
            let x: Double = q.x - mx, y: Double = q.y - my, d: Double = w - mv
            xx += x * x; xy += x * y; yy += y * y; xv += x * d; yv += y * d
        }
        let d = xx * yy - xy * xy
        guard abs(d) > 1e-6 else { return nil }
        let a = (xv * yy - yv * xy) / d, b = (yv * xx - xv * xy) / d
        return (a, b, mv - a * mx - b * my)
    }
}
