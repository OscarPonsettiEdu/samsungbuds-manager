import SwiftUI
import simd

/// The hinge of the real case. The camera, the lid's size and its open angle were
/// measured on the photos, which all share one view, so a lid drawn here lands
/// exactly on the photographed one. Units are half a case width, seen from the
/// middle of a 600 × 450 photo of the black Buds4 Pro.
enum CaseHinge {
    static let openAngle = 1.768
    private static let yaw = -0.796, pitch = 0.874, roll = -0.024
    private static let distance = 15.215, zoom = 106.67
    private static let centre = SIMD2(37.79, 65.63)
    static let depth = 0.441, body = 0.542
    private static let back = -1 + 0.06, corner = 3.502

    private static let view: simd_double3x3 = {
        func rows(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>) -> simd_double3x3 { .init(rows: [a, b, c]) }
        let (c1, s1, c2, s2, c3, s3) = (cos(yaw), sin(yaw), cos(pitch), sin(pitch), cos(roll), sin(roll))
        return rows([c3, -s3, 0], [s3, c3, 0], [0, 0, 1])
            * rows([1, 0, 0], [0, s2, -c2], [0, c2, s2])
            * rows([c1, -s1, 0], [s1, c1, 0], [0, 0, 1])
    }()

    /// Turned towards the viewer: x right, y down, z closer.
    static func seen(_ p: SIMD3<Double>) -> SIMD3<Double> { view * p }

    static func point(_ p: SIMD3<Double>) -> CGPoint {
        let q = view * p, w = distance / (distance - q.z)
        return CGPoint(x: centre.x + zoom * q.x * w, y: centre.y + zoom * q.y * w)
    }

    /// A point of the lid, given where it is with the case closed.
    static func lid(_ x: Double, _ y: Double, _ z: Double, angle: Double) -> SIMD3<Double> {
        let (c, s) = (cos(angle), sin(angle)), d = y - back
        // Fully closed, the frame sits on the lip of the body, not on its edge.
        let lip = 0.075 * max(0, 1 - angle / 0.5)
        return [x, back + c * d - s * z, s * d + c * z + lip]
    }

    /// The case's rounded square.
    static let outline: [SIMD2<Double>] = (0..<72).map {
        let a = Double($0) / 72 * 2 * .pi
        let r = pow(pow(abs(cos(a)), corner) + pow(abs(sin(a)), corner), -1 / corner)
        return [r * cos(a), r * sin(a)]
    }

    /// Everything below the hinge.
    static let bodyPath: Path = {
        var points = outline.map { point([$0.x * 1.015, $0.y * 1.015, 0.03]) }
        points += outline.map { point([$0.x * 1.01, $0.y * 1.01, -body * 0.6]) } + outline.map { point([$0.x * 0.9, $0.y * 0.9, -body - 0.05]) }
        return hull(points)
    }()

    static func hull(_ points: [CGPoint]) -> Path {
        let sorted = points.sorted { ($0.x, $0.y) < ($1.x, $1.y) }
        func half(_ list: [CGPoint]) -> [CGPoint] {
            var out: [CGPoint] = []
            for p in list {
                while out.count > 1, (out[out.count - 1].x - out[out.count - 2].x) * (p.y - out[out.count - 2].y)
                        - (out[out.count - 1].y - out[out.count - 2].y) * (p.x - out[out.count - 2].x) <= 0 { out.removeLast() }
                out.append(p)
            }
            return Array(out.dropLast())
        }
        return Path { $0.addLines(half(sorted) + half(sorted.reversed())); $0.closeSubpath() }
    }

    /// Moves the photographed lid, which is nearly flat, from its open angle to
    /// another one. The camera is far enough away for an affine map to fit within a pixel.
    static func warp(to angle: Double) -> CGAffineTransform {
        let corners: [SIMD2<Double>] = [[-1, -1], [1, -1], [1, 1], [-1, 1]]
        /// Centre, and half the way across the lid along and away from the hinge.
        func frame(_ angle: Double) -> CGAffineTransform {
            let p = corners.map { point(lid($0.x, $0.y, depth * 0.35, angle: angle)) }
            return CGAffineTransform(a: (p[1].x + p[2].x - p[0].x - p[3].x) / 4, b: (p[1].y + p[2].y - p[0].y - p[3].y) / 4,
                                     c: (p[2].x + p[3].x - p[0].x - p[1].x) / 4, d: (p[2].y + p[3].y - p[0].y - p[1].y) / 4,
                                     tx: p.map(\.x).reduce(0, +) / 4, ty: p.map(\.y).reduce(0, +) / 4)
        }
        return frame(openAngle).inverted().concatenating(frame(angle))
    }
}

/// The glass lid at any angle, lit from above, drawn in the same view as the photos.
struct GlassLid: View {
    let angle: Double
    /// Frame and glass of the finish.
    let frame: SIMD3<Double>, glass: SIMD3<Double>

