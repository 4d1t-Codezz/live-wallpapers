import AppKit
import Foundation
import Metal
import MetalKit
import simd

/// Settings read from `scene.json` in each folder under `Scenes`.
struct LiveSceneSettings: Decodable {
    let symbol: String
    let images: [String]
    let framesPerSecond: Int
    let renderWidth: Int
    /// Width of the optional `sceneBuffer` pass, whose previous frame the shader can read back.
    let bufferWidth: Int?
}

/// Mirrors `struct Scene` in Common.metal.
struct LiveSceneUniforms {
    var time: Float = 0
    var aspect: Float = 1
    var energy: Float = 0
    var delta: Float = 0
    var cursor: SIMD2<Float> = .zero
    var velocity: SIMD2<Float> = .zero
    var drift: SIMD2<Float> = .zero
    var resolution: SIMD2<Float> = .zero
    var pulse: SIMD2<Float> = .zero
    var pulseAge: Float = 1000
    var fade: Float = 1
}

/// Turns raw pointer samples into the smoothed values that the shaders react to.
struct CursorMotion {
    /// Float time loses sub-frame precision after several hours, so the clock restarts behind a short fade.
    static let clockLength: Float = 4 * 3600
    private static let fadeLength: Float = 1.5
    private static let pulseCooldown: Float = 3.5

    private(set) var uniforms = LiveSceneUniforms()
    private var previous: SIMD2<Float>?

    init(aspect: Float, time: Float = 0) {
        uniforms.time = time
        uniforms.aspect = aspect
        uniforms.cursor = SIMD2(aspect * 0.5, 0.5)
        uniforms.drift = uniforms.cursor
    }

    mutating func advance(step: Float, cursor: SIMD2<Float>?) {
        let step = max(0.0001, min(step, 0.1))
        uniforms.delta = step
        uniforms.time += step
        uniforms.pulseAge += step
        if uniforms.time >= Self.clockLength { uniforms.time = 0 }
        uniforms.fade = min(1, min(uniforms.time, Self.clockLength - uniforms.time) / Self.fadeLength)

        var measured = SIMD2<Float>.zero
        if let cursor, let previous { measured = (cursor - previous) / step }
        if previous == nil, let cursor { uniforms.cursor = cursor }
        previous = cursor

        uniforms.velocity += (measured - uniforms.velocity) * (1 - exp(-step * 14))
        if let cursor {
            uniforms.cursor += (cursor - uniforms.cursor) * (1 - exp(-step * 18))
            uniforms.drift += (cursor - uniforms.drift) * (1 - exp(-step * 1.1))
        }
        let activity = min(1, simd_length(uniforms.velocity) * 1.6)
        let rate: Float = activity > uniforms.energy ? 5 : 0.55
        uniforms.energy += (activity - uniforms.energy) * (1 - exp(-step * rate))

        if let cursor, activity > 0.85, uniforms.pulseAge > Self.pulseCooldown {
            uniforms.pulse = cursor
            uniforms.pulseAge = 0
        }
    }
}

final class LiveScene {
    let name: String
    let settings: LiveSceneSettings
    let device: MTLDevice
    let queue: MTLCommandQueue
    private let imagePipeline: MTLRenderPipelineState
    private let bufferPipeline: MTLRenderPipelineState?
    private let images: [MTLTexture]

    static let outputFormat = MTLPixelFormat.bgra8Unorm
    private static let bufferFormat = MTLPixelFormat.rgba16Float
    private static let bufferTextureIndex = 7

