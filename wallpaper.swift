import AVFoundation
import AppKit
import Foundation
import Metal
import MetalKit
import simd

struct PondWater {
    static let tick: Float = 1 / 100
    private static let height = 112
    private let width: Int
    private var heightNow: [Float]
    private var heightBefore: [Float]
    private let damping: [Float]

    init(aspect: Float) {
        let height = Self.height
        width = max(42, Int((Float(height - 1) * aspect).rounded()) + 1)
        let count = width * height
        heightNow = Array(repeating: 0, count: count)
        heightBefore = heightNow
        let width = self.width
        damping = (0..<count).map { index in
            let x = index % width, y = index / width
            let distance = min(x, y, width - 1 - x, height - 1 - y)
            let edge = max(0, 1 - Float(distance) / 11)
            return exp(-Self.tick * (1.7 + edge * edge * 46))
        }
    }

    func texture(device: MTLDevice) -> MTLTexture? {
        let description = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r32Float,
            width: width, height: Self.height, mipmapped: false)
        description.storageMode = .shared
        description.usage = .shaderRead
        return device.makeTexture(descriptor: description)
    }

    func upload(to texture: MTLTexture) {
        heightNow.withUnsafeBytes { bytes in
            texture.replace(region: MTLRegionMake2D(0, 0, width, Self.height),
                            mipmapLevel: 0, withBytes: bytes.baseAddress!, bytesPerRow: width * 4)
        }
    }

    mutating func advance() {
        let width = self.width
        let height = Self.height
        // Damped finite-difference wave equation. The outer cells absorb outgoing waves.
        let propagation: Float = 0.076
        heightNow.withUnsafeBufferPointer { next in
            damping.withUnsafeBufferPointer { damping in
                heightBefore.withUnsafeMutableBufferPointer { previous in
                    for y in 1..<(height - 1) {
                        let first = y * width + 1
                        for i in first..<(first + width - 2) {
                            let h = next[i]
                            let laplacian = next[i - 1] + next[i + 1] + next[i - width]
                                + next[i + width] - 4 * h
                            previous[i] = h + (h - previous[i]) * damping[i] + propagation * laplacian
                        }
                    }
                }
            }
        }
        swap(&heightNow, &heightBefore)
    }

    mutating func disturb(at point: SIMD2<Float>, direction: SIMD2<Float>, strength: Float) {
        let scale = Float(Self.height - 1)
        let center = point * scale
        let radius: Float = 4.8
        let minX = max(1, Int(floor(center.x - radius)))
        let maxX = min(width - 2, Int(ceil(center.x + radius)))
        let minY = max(1, Int(floor(center.y - radius)))
        let maxY = min(Self.height - 2, Int(ceil(center.y + radius)))
        guard minX <= maxX, minY <= maxY else { return }

        for y in minY...maxY {
            for x in minX...maxX {
                let offset = (SIMD2<Float>(Float(x), Float(y)) - center) / radius
                let distance = simd_length_squared(offset)
                guard distance < 1 else { continue }
                let falloff = 1 - distance
                let impulse = simd_dot(offset, direction) * falloff * falloff * falloff * strength
                // Changing the previous state adds a velocity impulse without teleporting the surface.
                heightBefore[y * width + x] -= impulse
            }
        }
    }

    func slope(at point: SIMD2<Float>) -> SIMD2<Float> {
        let scale = Float(Self.height - 1)
        let pixel = point * scale
        let x = max(1, min(width - 2, Int(pixel.x.rounded())))
        let y = max(1, min(Self.height - 2, Int(pixel.y.rounded())))
        let i = y * width + x
        return SIMD2<Float>(heightNow[i + 1] - heightNow[i - 1],
                            heightNow[i + width] - heightNow[i - width]) * (scale * 0.5)
    }

    var peakHeight: Float { heightNow.reduce(0) { max($0, abs($1)) } }
}

typealias PondPoint = SIMD2<Float>
typealias PondVector = SIMD4<Float>

private struct Koi {
    var position: PondPoint
    var velocity: PondPoint
    var heading: Float
    var phase: Float
    var goal: Int
    var yaw: Float = 0
    var effort: Float = 0.58
    var evasion: Float = 0
    var dodgeSide: Float = 0
    var timeToGoal: Float = 0
    var depth: Float = 0.5
    var verticalSpeed: Float = 0
    var pitch: Float = 0
}

struct PondLilyPlacement: Decodable {
    let x: Float
    let y: Float
    let diameter: Float
    let angle: Float
    let tile: Float
    let elevation: Float?
    let rootX: Float?
    let rootY: Float?
    let waterX: Float?
    let waterY: Float?
    let waterContact: Bool?
    let immersion: Float?
}

private struct Lily {
    let anchor: PondPoint
    let diameter: Float
    let angle: Float
    let tile: Float
    let elevation: Float
    let petiole: PondPoint
    let water: PondPoint
    let waterContact: Bool
    let immersion: Float
    var offset: PondPoint = .zero
    var velocity: PondPoint = .zero
    var spin: Float = 0
    var angularSpeed: Float = 0
}

struct PondMotion {
    static let curveSegments = 12
    static let insectCount = 6
    private static let fishLengths: [Float] = [0.224, 0.200, 0.212]
    private static let depthRoutes: [[Float]] = [
        [0.15, 0.28, 0.72, 0.77, 0.51, 0.24],
        [0.76, 0.48, 0.17, 0.21, 0.60, 0.68],
        [0.36, 0.17, 0.44, 0.34, 0.68, 0.71]
    ]