    static func finish(_ model: Int) -> (frame: SIMD3<Double>, glass: SIMD3<Double>) {
        switch model {
        case 355, 359: ([0.20, 0.215, 0.245], [0.80, 0.815, 0.83])
        case 361: ([0.975, 0.92, 0.87], [0.80, 0.735, 0.705])
        default: ([0.95, 0.955, 0.965], [0.80, 0.815, 0.84])
        }
    }

    /// Height and size of each level from the frame to the top.
    private static let levels: [SIMD2<Double>] = [[0.10, 1]] + (1...6).map {
        let a = Double($0) / 6 * .pi / 2
        return [0.10 + (CaseHinge.depth - 0.10) * sin(a), 1 - 0.17 * (1 - cos(a))]
    }

    var body: some View {
        Canvas(rendersAsynchronously: false) { context, size in
            // The caller sizes this to the photo, so one unit is one photo pixel.
            context.translateBy(x: size.width / 2, y: size.height / 2)
            context.scaleBy(x: size.width / 600, y: size.height / 450)
            draw(&context)
        }
    }

    private func color(_ c: SIMD3<Double>, _ light: Double, _ alpha: Double) -> GraphicsContext.Shading {
        let v = simd_clamp(c * light, .zero, .one)
        return .color(Color(red: v.x, green: v.y, blue: v.z).opacity(min(1, max(0, alpha))))
    }

    private func draw(_ context: inout GraphicsContext) {
        let ring = CaseHinge.outline, n = ring.count
        func place(_ i: Int, _ z: Double, _ s: Double) -> SIMD3<Double> { CaseHinge.lid(ring[i % n].x * s, ring[i % n].y * s, z, angle: angle) }
        func normal(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>) -> SIMD3<Double> { CaseHinge.seen(simd_normalize(simd_cross(b - a, c - a))) }
        func path(_ points: [SIMD3<Double>]) -> Path { Path { $0.addLines(points.map(CaseHinge.point)); $0.closeSubpath() } }
        let light = simd_normalize(SIMD3(-0.35, -0.8, 0.5))
        let up = normal(place(0, 0, 1), place(18, 0, 1), place(36, 0, 1))
        let outside = up.z > 0
        // Glass is clear over the earbuds and catches the light once it stands up.
        let open = min(1, max(0, angle / CaseHinge.openAngle))
        let clear = 0.16 + 0.62 * pow(open, 1.5)

        /// Tiles run a little over the next ones and replace what is there, so no
        /// seams show and the glass never doubles up.
        func tile(_ q: [SIMD3<Double>]) -> Path {
            let a = (q[1] - q[0]) * 0.18, b = (q[2] - q[1]) * 0.18
            return path([q[0] - a - b, q[1] + a - b, q[2] + a + b, q[3] - a + b])
        }
        func tiles(_ all: [(Path, GraphicsContext.Shading)]) {
            context.drawLayer { layer in
                layer.blendMode = .copy
                for (shape, shading) in all { layer.fill(shape, with: shading) }
            }
        }
        // Once closed, the frame rests on the case and reads as part of it.
        let rest = 1 - min(1, angle / 0.35)

        struct Face { let path: Path; let normal: SIMD3<Double>; let far: Bool }
        var faces: [Face] = []
        for (a, b) in zip(Self.levels, Self.levels.dropFirst()) {
            for i in 0..<n {
                let q = [place(i, a.x, a.y), place(i + 1, a.x, a.y), place(i + 1, b.x, b.y), place(i, b.x, b.y)]
                let v = normal(q[0], q[1], q[2])
                faces.append(Face(path: tile(q), normal: v, far: v.z < 0))
            }
        }
        func glassFaces(far: Bool) {
            tiles(faces.filter { $0.far == far }.map { face in
                let edge = pow(1 - abs(face.normal.z), 2.2)
                let glow = pow(max(0, simd_dot(far ? -face.normal : face.normal, light)), 3)
                return (face.path, color(glass, 0.60 + 0.68 * glow + 0.10 * edge, clear * 0.55 + 0.40 * edge + 0.38 * glow))
            })
        }
        func cap() {
            let top = Self.levels.last!
            let points = (0..<n).map { place($0, top.x, top.y) }
            let shape = path(points), box = shape.boundingRect
            let shine = 0.5 + 0.5 * abs(simd_dot(up, light))
            context.fill(shape, with: .linearGradient(
                Gradient(colors: [Color(red: glass.x, green: glass.y, blue: glass.z).opacity(clear + 0.16 * shine),
                                  Color(red: glass.x * 0.93, green: glass.y * 0.93, blue: glass.z * 0.93).opacity(clear * 0.8)]),
                startPoint: CGPoint(x: box.minX, y: box.minY), endPoint: CGPoint(x: box.maxX, y: box.maxY)))
            // A soft window reflection that slides as the lid turns.
            let x = box.minX + box.width * (0.16 + 0.5 * open)
            let streak = Path { p in
                p.addLines([CGPoint(x: x, y: box.minY), CGPoint(x: x + box.width * 0.24, y: box.minY),
                            CGPoint(x: x - box.width * 0.10, y: box.maxY), CGPoint(x: x - box.width * 0.34, y: box.maxY)])
                p.closeSubpath()
            }
            context.drawLayer { layer in
                layer.clip(to: shape)
                layer.fill(streak, with: .linearGradient(Gradient(colors: [.white.opacity(0.30), .white.opacity(0.04)]),
                                                         startPoint: CGPoint(x: x, y: box.minY), endPoint: CGPoint(x: x, y: box.maxY)))
            }
            context.stroke(shape, with: color([1, 1, 1], 1, 0.35), lineWidth: 1)
        }
        func band(_ z0: Double, _ z1: Double, far: Bool) {
            tiles((0..<n).compactMap { i in
                let q = [place(i, z0, 1.0), place(i + 1, z0, 1.0), place(i + 1, z1, 1.0), place(i, z1, 1.0)]
                let v = normal(q[0], q[1], q[2])
                guard (v.z < 0) == far else { return nil }
                let a = (q[1] - q[0]) * 0.18
                return (path([q[0] - a, q[1] + a, q[2] + a, q[3] - a]), color(frame, 0.78 + 0.5 * max(0, simd_dot(far ? -v : v, light)), 1))
            })
        }
        func annulus() {
            tiles((0..<n).map { i in
                let q = [place(i, 0, 1), place(i + 1, 0, 1), place(i + 1, 0, 0.885), place(i, 0, 0.885)]
                let turn = CaseHinge.seen(simd_normalize(q[0] - q[3]))
                let a = (q[1] - q[0]) * 0.18
                return (path([q[0] - a, q[1] + a, q[2] + a, q[3] - a]), color(frame, 0.95 + 0.35 * simd_dot(turn, light), 1))
            })
            context.stroke(path((0..<n).map { place($0, 0, 0.885) }), with: color(frame, 0.7, 0.8), lineWidth: 1)
        }
        if outside {
            if rest < 1 {
                var under = context
                under.opacity = 1 - rest
                swap(&under, &context)
                annulus(); band(0, 0.10, far: true)
                swap(&under, &context)
            }
            glassFaces(far: true); cap(); glassFaces(far: false)
            band(0, 0.10, far: false)
        } else {
            // Looking into the lid: its top is behind, the frame in front.
            band(0, 0.10, far: false)
            glassFaces(far: false); cap(); glassFaces(far: true)
            band(0, 0.10, far: true); annulus()
        }
        // A thin bright edge keeps the glass readable on any background.
        let silhouette = CaseHinge.hull((0..<n).flatMap { i in Self.levels.map { CaseHinge.point(place(i, $0.x, $0.y)) } })
        context.stroke(silhouette, with: color([1, 1, 1], 1, 0.28), lineWidth: 1.2)
        context.stroke(silhouette, with: color(glass, 0.45, 0.45), lineWidth: 0.8)
    }
}

