import AppKit
import SwiftUI
import simd

struct PartyTavernScene: View {
    private static let image: NSImage? = {
        let developmentBundle = Bundle.main.bundleURL.appendingPathComponent("TableScribe_TableScribe.bundle")
        guard let url = Bundle.main.url(forResource: "PartyTavern", withExtension: "jpg")
            ?? Bundle(url: developmentBundle)?.url(forResource: "PartyTavern", withExtension: "jpg") else { return nil }
        return NSImage(contentsOf: url)
    }()

    let clock: TavernVisibleClock
    @State private var schedule = TavernRollSchedule()
    @State private var drawing = false

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color(red: 0.18, green: 0.17, blue: 0.14)
                if let image = Self.image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width + 16, height: proxy.size.height + 16)
                        .blur(radius: 3)
                }
                TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !clock.isRunning || !drawing)) { _ in
                    let time = clock.elapsed()
                    ZStack {
                        Canvas(opaque: false) { context, size in
                            guard clock.isRunning else { return }
                            schedule.series.drawDice(in: context, size: size, time: time)
                        }
                        .blur(radius: 3, opaque: false)

                        vignette

                        if clock.isRunning, let spell = schedule.series.fireball {
                            let elapsed = time - (schedule.series.damageTime + TavernFireball.launchDelay)
                            if (0..<TavernFireball.duration).contains(elapsed) {
                                Canvas(opaque: false) { context, size in
                                    spell.draw(in: context, size: size, elapsed: elapsed)
                                }
                            }
                        }
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
        .allowsHitTesting(false)
        .task(id: clock) {
            guard clock.isRunning else { return }
            while !Task.isCancelled {
                let time = clock.elapsed()
                if time >= schedule.nextStart { schedule.advance() }
                let series = schedule.series
                drawing = series.isDrawing(at: time)
                let boundary = [series.start, series.start + PartyDie.lifetime, series.damageTime,
                                series.endTime, schedule.nextStart].first { $0 > time } ?? time
                do { try await Task.sleep(for: .seconds(max(0, boundary - time))) }
                catch { return }
            }
        }
    }

    private var vignette: some View {
        EllipticalGradient(
            stops: [
                .init(color: veil(0.88), location: 0), .init(color: veil(0.70), location: 0.43),
                .init(color: veil(0.50), location: 0.77), .init(color: veil(0.70), location: 1)
            ],
            center: UnitPoint(x: 0.50, y: 0.47), endRadiusFraction: 1.4
        )
    }

    private func veil(_ opacity: Double) -> Color {
        Color(red: 8 / 255, green: 12 / 255, blue: 11 / 255, opacity: opacity)
    }
}

private struct PartyDie {
    typealias Point = SIMD3<Double>

    enum Kind { case d20, d8, d6 }

    struct Solid {
        let vertices: [Point]
        let faces: [[Int]]
        let numbers: [Int]

        static func triangles(_ vertices: [Point], edge: Double) -> [[Int]] {
            var faces: [[Int]] = []
            func adjacent(_ a: Int, _ b: Int) -> Bool {
                abs(simd_distance(vertices[a], vertices[b]) - edge) < 0.001
            }
            for a in vertices.indices {
                for b in (a + 1)..<vertices.count where adjacent(a, b) {
                    for c in (b + 1)..<vertices.count where adjacent(a, c) && adjacent(b, c) {
                        faces.append([a, b, c])
                    }
                }
            }
            return faces
        }

        static let d20: Self = {
            let phi = (1 + sqrt(5.0)) / 2
            let vertices = [1.0, -1.0].flatMap { a in
                [1.0, -1.0].flatMap { b in
                    [Point(0, a, b * phi), Point(a, b * phi, 0), Point(b * phi, 0, a)]
                }
            }.map { simd_normalize($0) }
            return Self(vertices: vertices, faces: triangles(vertices, edge: 2 / hypot(1, phi)),
                        numbers: [1, 19, 4, 8, 16, 5, 12, 10, 9, 20, 13, 3, 14, 7, 17, 6, 2, 15, 11, 18])
        }()

        static let d8: Self = {
            let vertices: [Point] = [Point(1, 0, 0), Point(-1, 0, 0), Point(0, 1, 0),
                                     Point(0, -1, 0), Point(0, 0, 1), Point(0, 0, -1)]
            return Self(vertices: vertices, faces: triangles(vertices, edge: sqrt(2)),
                        numbers: [1, 8, 4, 6, 3, 5, 7, 2])
        }()