    private static let routes: [[PondPoint]] = [
        [PondPoint(0.65, 0.27), PondPoint(0.78, 0.48), PondPoint(0.58, 0.67),
         PondPoint(0.42, 0.53), PondPoint(0.33, 0.30), PondPoint(0.52, 0.20)],
        [PondPoint(0.48, 0.71), PondPoint(0.34, 0.54), PondPoint(0.49, 0.35),
         PondPoint(0.69, 0.37), PondPoint(0.75, 0.64), PondPoint(0.58, 0.77)],
        [PondPoint(0.42, 0.73), PondPoint(0.61, 0.75), PondPoint(0.71, 0.56),
         PondPoint(0.62, 0.31), PondPoint(0.46, 0.37), PondPoint(0.30, 0.52)]
    ]

    private var fish: [Koi] = [
        Koi(position: PondPoint(0.444, 0.312), velocity: PondPoint(0.034, -0.015),
            heading: -0.34, phase: 1.5, goal: 0, depth: 0.58),
        Koi(position: PondPoint(0.67, 0.56), velocity: PondPoint(-0.026, 0.018),
            heading: 2.43, phase: 3.6, goal: 0, depth: 0.25),
        Koi(position: PondPoint(0.37, 0.61), velocity: PondPoint(0.009, 0.031),
            heading: 1.30, phase: 5.0, goal: 0, depth: 0.61)
    ]

    private var lilies: [Lily]

    private(set) var water: PondWater
    let aspect: Float
    private(set) var elapsed: Float = 0
    private var accumulator: Float = 0
    private var previousCursor: PondPoint?
    private var cursorVelocity: PondPoint = .zero

    init(aspect: Float, placements: [PondLilyPlacement]) {
        self.aspect = aspect
        water = PondWater(aspect: aspect)
        lilies = placements.map { place in
            Lily(anchor: PondPoint(place.x, place.y), diameter: place.diameter, angle: place.angle,
                 tile: place.tile, elevation: place.elevation ?? 0,
                 petiole: PondPoint(place.rootX ?? 0.5, place.rootY ?? 0.5),
                 water: PondPoint(place.waterX ?? place.x, place.waterY ?? place.y),
                 waterContact: place.waterContact ?? false, immersion: place.immersion ?? 0)
        }
    }

    mutating func advance(step delta: Float, cursor: PondPoint?) {
        let delta = max(0.0001, min(delta, 0.065))
        let start = previousCursor ?? cursor
        let travel = (cursor ?? .zero) - (start ?? .zero)
        let validMotion = cursor != nil && start != nil && simd_length_squared(travel) < 0.058
        let measured = validMotion ? travel / delta : .zero
        cursorVelocity += (measured - cursorVelocity) * (1 - exp(-delta * 22))
        var tickOffset = PondWater.tick - accumulator
        accumulator += delta
        while accumulator >= PondWater.tick {
            if validMotion, let start {
                let speed = simd_length(cursorVelocity)
                if speed > 0.022 {
                    let position = start + travel * min(1, tickOffset / delta)
                    let amount = min(1, (speed - 0.022) * 1.5)
                    water.disturb(at: position, direction: cursorVelocity / speed,
                                  strength: 0.00072 * amount)
                }
            }
            water.advance()
            accumulator -= PondWater.tick
            tickOffset += PondWater.tick
        }
        previousCursor = cursor
        for i in 0..<PondLife.dragonflyCount {
            let next = PondLife.skimmer(index: i, at: elapsed + delta, aspect: aspect)
            if next.clock >= 0.58 && next.clock < 0.62 {
                let before = PondLife.skimmer(index: i, at: elapsed, aspect: aspect)
                if before.clock < 0.58 {
                    water.disturb(at: next.position, direction: next.heading, strength: 0.00055)
                }
            }
        }
        elapsed += delta
        updateKoi(step: delta, cursor: cursor)
        updateLilies(step: delta)
    }

    private mutating func updateLilies(step: Float) {
        for index in lilies.indices {
            let seed = Float(index) * 2.39
            let anchor = lilies[index].anchor * PondPoint(aspect, 1)
            let center = anchor + lilies[index].offset
            let elevation = lilies[index].elevation
            let drift = PondPoint(sin(elapsed * 0.71 + seed), cos(elapsed * 0.56 + seed))
                * (0.0023 + elevation * 0.081)
            let slope = water.slope(at: center)
            let force = (drift - lilies[index].offset) * 6.2
                - slope * (2.6 - 39.0 * elevation) - lilies[index].velocity * 3.2
            lilies[index].velocity += force * step
            lilies[index].offset += lilies[index].velocity * step
            let torque = sin(elapsed * (0.67 + elevation * 5.0) + seed) * (0.041 + elevation * 7.1)
                + (slope.x - slope.y) * (3.2 - 23 * elevation)
                - 6.0 * lilies[index].spin - 2.8 * lilies[index].angularSpeed
            lilies[index].angularSpeed += torque * step
            lilies[index].spin += lilies[index].angularSpeed * step
        }
    }