/// The part of the photo below the hinge, or everything else.
private struct CaseBody: Shape {
    var inverse = false
    func path(in rect: CGRect) -> Path {
        let body = CaseHinge.bodyPath.applying(CaseHinge.fit(rect.size))
        guard inverse else { return body }
        return Path { $0.addRect(rect.insetBy(dx: -rect.width, dy: -rect.height)); $0.addPath(body) }
    }
}

extension CaseHinge {
    /// The photos are shown a little larger than their frame, see `BudsPhoto`.
    static let photoScale = 1.10

    /// From photo pixels around the centre to a view of this size.
    static func fit(_ size: CGSize) -> CGAffineTransform {
        let unit = min(size.width / 600, size.height / 450) * photoScale
        return CGAffineTransform(a: unit, b: 0, c: 0, d: unit, tx: size.width / 2, ty: size.height / 2)
    }
}

/// The photographed case with its lid at any position: 0 closed, 1 open.
struct HingedCase<Photo: View>: View {
    let model: Int
    let lid: Double
    @ViewBuilder let photo: Photo

    var body: some View {
        if lid >= 0.999 || NSImage(named: "Buds-\(model)-empty") == nil {
            photo
        } else {
            GeometryReader { proxy in
                let size = proxy.size, fit = CaseHinge.fit(size), finish = GlassLid.finish(model)
                let angle = CaseHinge.openAngle * max(0, lid)
                // The photographed lid takes over as it reaches its own angle.
                let real = min(1, max(0, (lid - 0.72) / 0.24))
                ZStack {
                    photo.frame(width: size.width, height: size.height).clipShape(CaseBody())
                    GlassLid(angle: angle, frame: finish.frame, glass: finish.glass)
                        .frame(width: 600 * fit.a, height: 450 * fit.a)
                        .opacity(min(1, (1 - real) * 2.5))
                    if real > 0 {
                        photo.frame(width: size.width, height: size.height).clipShape(CaseBody(inverse: true), style: FillStyle(eoFill: true))
                            .transformEffect(fit.inverted().concatenating(CaseHinge.warp(to: angle)).concatenating(fit))
                            .opacity(real)
                    }
                }.frame(width: size.width, height: size.height)
            }
        }
    }
}