        static let d6: Self = {
            let vertices = [-1.0, 1.0].flatMap { x in
                [-1.0, 1.0].flatMap { y in
                    [-1.0, 1.0].map { z in simd_normalize(Point(x, y, z)) }
                }
            }
            return Self(vertices: vertices, faces: [[0, 1, 3, 2], [4, 6, 7, 5], [0, 4, 5, 1],
                                                   [2, 3, 7, 6], [0, 2, 6, 4], [1, 5, 7, 3]],
                        numbers: [1, 6, 2, 5, 3, 4])
        }()
    }

    let kind: Kind
    static let lifetime = 2.0
    let origin: SIMD2<Double>
    let destination: SIMD2<Double>
    let color: Point
    let delay: Double
    let travel = Double.random(in: 0.82...1.08)
    let orientation: Point
    let spin: Double

    private var solid: Solid {
        switch kind {
        case .d20: return .d20
        case .d8: return .d8
        case .d6: return .d6
        }
    }

    func draw(in drawing: GraphicsContext, size: CGSize, elapsed time: Double) {
        let elapsed = time - delay
        guard elapsed >= 0, elapsed < Self.lifetime else { return }
        let progress = min(1, elapsed / travel)
        let ease = 1 - pow(1 - progress, 3)
        let bounce = abs(sin(progress * .pi * 3.6)) * (1 - progress) * 31
        let radius = (kind == .d20 ? 72.0 : 46.0) / 1.5 * min(1, size.width / 590)
        let geometry = solid
        let angles = orientation + Point(1, 0.64, 0.26) * (ease * spin)
        let vertices = geometry.vertices.map { rotate($0, angles: angles) }

        var context = drawing
        context.opacity = min(1, elapsed / 0.12, (Self.lifetime - elapsed) / 0.58)
        let position = origin + (destination - origin) * ease
        context.translateBy(x: size.width * position.x, y: size.height * position.y - bounce)
        let shadow = Path(ellipseIn: CGRect(x: -radius, y: -radius * 0.86, width: radius * 2, height: radius * 2))
        context.fill(shadow, with: .radialGradient(Gradient(colors: [.black.opacity(0.6), .clear]),
                                                  center: CGPoint(x: 0, y: radius * 0.14),
                                                  startRadius: 0, endRadius: radius))
        var visible: [(points: [Point], center: Point, number: Int)] = []
        for (index, indices) in geometry.faces.enumerated() {
            let points = indices.map { vertices[$0] }
            let sum = points.reduce(Point.zero) { $0 + $1 }
            let center = sum / Double(points.count)
            if center.z > 0.015 { visible.append((points, center, geometry.numbers[index])) }
        }
        visible.sort { $0.center.z < $1.center.z }
        for face in visible {
            let outline = Path { path in
                path.addLines(face.points.map { CGPoint(x: $0.x * radius, y: $0.y * radius) })
                path.closeSubpath()
            }
            let center = face.center
            let shine = max(0.39, min(1.34, 0.9 + center.z * 0.32 - center.x * 0.2 - center.y * 0.51))
            func pigment(_ factor: Double) -> Color {
                let rgb = color * (shine * factor / 255)
                return Color(red: rgb.x, green: rgb.y, blue: rgb.z)
            }
            context.fill(outline, with: .linearGradient(Gradient(colors: [pigment(1.24), pigment(0.8)]),
                                                        startPoint: CGPoint(x: -radius / 2, y: -radius / 2),
                                                        endPoint: CGPoint(x: radius / 2, y: radius)))
            context.stroke(outline, with: .color(.white.opacity(0.36)), lineWidth: 1.15)
            let glintPhase = (elapsed - travel) / 0.18
            if kind == .d8, face.number == visible.last?.number, (0...1).contains(glintPhase) {
                let intensity = sin(.pi * glintPhase)
                context.stroke(outline, with: .color(pigment(1.9).opacity(intensity)), lineWidth: 2.5)
            }
            if center.z > 0.22 {
                let number = Text(String(face.number))
                    .font(.system(size: radius * (kind == .d6 ? 0.51 : 0.33), weight: .semibold, design: .serif))
                    .foregroundStyle(Color(red: 0.94, green: 0.91, blue: 0.81))
                context.draw(number, at: CGPoint(x: center.x * radius, y: center.y * radius))
            }
        }
    }

    private func rotate(_ point: Point, angles: Point) -> Point {
        let y = point.y * cos(angles.x) - point.z * sin(angles.x)
        let z = point.y * sin(angles.x) + point.z * cos(angles.x)
        let x = point.x * cos(angles.y) + z * sin(angles.y)
        return Point(x * cos(angles.z) - y * sin(angles.z),
                     x * sin(angles.z) + y * cos(angles.z),
                     -point.x * sin(angles.y) + z * cos(angles.y))
    }
}