    private mutating func updateKoi(step: Float, cursor: PondPoint?) {
        let ratio = PondPoint(aspect, 1)
        let others = fish
        for i in fish.indices {
            var koi = others[i]
            let route = Self.routes[i]
            let position = koi.position * ratio
            let destination = route[koi.goal] * ratio
            let distanceToGoal = simd_distance(position, destination)
            koi.timeToGoal += step
            if distanceToGoal < 0.078 || koi.timeToGoal > 24 + Float(i) * 2 {
                koi.goal = (koi.goal + 1) % route.count
                koi.timeToGoal = 0
            }

            let toGoal = (route[koi.goal] - koi.position) * ratio
            var desired = simd_normalize(toGoal + PondPoint(0.00001, 0))
            let edge = koi.position - PondPoint(0.5, 0.5)
            // Firmly clear the banks while allowing wide arcs through the middle of the pond.
            desired -= PondPoint(edge.x * max(0, abs(edge.x) - 0.25) * 30,
                                 edge.y * max(0, abs(edge.y) - 0.29) * 34)
            var evasion: Float = 0
            if let cursor {
                let away = position - cursor
                let distance = simd_length(away)
                evasion = smoothstep01(1 - distance / 0.24)
                if evasion > 0.025 {
                    let direction = PondPoint(cos(koi.heading), sin(koi.heading))
                    let flank = PondPoint(-direction.y, direction.x)
                    let awayDirection = simd_normalize(away + PondPoint(0.00001, 0))
                    if koi.dodgeSide == 0 {
                        koi.dodgeSide = simd_dot(awayDirection, flank) < 0 ? -1 : 1
                    }
                    let headOn = smoothstep01(-simd_dot(awayDirection, direction))
                    let bank = flank * koi.dodgeSide + direction * 0.27
                    desired += simd_mix(awayDirection, bank, PondPoint(repeating: headOn)) * (evasion * 2.95)
                }
            }
            if evasion < 0.025 { koi.dodgeSide = 0 }
            for j in others.indices where j != i {
                let away = (koi.position - others[j].position) * ratio
                let distance = simd_length(away)
                if distance > 0.001 && distance < 0.18 {
                    desired += away / distance * ((0.18 - distance) * 6.6)
                }
            }

            koi.evasion += (evasion - koi.evasion) * (1 - exp(-step * 4.8))
            let target = atan2(desired.y, desired.x)
            let angleError = atan2(sin(target - koi.heading), cos(target - koi.heading))
            let yawLimit = 0.91 + koi.evasion * 1.17 + max(0, simd_length(edge) - 0.3) * 2
            let targetYaw = max(-yawLimit, min(yawLimit, angleError * 2.05))
            koi.yaw += (targetYaw - koi.yaw) * (1 - exp(-step * 4.2))
            koi.heading += koi.yaw * step
            let forward = PondPoint(cos(koi.heading), sin(koi.heading))
            let sideways = PondPoint(-forward.y, forward.x)

            let cadence = 0.5 + 0.5 * sin(elapsed * (0.70 + Float(i) * 0.13) + Float(i) * 2.5)
            let power = 0.31 + 0.45 * cadence * cadence + 0.60 * koi.evasion + 0.14 * abs(koi.yaw)
            koi.effort += (power - koi.effort) * (1 - exp(-step * 3.3))
            let beatRate = 1.78 + 3.75 * koi.effort + 0.28 * Float(i)
            koi.phase = (koi.phase + step * beatRate).truncatingRemainder(dividingBy: 2 * .pi)
            let beat = cos(koi.phase - 5.2)
            let thrust = 0.076 * koi.effort * koi.effort * (0.56 + 0.91 * beat * beat)
            let speed = simd_dot(koi.velocity, forward)
            let slip = simd_dot(koi.velocity, sideways)
            let drag = forward * (10.3 * speed * abs(speed))
                + sideways * (slip * (3.6 + 11 * abs(slip)))
            koi.velocity += (forward * thrust - drag) * step
            koi.position += koi.velocity * step / ratio

            // Navigate to a depth at each waypoint, with vertical inertia and clearance over the shelf.
            let basin = (koi.position - PondPoint(0.52, 0.52)) * PondPoint(2.35, 1.92)
            let floorDepth = 0.49 + 0.46 * exp(-simd_length_squared(basin))
            let depthGoal = min(floorDepth - 0.10, Self.depthRoutes[i][koi.goal] + koi.evasion * 0.19)
            let climb = max(-0.156, min(0.151, (depthGoal - koi.depth) * 0.65))
            koi.verticalSpeed += (climb - koi.verticalSpeed) * (1 - exp(-step * 1.8))
            koi.depth += koi.verticalSpeed * step
            let pitch = atan2(koi.verticalSpeed * 0.22, max(0.031, simd_length(koi.velocity)))
            koi.pitch += (max(-0.71, min(0.71, pitch)) - koi.pitch) * (1 - exp(-step * 4.5))
            fish[i] = koi
        }
    }

    private func smoothstep01(_ value: Float) -> Float {
        let x = max(0, min(1, value))
        return x * x * (3 - 2 * x)
    }

