import AppKit
import Foundation
import Metal
import simd

/// Renders scenes offscreen, for checking a wallpaper without putting it on the desktop.
///
///     render-scene <scene folder> <output folder> [--width 1600] [--still 5,20] [--clip 10,6] [--from 14000] [--sweep]
///     render-scene --check <Scenes folder>
///
/// `--sweep` moves a simulated cursor across the scene, and `--from` starts the clock late.
@main
enum RenderScene {
    static let aspect: Float = 2880 / 1864

    static func main() throws {
        let arguments = CommandLine.arguments
        if arguments.count == 3, arguments[1] == "--check" {
            try Checks.run(scenes: URL(fileURLWithPath: arguments[2], isDirectory: true))
            return
        }
        guard arguments.count > 2 else {
            print("usage: render-scene <scene folder> <output folder> [--width 1600] [--still 5,20] [--clip 10,6] [--from 14000] [--sweep]\n"
                  + "       render-scene --check <Scenes folder>")
            exit(2)
        }
        func option(_ name: String) -> String? {
            arguments.firstIndex(of: name).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
        }
        let scene = try LiveScene(folder: URL(fileURLWithPath: arguments[1]))
        let output = URL(fileURLWithPath: arguments[2], isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let stills = (option("--still") ?? "8").split(separator: ",").compactMap { Float($0) }
        let clip = option("--clip")?.split(separator: ",").compactMap { Float($0) }
        let clipRange = clip.map { $0[0]...($0[0] + $0[1]) }

        var offscreen = Offscreen(scene: scene, width: option("--width").flatMap(Int.init) ?? scene.settings.renderWidth,
                                  startTime: option("--from").flatMap(Float.init) ?? 0,
                                  sweeping: arguments.contains("--sweep"))
        let fps = Float(scene.settings.framesPerSecond)
        let wanted = Set(clip == nil ? stills.map { Int($0 * fps) } : [])
        var clipIndex = 0
        for frame in 0...Int((clipRange?.upperBound ?? stills.max()!) * fps) {
            try offscreen.renderFrame()
            let time = Float(frame) / fps
            if wanted.contains(frame) {
                try offscreen.save(to: output.appendingPathComponent("\(scene.name) \(String(format: "%.1f", time))s.jpg"))
            } else if let clipRange, clipRange.contains(time) {
                try offscreen.save(to: output.appendingPathComponent(String(format: "frame-%04d.jpg", clipIndex)))
                clipIndex += 1
            }
        }
        print(offscreen.timingSummary)
    }
}

struct Offscreen {
    let scene: LiveScene
    let target: MTLTexture
    private let pass = MTLRenderPassDescriptor()
    private var motion: CursorMotion
    private var buffers: [MTLTexture]
    private var frame = 0
    private let sweeping: Bool
    private var gpuTimes: [Double] = []

    init(scene: LiveScene, width: Int, startTime: Float = 0, sweeping: Bool) {
        self.scene = scene
        self.sweeping = sweeping
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: LiveScene.outputFormat, width: width,
            height: Int((Float(width) / RenderScene.aspect).rounded()), mipmapped: false)
        descriptor.usage = .renderTarget
        descriptor.storageMode = .shared
        target = scene.device.makeTexture(descriptor: descriptor)!
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        motion = CursorMotion(aspect: RenderScene.aspect, time: startTime)
        buffers = scene.makeBuffers(aspect: RenderScene.aspect)
    }

    mutating func renderFrame() throws {
        let step = 1 / Float(scene.settings.framesPerSecond)
        let t = Float(frame) * step
        let cursor = SIMD2(RenderScene.aspect * (0.5 + 0.34 * sin(t * 1.9)), 0.5 + 0.30 * sin(t * 2.7 + 0.6))
        motion.advance(step: step, cursor: sweeping ? cursor : nil)
        frame += 1
        var uniforms = motion.uniforms
        uniforms.resolution = SIMD2(Float(target.width), Float(target.height))
        let commands = scene.queue.makeCommandBuffer()!
        scene.encode(to: pass, commands: commands, uniforms: uniforms, buffers: &buffers)
        commands.commit()
        commands.waitUntilCompleted()
        if let error = commands.error { throw error }
        gpuTimes.append(commands.gpuEndTime - commands.gpuStartTime)
    }

    var pixels: [UInt8] {
        var bytes = [UInt8](repeating: 0, count: target.width * target.height * 4)
        target.getBytes(&bytes, bytesPerRow: target.width * 4,
                        from: MTLRegionMake2D(0, 0, target.width, target.height), mipmapLevel: 0)
        return bytes
    }

    var timingSummary: String {
        let sorted = gpuTimes.sorted()
        let median = sorted[sorted.count / 2] * 1000, slow = sorted[sorted.count * 99 / 100] * 1000
        let fps = scene.settings.framesPerSecond
        return String(format: "%@: %dx%d at %d fps, GPU %.1f ms median, %.1f ms p99, about %.0f%% of the GPU",
                      scene.name, target.width, target.height, fps, median, slow, median * Double(fps) / 10)
    }

    func save(to url: URL) throws {
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue).union(.byteOrder32Little)
        let image = CGImage(width: target.width, height: target.height, bitsPerComponent: 8, bitsPerPixel: 32,
                            bytesPerRow: target.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info,
                            provider: CGDataProvider(data: Data(pixels) as CFData)!, decode: nil,
                            shouldInterpolate: false, intent: .defaultIntent)!
        try NSBitmapImageRep(cgImage: image)
            .representation(using: .jpeg, properties: [.compressionFactor: 0.93])!.write(to: url)
    }
}