struct TavernVisibleClock: Equatable {
    private var accumulated = 0.0
    private var resumedAt: TimeInterval?

    var isRunning: Bool { resumedAt != nil }

    func elapsed(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Double {
        accumulated + (resumedAt.map { now - $0 } ?? 0)
    }

    mutating func setRunning(_ running: Bool, at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard running != isRunning else { return }
        accumulated = elapsed(at: now)
        resumedAt = running ? now : nil
    }
}

private struct TavernRollSchedule {
    private(set) var series: TavernRollSeries
    private(set) var nextStart: Double
    private var nextFireball: Double
    private var nextDamage: PartyDie.Kind = .d6

    init() {
        let first = TavernRollSeries(start: .random(in: 1...3), previous: nil, damage: .d8, fireDue: .infinity)
        series = first
        nextStart = first.endTime + .random(in: 6...10)
        nextFireball = .random(in: 60...100)
    }

    mutating func advance() {
        series = TavernRollSeries(start: nextStart, previous: series, damage: nextDamage, fireDue: nextFireball)
        if series.fireball != nil {
            // The first eligible damage roll can be up to one series after the deadline.
            nextFireball = series.damageTime + .random(in: 60...100)
        } else {
            nextDamage = nextDamage == .d8 ? .d6 : .d8
        }
        nextStart = series.endTime + .random(in: 6...10)
    }
}

private struct TavernRollSeries {
    typealias Position = SIMD2<Double>

    static let entries: [Position] = [0.15, 0.38, 0.62, 0.85].flatMap { offset in
        [Position(-0.15, offset), Position(1.15, offset), Position(offset, -0.15), Position(offset, 1.15)]
    }
    static let palette = [PartyDie.Point(55, 151, 109), PartyDie.Point(182, 128, 57),
                          PartyDie.Point(70, 116, 167), PartyDie.Point(142, 93, 161)]

    let start: Double
    let damageTime: Double
    let endTime: Double
    let attack: PartyDie
    let damageDice: [PartyDie]
    let fireball: TavernFireball?

    init(start: Double, previous: Self?, damage: PartyDie.Kind, fireDue: Double) {
        self.start = start
        damageTime = start + (Double.random(in: 0..<1) < 0.75 ? .random(in: 2...4) : .random(in: 4...6))
        let origin = Self.entries.filter { $0 != previous?.attack.origin }.randomElement()!
        let color = Self.palette.filter { $0 != previous?.attack.color }.randomElement()!
        attack = Self.makeDie(.d20, from: origin, to: Self.landing(), color: color, delay: 0)

        let spell = damageTime >= fireDue ? TavernFireball() : nil
        fireball = spell
        let count = spell == nil ? Int.random(in: 2...5) : 8
        let groupColor = Self.palette.randomElement()!
        let groupOrigin = spell?.end ?? Self.entries.randomElement()!
        let center = spell == nil ? Self.landing() : Position(0.65, groupOrigin.y)
        let rotation = Double.random(in: 0..<(2 * .pi))
        damageDice = (0..<count).map { index in
            let angle = rotation + 2 * .pi * Double(index) / Double(count) + .random(in: -0.12...0.12)
            let spread = spell == nil ? Position(0.11, 0.16) : Position(0.25, 0.22)
            let landing = center + Position(cos(angle), sin(angle)) * spread * Double.random(in: 0.70...1.0)
            return Self.makeDie(spell == nil ? damage : .d6, from: groupOrigin, to: landing, color: groupColor,
                                delay: Double(index) * 0.085)
        }
        let diceDuration = damageDice.last!.delay + PartyDie.lifetime
        let spellDuration = spell == nil ? 0 : TavernFireball.launchDelay + TavernFireball.duration
        endTime = damageTime + max(diceDuration, spellDuration)
    }

    private static func landing() -> Position {
        Position(Bool.random() ? .random(in: 0.20...0.28) : .random(in: 0.72...0.80), .random(in: 0.31...0.69))
    }

    private static func makeDie(_ kind: PartyDie.Kind, from origin: Position, to destination: Position,
                                color: PartyDie.Point, delay: Double) -> PartyDie {
        PartyDie(kind: kind, origin: origin, destination: destination, color: color, delay: delay,
                 orientation: PartyDie.Point(.random(in: -2...2), .random(in: -2...2), .random(in: -2...2)),
                 spin: .random(in: 4.7...8.5) * (Bool.random() ? 1 : -1))
    }