    func uniforms(imageAspect: Float, fishAspects: [Float]) -> [PondVector] {
        // Draw the deepest koi first, including at a crossing.
        let backToFront = fish.indices.sorted {
            fish[$0].depth == fish[$1].depth ? $0 < $1 : fish[$0].depth > fish[$1].depth
        }
        let order = backToFront.enumerated().reduce(0) { $0 | ($1.element << ($1.offset * 2)) }
        var data = [PondVector(elapsed, aspect, imageAspect, Float(order))]
        for (index, koi) in fish.enumerated() {
            let length = Self.fishLengths[index] * min(1, aspect / 1.30) * (1.10 - koi.depth * 0.27)
            let center = koi.position * PondPoint(aspect, 1)
            data.append(PondVector(center.x, center.y, length, koi.depth))
            data.append(PondVector(fishAspects[index], koi.phase, koi.effort, koi.pitch))
            data += spine(for: koi)
        }
        for (index, lily) in lilies.enumerated() {
            let drift = min(1, aspect / 1.23)
            let diameter = lily.diameter * drift
            let angle = lily.angle + lily.spin + sin(elapsed * 0.55 + Float(index)) * 0.014
            let orientation = PondPoint(cos(angle), sin(angle))
            let anchor = lily.anchor * PondPoint(aspect, 1)
            let waterBase = lily.water * PondPoint(aspect, 1)
            var center = anchor + lily.offset
            if lily.elevation > 0 {
                let sweep = lily.spin + sin(elapsed * 0.82 + Float(index) * 0.87) * 0.029
                let reach = anchor - waterBase
                let swung = PondPoint(reach.x * cos(sweep) - reach.y * sin(sweep),
                                      reach.x * sin(sweep) + reach.y * cos(sweep))
                center = waterBase + swung * (1 + sin(elapsed * 0.97 + Float(index)) * 0.035)
            }
            let leafTone = 1.0 + 0.057 * sin(Float(index) * 5.1)
            data.append(PondVector(center.x, center.y, diameter, lily.tile))
            data.append(PondVector(orientation.x, orientation.y, leafTone, lily.elevation))
            data.append(PondVector(lily.petiole.x, lily.petiole.y, Float(index) * 2.597, 0))
            data.append(PondVector(waterBase.x, waterBase.y, lily.waterContact ? 1 : 0, lily.immersion))
        }
        for i in 0..<Self.insectCount {
            let seed = Float(i)
            let x = (i < 3 ? 0.10 + 0.046 * seed : 0.73 + 0.041 * (seed - 3)) * aspect
            let y = i < 3 ? 0.58 + 0.124 * seed : 0.13 + 0.112 * (seed - 3)
            let shift = PondPoint(
                sin(elapsed * (0.93 + 0.08 * seed) + seed * 7.1) * 0.046
                    + sin(elapsed * 5.8 + seed * 2.7) * 0.008,
                cos(elapsed * (0.77 + 0.036 * seed) + seed * 4.2) * 0.038
                    + sin(elapsed * 4.3 + seed * 7.4) * 0.007)
            let light = 0.09 + 0.21 * smoothstep01(sin(elapsed * 4.1 + seed * 1.3))
            data.append(PondVector(x + shift.x, y + shift.y, light, 0))
        }
        for object in PondLife.floorDetails { object.append(to: &data, aspect: aspect, imageAspect: imageAspect) }
        PondLife.appendSwimmers(to: &data, at: elapsed, aspect: aspect, imageAspect: imageAspect)
        for i in 0..<PondLife.dragonflyCount {
            let insect = PondLife.skimmer(index: i, at: elapsed, aspect: aspect)
            data.append(PondVector(insect.position.x, insect.position.y, insect.altitude, insect.opacity))
            data.append(PondVector(insect.heading.x, insect.heading.y, Float(i), 0))
        }
        return data
    }

    private func spine(for koi: Koi) -> [PondVector] {
        let count = Self.curveSegments
        let step = 1 / Float(count)
        let rear = PondPoint(-cos(koi.heading), -sin(koi.heading))
        let side = PondPoint(-sin(koi.heading), cos(koi.heading))
        var points = [PondPoint.zero]
        for i in 0..<count {
            let s = (Float(i) + 0.5) * step
            let envelope = 0.09 + 1.29 * pow(s, 1.67)
            let wave = sin(koi.phase - 5.28 * s) * envelope * (0.58 + 0.49 * koi.effort)
            let turn = min(1, max(-1, koi.yaw * 0.59)) * (s * 1.21 - 0.17)
            let angle = wave - turn
            let pitch = koi.pitch * (1.16 - s * 0.52)
            points.append(points[i] + (rear * (cos(angle) * cos(pitch)) + side * sin(angle)) * step)
        }
        let root = points[4]
        return points.enumerated().map { i, p in
            let direction = simd_normalize(points[min(count, i + 1)] - points[max(0, i - 1)])
            let side = PondPoint(direction.y, -direction.x)
            return PondVector(p.x - root.x, p.y - root.y, side.x, side.y)
        }
    }
}

struct PondBedDetail {
    let anchor: PondPoint
    let size: Float
    let angle: Float
    let tile: Float

    func append(to data: inout [PondVector], aspect: Float, imageAspect: Float) {
        let center = PondLife.worldPoint(anchor, aspect: aspect, imageAspect: imageAspect)
        data.append(PondVector(center.x, center.y, size, tile))
        data.append(PondVector(cos(angle), sin(angle), 0, 0))
    }
}