enum Checks {
    private static var failures = 0

    private static func expect(_ condition: Bool, _ behavior: String) {
        print(condition ? "  ok    \(behavior)" : "  FAIL  \(behavior)")
        if !condition { failures += 1 }
    }

    static func run(scenes folder: URL) throws {
        print("Cursor and clock")
        checkMotion()
        let scenes = LiveSceneLibrary(folder: folder).available()
        expect(!scenes.isEmpty, "finds scenes in \(folder.lastPathComponent)")
        for url in scenes {
            print(url.lastPathComponent)
            try checkScene(LiveScene(folder: url))
        }
        print(failures == 0 ? "All checks passed." : "\(failures) checks failed.")
        exit(failures == 0 ? 0 : 1)
    }

    private static func checkMotion() {
        let step: Float = 1 / 60
        expect(MemoryLayout<LiveSceneUniforms>.stride == 64, "uniforms match the size of the Metal struct")

        var late = CursorMotion(aspect: 1.5, time: CursorMotion.clockLength - 1)
        var darkest: Float = 1, latest: Float = 0
        for _ in 0..<180 {
            late.advance(step: step, cursor: nil)
            darkest = min(darkest, late.uniforms.fade)
            latest = max(latest, late.uniforms.time)
        }
        expect(latest < CursorMotion.clockLength && late.uniforms.time < 3, "the clock restarts instead of growing forever")
        expect(darkest < 0.05, "the restart is hidden behind a fade")

        var resting = CursorMotion(aspect: 1.5)
        for _ in 0..<120 { resting.advance(step: step, cursor: SIMD2(0.4, 0.4)) }
        expect(resting.uniforms.energy < 0.001 && resting.uniforms.pulseAge > 100, "a still cursor causes no reaction")

        var moving = CursorMotion(aspect: 1.5)
        var pulses = 0, lastAge: Float = 1000
        for frame in 0..<600 {
            moving.advance(step: step, cursor: SIMD2(0.75 + 0.5 * sin(Float(frame) * step * 5), 0.5))
            if moving.uniforms.pulseAge < lastAge { pulses += 1 }
            lastAge = moving.uniforms.pulseAge
        }
        expect(moving.uniforms.energy > 0.5, "a moving cursor raises the energy")
        expect((1...3).contains(pulses), "constant fast movement still leaves seconds between pulses (\(pulses) in 10 s)")
        for _ in 0..<900 { moving.advance(step: step, cursor: nil) }
        expect(moving.uniforms.energy < 0.01, "the reaction fades after the cursor leaves")

        var returning = CursorMotion(aspect: 1.5)
        returning.advance(step: step, cursor: SIMD2(0.1, 0.1))
        returning.advance(step: step, cursor: nil)
        returning.advance(step: step, cursor: SIMD2(1.4, 0.9))
        expect(simd_length(returning.uniforms.velocity) < 0.001, "returning from another screen is not a sudden swipe")
    }

    private static func checkScene(_ scene: LiveScene) throws {
        func frames(from start: Float, sweeping: Bool, _ seconds: [Float]) throws -> [[UInt8]] {
            var offscreen = Offscreen(scene: scene, width: 480, startTime: start, sweeping: sweeping)
            let fps = Float(scene.settings.framesPerSecond)
            let wanted = Set(seconds.map { Int($0 * fps) })
            var result: [[UInt8]] = []
            for frame in 0...wanted.max()! {
                try offscreen.renderFrame()
                if wanted.contains(frame) { result.append(offscreen.pixels) }
            }
            return result
        }
        let calm = try frames(from: 0, sweeping: false, [2, 3, 4])
        let touched = try frames(from: 0, sweeping: true, [2, 3, 4])
        let late = try frames(from: CursorMotion.clockLength - 60, sweeping: false, [2, 4])
        expect(contrast(calm[2]) > 6, "draws a picture")
        expect(average(change(calm[0], calm[2])) > 0.25, "moves on its own")
        // Reactions are local, so look at the area that changed most. An untouched run is repeatable.
        let reaction = zip(calm, touched).map { change($0, $1).max()! }.max()!
        expect(reaction > 12, "reacts to the cursor (strongest local change \(Int(reaction)) of 255)")
        expect(contrast(late[1]) > 6 && average(change(late[0], late[1])) > 0.25, "still works after four hours")
    }

    private static func contrast(_ pixels: [UInt8]) -> Double {
        let green = stride(from: 1, to: pixels.count, by: 4).map { Double(pixels[$0]) }
        let mean = green.reduce(0, +) / Double(green.count)
        return (green.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(green.count)).squareRoot()
    }

    /// Change in each 8-pixel run. Averaging a run keeps dither noise from counting as motion.
    private static func change(_ a: [UInt8], _ b: [UInt8]) -> [Double] {
        stride(from: 0, to: a.count - 31, by: 32).map { start in
            let sum = stride(from: start + 1, to: start + 32, by: 4).reduce(0) { $0 + Int(a[$1]) - Int(b[$1]) }
            return abs(Double(sum)) / 8
        }
    }

    private static func average(_ values: [Double]) -> Double { values.reduce(0, +) / Double(values.count) }
}