    init(folder: URL) throws {
        name = folder.lastPathComponent
        settings = try Self.settings(in: folder)
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw NSError(domain: "LiveScene", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Metal is unavailable."])
        }
        self.device = device
        self.queue = queue

        let common = folder.deletingLastPathComponent().appendingPathComponent("Common.metal")
        let source = try String(contentsOf: common, encoding: .utf8)
            + String(contentsOf: folder.appendingPathComponent("Scene.metal"), encoding: .utf8)
        let library = try device.makeLibrary(source: source, options: nil)

        func pipeline(_ fragment: MTLFunction, _ format: MTLPixelFormat) throws -> MTLRenderPipelineState {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "sceneVertex")
            descriptor.fragmentFunction = fragment
            descriptor.colorAttachments[0].pixelFormat = format
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }
        guard let image = library.makeFunction(name: "sceneImage") else {
            throw NSError(domain: "LiveScene", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "\(folder.lastPathComponent) has no sceneImage function."])
        }
        imagePipeline = try pipeline(image, Self.outputFormat)
        bufferPipeline = try library.makeFunction(name: "sceneBuffer").map { try pipeline($0, Self.bufferFormat) }

        let loader = MTKTextureLoader(device: device)
        images = try settings.images.map { file in
            try loader.newTexture(URL: folder.appendingPathComponent(file), options: [
                .SRGB: false,
                .generateMipmaps: true,
                .textureUsage: NSNumber(value: MTLTextureUsage.shaderRead.rawValue)
            ])
        }
    }

    static func settings(in folder: URL) throws -> LiveSceneSettings {
        let data = try Data(contentsOf: folder.appendingPathComponent("scene.json"))
        return try JSONDecoder().decode(LiveSceneSettings.self, from: data)
    }

    /// Two textures, because a pass cannot read the texture it is writing.
    func makeBuffers(aspect: Float) -> [MTLTexture] {
        guard bufferPipeline != nil, let width = settings.bufferWidth else { return [] }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: Self.bufferFormat, width: width,
            height: max(1, Int((Float(width) / aspect).rounded())), mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        let textures = (0..<2).compactMap { _ in device.makeTexture(descriptor: descriptor) }
        // Private textures start with undefined contents, which feedback would keep on screen.
        if let commands = queue.makeCommandBuffer() {
            for texture in textures {
                commands.makeRenderCommandEncoder(descriptor: Self.pass(to: texture, load: .clear))?.endEncoding()
            }
            commands.commit()
        }
        return textures
    }

    /// `buffers` is ordered [previous, next] and is swapped once the buffer pass has been encoded.
    func encode(to pass: MTLRenderPassDescriptor, commands: MTLCommandBuffer,
                uniforms: LiveSceneUniforms, buffers: inout [MTLTexture]) {
        if let bufferPipeline, buffers.count == 2 {
            var uniforms = uniforms
            uniforms.resolution = SIMD2(Float(buffers[1].width), Float(buffers[1].height))
            draw(bufferPipeline, Self.pass(to: buffers[1], load: .dontCare), commands, uniforms, buffers[0])
            buffers.swapAt(0, 1)
        }
        draw(imagePipeline, pass, commands, uniforms, buffers.first)
    }

    private func draw(_ pipeline: MTLRenderPipelineState, _ pass: MTLRenderPassDescriptor,
                      _ commands: MTLCommandBuffer, _ uniforms: LiveSceneUniforms, _ buffer: MTLTexture?) {
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        var uniforms = uniforms
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<LiveSceneUniforms>.stride, index: 0)
        for (index, image) in images.enumerated() { encoder.setFragmentTexture(image, index: index) }
        if let buffer { encoder.setFragmentTexture(buffer, index: Self.bufferTextureIndex) }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    private static func pass(to texture: MTLTexture, load: MTLLoadAction) -> MTLRenderPassDescriptor {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = load
        pass.colorAttachments[0].storeAction = .store
        return pass
    }
}

final class LiveSceneView: MTKView, MTKViewDelegate {
    private let scene: LiveScene
    private var motion: CursorMotion
    private var buffers: [MTLTexture]
    private var lastFrame = CACurrentMediaTime()
    private var occlusionObserver: NSObjectProtocol?

    init(scene: LiveScene, screen: NSScreen) {
        self.scene = scene
        let aspect = Float(screen.frame.width / screen.frame.height)
        motion = CursorMotion(aspect: aspect)
        buffers = scene.makeBuffers(aspect: aspect)
        super.init(frame: NSRect(origin: .zero, size: screen.frame.size), device: scene.device)
        colorPixelFormat = LiveScene.outputFormat
        colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        preferredFramesPerSecond = scene.settings.framesPerSecond
        autoResizeDrawable = false
        let width = min(CGFloat(scene.settings.renderWidth), screen.frame.width * screen.backingScaleFactor)
        drawableSize = CGSize(width: width, height: (width / CGFloat(aspect)).rounded())
        delegate = self
    }

    required init(coder: NSCoder) { fatalError("LiveSceneView does not support storyboards") }

    deinit { occlusionObserver.map(NotificationCenter.default.removeObserver) }

    // Nothing is visible behind a full-screen app, so stop drawing there to save battery.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        occlusionObserver.map(NotificationCenter.default.removeObserver)
        occlusionObserver = nil
        guard let window else { return }
        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
                guard let self, let window = self.window else { return }
                self.isPaused = !window.occlusionState.contains(.visible)
            }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    private func scenePoint(_ screenPoint: NSPoint) -> SIMD2<Float>? {
        guard let window else { return nil }
        let local = convert(window.convertPoint(fromScreen: screenPoint), from: nil)
        guard bounds.contains(local) else { return nil }
        return SIMD2(Float(local.x / bounds.height), Float(1 - local.y / bounds.height))
    }

    func draw(in view: MTKView) {
        autoreleasepool {
            let now = CACurrentMediaTime()
            motion.advance(step: Float(now - lastFrame), cursor: scenePoint(NSEvent.mouseLocation))
            lastFrame = now
            guard let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
                  let commands = scene.queue.makeCommandBuffer() else { return }
            var uniforms = motion.uniforms
            uniforms.resolution = SIMD2(Float(drawableSize.width), Float(drawableSize.height))
            scene.encode(to: pass, commands: commands, uniforms: uniforms, buffers: &buffers)
            commands.present(drawable)
            commands.commit()
        }
    }
}

/// The scene folders shown in the menu.
struct LiveSceneLibrary {
    let folder: URL

    func available() -> [URL] {
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        return entries
            .filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("scene.json").path) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
}