enum PondLife {
    static let floorDetails = [
        PondBedDetail(anchor: PondPoint(0.266, 0.792), size: 0.166, angle: -0.50, tile: 0),
        PondBedDetail(anchor: PondPoint(0.736, 0.366), size: 0.129, angle: 0.55, tile: 1),
        PondBedDetail(anchor: PondPoint(0.193, 0.371), size: 0.145, angle: -0.16, tile: 1),
        PondBedDetail(anchor: PondPoint(0.802, 0.737), size: 0.120, angle: 1.03, tile: 0),
        PondBedDetail(anchor: PondPoint(0.385, 0.887), size: 0.088, angle: -0.35, tile: 0),
        PondBedDetail(anchor: PondPoint(0.097, 0.507), size: 0.159, angle: 2.12, tile: 1),
        PondBedDetail(anchor: PondPoint(0.651, 0.891), size: 0.126, angle: 1.90, tile: 1),
        PondBedDetail(anchor: PondPoint(0.481, 0.771), size: 0.078, angle: 1.28, tile: 1)
    ]

    private static let tadpoleBases: [PondPoint] = [
        PondPoint(0.164, 0.578), PondPoint(0.217, 0.652), PondPoint(0.181, 0.746),
        PondPoint(0.791, 0.278), PondPoint(0.772, 0.336), PondPoint(0.837, 0.352), PondPoint(0.500, 0.605)
    ]
    private static let shrimpBases: [PondPoint] = [
        PondPoint(0.323, 0.792), PondPoint(0.728, 0.706), PondPoint(0.270, 0.368),
        PondPoint(0.789, 0.829)
    ]
    static var swimmerCount: Int { tadpoleBases.count + shrimpBases.count + 2 }

    struct Skimmer {
        var position: PondPoint = .zero
        var heading: PondPoint = PondPoint(1, 0)
        var altitude: Float = 1
        var opacity: Float = 0
        var clock: Float = -1
    }

    static let dragonflyCount = 2

    static func skimmer(index: Int, at time: Float, aspect: Float) -> Skimmer {
        let delay: Float = index == 0 ? 1.5 : 9
        let cycle: Float = index == 0 ? 19.1 : 25.7
        let duration: Float = index == 0 ? 4.0 : 3.3
        let age = (time - delay).truncatingRemainder(dividingBy: cycle)
        guard age > 0, age < duration else { return Skimmer() }
        let t = age / duration
        let points: [PondPoint]
        if index == 0 {
            points = [PondPoint(0.025, 0.75), PondPoint(0.31, 0.43),
                      PondPoint(0.32, 0.80), PondPoint(0.61, 0.64)]
        } else {
            points = [PondPoint(0.98, 0.18), PondPoint(0.74, 0.21),
                      PondPoint(0.66, 0.43), PondPoint(0.93, 0.52)]
        }
        let a = 1 - t
        let ratio = PondPoint(aspect, 1)
        var point = (points[0] * (a * a * a) + points[1] * (3 * a * a * t)
                     + points[2] * (3 * a * t * t) + points[3] * (t * t * t)) * ratio
        let beginning = (points[1] - points[0]) * (3 * a * a)
        let middle = (points[2] - points[1]) * (6 * a * t)
        let end = (points[3] - points[2]) * (3 * t * t)
        let direction = (beginning + middle + end) * ratio
        let heading = simd_normalize(direction)
        let side = PondPoint(-heading.y, heading.x)
        point += side * (sin(age * 12 + Float(index)) * 0.0031 + sin(age * 19) * 0.0013)
        let dip = (t - 0.58) * 6.8
        let altitude = 0.08 + (1 - exp(-dip * dip)) * 0.85
        let alpha = smooth01(t * 8) * smooth01((1 - t) * 9)
        return Skimmer(position: point, heading: heading, altitude: altitude, opacity: alpha, clock: t)
    }

    static func appendSwimmers(to data: inout [PondVector], at time: Float, aspect: Float, imageAspect: Float) {
        let ratio = PondPoint(aspect, 1)
        for (i, base) in tadpoleBases.enumerated() {
            let seed = Float(i)
            let time = time * (0.71 + 0.075 * seed) + seed * 2.0
            // Irregular bursts advance the trajectory quickly, followed by a coast.
            let pace = time + 0.54 * sin(time * 1.6)
            let tangent = PondPoint(0.026 * cos(pace), -0.023 * sin(pace * 0.85 + seed))
            let location = base * ratio + PondPoint(0.026 * sin(pace), 0.027 * cos(pace * 0.85 + seed))
            let direction = simd_normalize(tangent + PondPoint(0.0001, 0))
            append(location, direction: direction, length: 0.0134 + 0.0005 * seed, tile: 0,
                   phase: pace * 14, depth: 0.33 + 0.12 * sin(pace * 0.73), to: &data)
        }

        for (i, base) in shrimpBases.enumerated() {
            let seed = Float(i)
            let t = time * (0.25 + seed * 0.018) + seed * 1.7
            let scuttle = t + 0.36 * sin(t * 2)
            let position = base * ratio + PondPoint(sin(scuttle) * 0.016, cos(scuttle * 1.25) * 0.009)
            let steering = simd_normalize(PondPoint(cos(scuttle), -0.73 * sin(scuttle * 1.25) + 0.12))
            append(position, direction: steering, length: 0.024 + 0.002 * seed, tile: 1,
                   phase: time * 8.0 + seed, depth: 0.86, to: &data)
        }

        // Follow short, gentle paths on the root's photographed surface.
        let roots = [PondPoint(0.687, 0.817), PondPoint(0.764, 0.768)]
        let along = PondPoint(0.86, -0.51)
        let across = PondPoint(0.51, 0.86)
        for (i, root) in roots.enumerated() {
            let t = time * 0.071 + Float(i) * 2.5
            let onWood = root + along * (0.022 * sin(t)) + across * (0.004 * cos(t))
            let tangent = along * (0.022 * cos(t)) - across * (0.004 * sin(t))
            let position = worldPoint(onWood, aspect: aspect, imageAspect: imageAspect)
            let next = worldPoint(onWood + tangent, aspect: aspect, imageAspect: imageAspect)
            append(position, direction: simd_normalize(next - position), length: 0.0175 + Float(i) * 0.003,
                   tile: 2, phase: time * 2.6, depth: 0.82, to: &data)
        }
    }