    func isDrawing(at time: Double) -> Bool {
        (start..<(start + PartyDie.lifetime)).contains(time) || (damageTime..<endTime).contains(time)
    }

    func drawDice(in context: GraphicsContext, size: CGSize, time: Double) {
        guard isDrawing(at: time) else { return }
        if time < damageTime {
            attack.draw(in: context, size: size, elapsed: time - start)
        } else {
            let elapsed = time - damageTime
            var diceLayer = context
            if let fireball { diceLayer.translateBy(x: 0, y: fireball.impactOffsetY(in: size)) }
            for die in damageDice { die.draw(in: diceLayer, size: size, elapsed: elapsed) }
        }
    }
}

private struct TavernFireball {
    typealias Position = SIMD2<Double>
    static let launchDelay = 1.0
    static let flight = 1.0 / 1.30
    static let duration = flight + 1.05
    let start = Position(0.47, .random(in: 0.22...0.76))
    let end: Position
    let control: Position

    init() {
        let y = Double.random(in: 0.27...0.54)
        end = Position(0.77 + (y - 0.27) * 0.08, y)
        control = Position(.random(in: 0.53...0.72), (start.y + y) / 2 + .random(in: -0.17...0.17))
    }

    func impactOffsetY(in size: CGSize) -> Double {
        // When the centered form spans most of the window, aim between its title and selector.
        let compact = min(1, max(0, (760 - size.width) / 160))
        let compactY = 0.37 + (end.y - 0.27) * 0.22
        return (compactY - end.y) * size.height * compact
    }

    func draw(in context: GraphicsContext, size: CGSize, elapsed: Double) {
        guard (0..<Self.duration).contains(elapsed) else { return }
        let ember = Color(red: 1, green: 0.22, blue: 0.045)
        let gold = Color(red: 1, green: 0.69, blue: 0.14)
        let core = Color(red: 1, green: 0.96, blue: 0.79)
        let scale = max(0.78, min(1.4, min(size.width / 840, size.height / 504)))
        let impactOffset = impactOffsetY(in: size)
        func position(_ t: Double) -> CGPoint {
            let u = 1 - t
            let p = start * (u * u) + control * (2 * u * t) + end * (t * t)
            return CGPoint(x: p.x * size.width, y: p.y * size.height + impactOffset * t)
        }
        func glow(at center: CGPoint, radius: Double, colors: [Color]) {
            let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            context.fill(Path(ellipseIn: rect), with: .radialGradient(Gradient(colors: colors), center: center,
                                                                      startRadius: 0, endRadius: radius))
        }
        if elapsed < Self.flight {
            let t = elapsed / Self.flight
            let tailStart = max(0, t - 0.30)
            let head = position(t)
            var tail = Path()
            tail.move(to: position(tailStart))
            for step in 1...12 {
                tail.addLine(to: position(tailStart + (t - tailStart) * Double(step) / 12))
            }
            if t > 0 {
                let trail = Gradient(colors: [.clear, ember.opacity(0.7), gold])
                let shading = GraphicsContext.Shading.linearGradient(trail, startPoint: position(tailStart), endPoint: head)
                context.drawLayer { halo in
                    halo.addFilter(.blur(radius: 3 * scale))
                    halo.stroke(tail, with: shading, style: StrokeStyle(lineWidth: 11 * scale, lineCap: .round))
                }
                context.stroke(tail, with: shading, style: StrokeStyle(lineWidth: 4 * scale, lineCap: .round))
            }
            glow(at: head, radius: 25 * scale, colors: [gold, ember.opacity(0.72), .clear])
            glow(at: head, radius: 10 * scale, colors: [core, gold, ember.opacity(0.85), .clear])
        } else {
            let t = (elapsed - Self.flight) / (Self.duration - Self.flight)
            let center = position(1)
            let fade = pow(1 - t, 1.5)
            let expansion = 1 - pow(1 - t, 3)
            glow(at: center, radius: (28 + 62 * expansion) * scale,
                 colors: [gold.opacity(fade), ember.opacity(0.82 * fade), .clear])
            glow(at: center, radius: (14 + 17 * expansion) * scale,
                 colors: [core.opacity(fade), gold.opacity(fade), .clear])
            for index in 0..<9 {
                let angle = Double(index) * 2.4
                let distance = Double(30 + index * 4) * expansion * scale
                let spark = CGPoint(x: center.x + cos(angle) * distance,
                                    y: center.y + sin(angle) * distance + 16 * t * t * scale)
                glow(at: spark, radius: (2 + 3 * fade) * scale, colors: [gold.opacity(fade), .clear])
            }
        }
    }
}