    static func worldPoint(_ point: PondPoint, aspect: Float, imageAspect: Float) -> PondPoint {
        let fill = PondPoint(min(1, aspect / imageAspect), min(1, imageAspect / aspect))
        return ((point - 0.5) / fill + 0.5) * PondPoint(aspect, 1)
    }

    private static func append(_ point: PondPoint, direction: PondPoint, length: Float, tile: Float,
                               phase: Float, depth: Float, to data: inout [PondVector]) {
        data.append(PondVector(point.x, point.y, length, tile))
        data.append(PondVector(direction.x, direction.y, phase, depth))
    }

    private static func smooth01(_ value: Float) -> Float {
        let x = min(1, max(0, value))
        return x * x * (3 - 2 * x)
    }
}

final class PondScene {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let pipeline: MTLRenderPipelineState
    let textures: [MTLTexture]
    let bedAspect: Float
    let fishAspects: [Float]
    let placements: [PondLilyPlacement]

    init(assets: URL) throws {
        let unavailable = NSError(domain: "Koi Pond", code: 1,
                                  userInfo: [NSLocalizedDescriptionKey: "Metal is unavailable."])
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw unavailable
        }
        self.device = device
        self.queue = queue
        let shader = try String(contentsOf: assets.appendingPathComponent("Pond.metal"), encoding: .utf8)
        let placementData = try Data(contentsOf: assets.appendingPathComponent("lilies.json"))
        placements = try JSONDecoder().decode([PondLilyPlacement].self, from: placementData)
        let options = MTLCompileOptions()
        options.preprocessorMacros = [
            "LILY_COUNT": NSNumber(value: placements.count),
            "INSECT_COUNT": NSNumber(value: PondMotion.insectCount),
            "SPINE_SEGMENTS": NSNumber(value: PondMotion.curveSegments),
            "BED_DETAIL_COUNT": NSNumber(value: PondLife.floorDetails.count),
            "SWIMMER_COUNT": NSNumber(value: PondLife.swimmerCount),
            "DRAGONFLY_COUNT": NSNumber(value: PondLife.dragonflyCount)
        ]
        let library = try device.makeLibrary(source: shader, options: options)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "pondVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "pondFragment")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)

        let loader = MTKTextureLoader(device: device)
        textures = try ["pond.jpg", "kohaku.png", "ogon.png", "showa.png", "plants.png", "reflection.jpg", "submerged.png", "fauna.png", "shore.png"].map { name in
            try loader.newTexture(URL: assets.appendingPathComponent(name), options: [
                .SRGB: false,
                .generateMipmaps: true,
                .textureUsage: NSNumber(value: MTLTextureUsage.shaderRead.rawValue)
            ])
        }
        bedAspect = Float(textures[0].width) / Float(textures[0].height)
        fishAspects = textures[1...3].map { Float($0.height) / Float($0.width) }
    }

    func encode(pass: MTLRenderPassDescriptor, commands: MTLCommandBuffer,
                waterTexture: MTLTexture, motion: PondMotion) -> Bool {
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return false }
        let uniforms = motion.uniforms(imageAspect: bedAspect, fishAspects: fishAspects)
        encoder.setRenderPipelineState(pipeline)
        uniforms.withUnsafeBytes {
            encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 0)
        }
        for (index, texture) in textures.enumerated() {
            encoder.setFragmentTexture(texture, index: index)
        }
        encoder.setFragmentTexture(waterTexture, index: textures.count)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return true
    }
}

final class PondView: MTKView, MTKViewDelegate {
    private let scene: PondScene
    private var motion: PondMotion
    private var lastFrame = CACurrentMediaTime()
    private var waterTextures: [MTLTexture]
    private var nextTexture = 0
    private let availableFrames = DispatchSemaphore(value: 3)

    init(scene: PondScene, screen: NSScreen) {
        self.scene = scene
        let aspect = Float(screen.frame.width / screen.frame.height)
        let motion = PondMotion(aspect: aspect, placements: scene.placements)
        self.motion = motion
        waterTextures = (0..<3).compactMap { _ in motion.water.texture(device: scene.device) }
        super.init(frame: NSRect(origin: .zero, size: screen.frame.size), device: scene.device)
        colorPixelFormat = .bgra8Unorm
        colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        preferredFramesPerSecond = 60
        autoResizeDrawable = false
        let width = min(1920, screen.frame.width * screen.backingScaleFactor)
        drawableSize = CGSize(width: width, height: width / CGFloat(aspect))
        delegate = self
    }

    required init(coder: NSCoder) { fatalError("PondView does not support storyboards") }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    private func pointInPond(_ screenPoint: NSPoint) -> PondPoint? {
        guard let window else { return nil }
        let local = convert(window.convertPoint(fromScreen: screenPoint), from: nil)
        guard bounds.contains(local) else { return nil }
        let heightFraction = Float(local.y / bounds.height)
        return PondPoint(Float(local.x / bounds.width) * motion.aspect,
                         isFlipped ? heightFraction : 1 - heightFraction)
    }

    func draw(in view: MTKView) {
        autoreleasepool {
            let now = CACurrentMediaTime()
            let step = Float(now - lastFrame)
            lastFrame = now
            motion.advance(step: step, cursor: pointInPond(NSEvent.mouseLocation))

            guard waterTextures.count == 3, availableFrames.wait(timeout: .now()) == .success else { return }
            guard let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
                  let command = scene.queue.makeCommandBuffer() else {
                availableFrames.signal()
                return
            }
            let texture = waterTextures[nextTexture]
            motion.water.upload(to: texture)
            guard scene.encode(pass: pass, commands: command, waterTexture: texture, motion: motion) else {
                availableFrames.signal()
                return
            }
            nextTexture = (nextTexture + 1) % waterTextures.count
            command.addCompletedHandler { [availableFrames] _ in availableFrames.signal() }
            command.present(drawable)
            command.commit()
        }
    }
}

let libraryURL = CommandLine.arguments.dropFirst().first { !$0.hasPrefix("-") }
    .map { URL(fileURLWithPath: $0, isDirectory: true) }
    ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies/Live Wallpapers", isDirectory: true)

// The downloadable app carries its scenes inside the bundle. Otherwise they sit beside the videos folder.
let projectURL: URL = {
    if let resources = Bundle.main.resourceURL,
       FileManager.default.fileExists(atPath: resources.appendingPathComponent("Scenes").path) { return resources }
    return libraryURL.deletingLastPathComponent()
}()

let assetsURL = projectURL.appendingPathComponent("Koi Pond v5")
let koiSelection = "live-koi-pond"
let offSelection = "off"
let sceneLibrary = LiveSceneLibrary(folder: projectURL.appendingPathComponent("Scenes", isDirectory: true))

final class WallpaperController {
    private let selectionKey = "selectedWallpaper"
    private var windows: [NSWindow] = []
    private var players: [AVQueuePlayer] = []
    private var loopers: [AVPlayerLooper] = []

    private var koiScene: PondScene?
    private var reportedKoiError = false

    // Scene names get a prefix so they can never be mistaken for a video's file name.
    private let scenePrefix = "scene:"
    private var liveScene: LiveScene?
    private var reportedSceneError = false

    /// While off there are no windows, so the wallpaper from System Settings shows through and nothing is drawn.
    var isOff: Bool { UserDefaults.standard.string(forKey: selectionKey) == offSelection }

    func turnOff() {
        UserDefaults.standard.set(offSelection, forKey: selectionKey)
        rebuild()
    }

    func selectedScene() -> URL? {
        guard !isOff else { return nil }
        let scenes = sceneLibrary.available()
        let saved = UserDefaults.standard.string(forKey: selectionKey)
        if let match = scenes.first(where: { scenePrefix + $0.lastPathComponent == saved }) { return match }
        // With no videos to fall back on, as in a fresh download, show a scene instead of nothing.
        return !wantsKoi && availableVideos().isEmpty ? scenes.first : nil
    }

    func selectScene(_ folder: URL) {
        UserDefaults.standard.set(scenePrefix + folder.lastPathComponent, forKey: selectionKey)
        reportedSceneError = false
        rebuild()
    }

    /// A live scene keeps running across Spaces. Rebuilding it there would restart its animation every time.
    func activeSpaceChanged() {
        guard liveScene != nil, !windows.isEmpty else { return rebuild() }
        windows.forEach { $0.orderBack(nil) }
    }

    var hasKoi: Bool {
        ["pond.jpg", "kohaku.png", "ogon.png", "showa.png", "plants.png", "reflection.jpg", "submerged.png", "fauna.png", "shore.png", "lilies.json", "Pond.metal"].allSatisfy {
            FileManager.default.fileExists(atPath: assetsURL.appendingPathComponent($0).path)
        }
    }

    var wantsKoi: Bool {
        hasKoi && UserDefaults.standard.string(forKey: selectionKey) == koiSelection
    }

    func selectKoi() {
        UserDefaults.standard.set(koiSelection, forKey: selectionKey)
        reportedKoiError = false
        rebuild()
    }

    func availableVideos() -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: libraryURL, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        return files
            .filter { ["mp4", "mov", "m4v"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    // Falls back to the first video so a renamed or deleted selection never leaves a blank desktop.
    func selectedVideo() -> URL? {
        guard !isOff else { return nil }
        let videos = availableVideos()
        let saved = UserDefaults.standard.string(forKey: selectionKey)
        return videos.first { $0.lastPathComponent == saved } ?? videos.first
    }

    func select(_ video: URL) {
        UserDefaults.standard.set(video.lastPathComponent, forKey: selectionKey)
        rebuild()
    }

    func rebuild() {
        for window in windows {
            // A hidden Metal view keeps drawing and stays in memory until it is paused and its window closed.
            (window.contentView as? MTKView)?.isPaused = true
            window.contentView = nil
            window.close()
        }
        players.forEach { $0.pause() }
        windows = []; players = []; loopers = []
        if wantsKoi && koiScene == nil {
            do {
                koiScene = try PondScene(assets: assetsURL)
            } catch {
                if !reportedKoiError {
                    reportedKoiError = true
                    let alert = NSAlert(error: error)
                    alert.messageText = "Koi Pond couldn’t load"
                    alert.runModal()
                }
            }
        }
        if !wantsKoi { koiScene = nil }
        loadSelectedScene()
        let videoURL = selectedVideo()
        guard koiScene != nil || liveScene != nil || videoURL != nil else { return }

        for screen in NSScreen.screens {
            let window = NSWindow(contentRect: screen.frame, styleMask: .borderless,
                                  backing: .buffered, defer: false, screen: screen)
            window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) + 1)
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
            window.isOpaque = true
            window.backgroundColor = .black
            window.ignoresMouseEvents = true
            window.hasShadow = false
            window.isReleasedWhenClosed = false

            let liveView: NSView? = koiScene.map { PondView(scene: $0, screen: screen) }
                ?? liveScene.map { LiveSceneView(scene: $0, screen: screen) }
            if let liveView {
                window.contentView = liveView
                window.setFrame(screen.frame, display: true)
                window.orderBack(nil)
                windows.append(window)
                continue
            }

            guard let videoURL else { continue }
            let player = AVQueuePlayer()
            player.isMuted = true
            // A local file never needs buffering waits; stalling logic would only add loop hiccups.
            player.automaticallyWaitsToMinimizeStalling = false
            let looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: videoURL))

            let layer = AVPlayerLayer(player: player)
            layer.videoGravity = .resizeAspectFill
            let view = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
            view.wantsLayer = true
            layer.frame = view.bounds
            layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            view.layer?.addSublayer(layer)
            window.contentView = view

            window.setFrame(screen.frame, display: true)
            window.orderBack(nil)
            player.play()

            windows.append(window); players.append(player); loopers.append(looper)
        }
    }

    // A scene that fails to load falls back to a video, so the desktop is never left blank.
    private func loadSelectedScene() {
        guard let folder = selectedScene() else { liveScene = nil; return }
        guard liveScene?.name != folder.lastPathComponent else { return }
        liveScene = nil
        do {
            liveScene = try LiveScene(folder: folder)
        } catch where !reportedSceneError {
            reportedSceneError = true
            let alert = NSAlert(error: error)
            alert.messageText = "\(folder.lastPathComponent) couldn’t load"
            alert.runModal()
        } catch {}
    }
}

final class WallpaperMenu: NSObject, NSMenuDelegate {
    private let controller: WallpaperController
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)

    init(controller: WallpaperController) {
        self.controller = controller
        super.init()
        statusItem.button?.image = NSImage(systemSymbolName: "photo.tv", accessibilityDescription: "Wallpapers")
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    // Built on every open so videos dropped into the folder appear without a restart.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let off = NSMenuItem(title: "Off (Use Mac Wallpaper)", action: #selector(turnOff), keyEquivalent: "")
        off.image = NSImage(systemSymbolName: "moon.zzz", accessibilityDescription: nil)
        off.target = self
        off.state = controller.isOff ? .on : .off
        menu.addItem(off)
        menu.addItem(.separator())
        let countBeforeLiveScenes = menu.items.count
        if controller.hasKoi {
            let koi = NSMenuItem(title: "Koi Pond", action: #selector(pickKoi), keyEquivalent: "")
            koi.image = NSImage(systemSymbolName: "fish", accessibilityDescription: nil)
            koi.target = self
            koi.state = controller.wantsKoi ? .on : .off
            menu.addItem(koi)
        }
        let selectedScene = controller.selectedScene()
        for folder in sceneLibrary.available() {
            let item = NSMenuItem(title: folder.lastPathComponent, action: #selector(pickScene(_:)), keyEquivalent: "")
            item.image = (try? LiveScene.settings(in: folder)).flatMap {
                NSImage(systemSymbolName: $0.symbol, accessibilityDescription: nil)
            }
            item.target = self
            item.representedObject = folder
            item.state = folder == selectedScene ? .on : .off
            menu.addItem(item)
        }
        if menu.items.count > countBeforeLiveScenes { menu.addItem(.separator()) }
        let current = controller.wantsKoi || selectedScene != nil ? nil : controller.selectedVideo()
        for video in controller.availableVideos() {
            let item = NSMenuItem(title: video.deletingPathExtension().lastPathComponent,
                                  action: #selector(pick(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = video
            item.state = video == current ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let open = NSMenuItem(title: "Open Wallpapers Folder", action: #selector(openFolder), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        menu.addItem(NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: ""))
    }

    @objc private func turnOff() { controller.turnOff() }

    @objc private func pickKoi() { controller.selectKoi() }

    @objc private func pickScene(_ item: NSMenuItem) {
        if let folder = item.representedObject as? URL { controller.selectScene(folder) }
    }

    @objc private func pick(_ item: NSMenuItem) {
        if let video = item.representedObject as? URL { controller.select(video) }
    }

    @objc private func openFolder() {
        try? FileManager.default.createDirectory(at: libraryURL, withIntermediateDirectories: true)
        NSWorkspace.shared.open(libraryURL)
    }
}

// Shows a video or a live scene at desktop level on every screen, picked from a menu bar item.
@main
enum WallpaperApp {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let controller = WallpaperController()
        let menu = WallpaperMenu(controller: controller)
        if CommandLine.arguments.contains("--koi") {
            controller.selectKoi()
        } else {
            controller.rebuild()
        }
        // Windows can be dropped or paused by Space switches, sleep and display changes, so rebuild on each.
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { _ in controller.rebuild() }
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            controller.rebuild()
        }
        workspace.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { _ in
            controller.activeSpaceChanged()
        }
        withExtendedLifetime(menu) { app.run() }
    }
}
