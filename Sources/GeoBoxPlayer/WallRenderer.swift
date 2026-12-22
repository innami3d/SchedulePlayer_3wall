import AVFoundation

// Retain the immutable CoreVideo wrapper until Metal finishes reading the frame.
private struct FrameLease: @unchecked Sendable { let texture: CVMetalTexture? }
import MetalKit
import SwiftUI

struct Panel: Codable, Equatable {
    var geo: GeoParameters?
    var lift: CGFloat = 0
    var gain: CGFloat = 1
    var red: CGFloat = 1
    var green: CGFloat = 1
    var blue: CGFloat = 1
    var maskLeft: CGFloat = 0
    var maskRight: CGFloat = 0
    var maskTop: CGFloat = 0
    var maskBottom: CGFloat = 0
    static let grid = (0..<9).map { CGPoint(x:CGFloat($0%3)/2,y:CGFloat($0/3)/2) }
    var mesh = Panel.grid
    static func validMesh(_ points: [CGPoint]) -> Bool {
        points.count == 9 && [0,1,3,4].allSatisfy { i in
            convex([points[i],points[i+1],points[i+3],points[i+4]])
        }
    }

    var left: CGFloat = 0
    var right: CGFloat = 0
    var curve: CGFloat = 1
    var gamma: CGFloat = 2.2
    static func panorama(_ overlap: CGFloat) -> [Panel] {
        let width = 1/(3 - 2*overlap)
        return (0..<3).map { i in
            Panel(left: i == 0 ? 0 : overlap, right: i == 2 ? 0 : overlap,
                  crop: CGRect(x: CGFloat(i)*width*(1-overlap), y: 0, width: width, height: 1))
        }
    }
    var crop: CGRect
    var output = CGRect(x: 0, y: 0, width: 1, height: 1)
    static func validCrop(_ r: CGRect) -> Bool {
        r.width > 0 && r.height > 0 && r.minX >= 0 && r.minY >= 0 && r.maxX <= 1.0000001 && r.maxY <= 1.0000001
    }
    static func thirds() -> [Panel] {
        (0..<3).map { Panel(crop: CGRect(x: CGFloat($0)/3, y: 0, width: 1.0/3, height: 1)) }
    }
    static let square = [CGPoint.zero, CGPoint(x:1,y:0), CGPoint(x:0,y:1), CGPoint(x:1,y:1)]
    var corners = Panel.square

    static func convex(_ c: [CGPoint]) -> Bool {
        guard c.count == 4 else { return false }
        let cycle = [c[0], c[1], c[3], c[2], c[0], c[1]]
        return (0..<4).allSatisfy { i in
            let a = cycle[i], b = cycle[i+1], d = cycle[i+2]
            return (b.x-a.x)*(d.y-b.y) - (b.y-a.y)*(d.x-b.x) > 0.0001
        }
    }

    // Homogeneous clip coordinates keep the texture continuous across triangles.
    func project(_ uv: CGPoint) -> (CGPoint, CGFloat) {
        let a = corners[0], b = corners[1], c = corners[2], d = corners[3]
        let u = CGPoint(x:b.x-d.x, y:b.y-d.y), v = CGPoint(x:c.x-d.x, y:c.y-d.y)
        let r = CGPoint(x:a.x-b.x-c.x+d.x, y:a.y-b.y-c.y+d.y)
        let det = u.x*v.y - u.y*v.x
        let g = (r.x*v.y-r.y*v.x)/det, h = (u.x*r.y-u.y*r.x)/det
        let w = 1 + g*uv.x + h*uv.y
        func axis(_ p: CGFloat, _ q: CGFloat, _ t: CGFloat) -> CGFloat {
            (p + ((1+g)*q-p)*uv.x + ((1+h)*t-p)*uv.y)/w
        }
        return (CGPoint(x:axis(a.x,b.x,c.x), y:axis(a.y,b.y,c.y)), w)
    }

    var vertices: [SIMD4<Float>] {
        let indices = [0,1,3,4].flatMap { start in [0,1,3,1,4,3].map { start+$0 } }
        return indices.flatMap { i -> [SIMD4<Float>] in
            let uv = Self.grid[i]
            let (p,w) = project(mesh[i])
            let x = output.minX + p.x*output.width, y = output.minY + p.y*output.height
            let s = crop.minX + uv.x*crop.width, t = crop.minY + uv.y*crop.height
            return [SIMD4(Float(x),Float(y),Float(s),Float(t)), SIMD4(Float(uv.x),Float(uv.y),Float(w),0)]
        }
    }
}

final class WallGPU {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let pipeline: MTLRenderPipelineState
    let blank: MTLTexture
    var cache: CVMetalTextureCache?
    // One immutable mesh per output. The preview and the projector share it.
    private struct Mesh {
        let panel: Panel
        let buffer: MTLBuffer
        let count: Int
        let parameters: [SIMD4<Float>]
    }
    private var meshes: [Int:Mesh] = [:]
    init?() {
        guard let d = MTLCreateSystemDefaultDevice(), let q = d.makeCommandQueue(),
              let t = d.makeTexture(descriptor: .texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 1, height: 1, mipmapped: false)) else { return nil }
        device = d; queue = q; blank = t
        var pixel: UInt32 = 0
        t.replace(region: MTLRegionMake2D(0,0,1,1), mipmapLevel: 0, withBytes: &pixel, bytesPerRow: 4)
        do {
            let lib = try d.makeLibrary(source: Self.shader, options: nil)
            let p = MTLRenderPipelineDescriptor()
            p.vertexFunction = lib.makeFunction(name: "project")
            p.fragmentFunction = lib.makeFunction(name: "shade")
            p.colorAttachments[0].pixelFormat = .bgra8Unorm
            pipeline = try d.makeRenderPipelineState(descriptor: p)
        } catch { NSLog("Metal: %@", error.localizedDescription); return nil }
        guard CVMetalTextureCacheCreate(nil, nil, d, nil, &cache) == kCVReturnSuccess else { return nil }
    }

    static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    struct V { float4 pos [[position]]; float2 uv; float2 local; };
    vertex V project(uint i [[vertex_id]], constant float4 *points [[buffer(0)]]) {
        float4 p = points[2*i], q = points[2*i+1];
        return { float4(2*p.x-1, 1-2*p.y, 0, 1)*q.z, p.zw, q.xy };
    }
    float edge(float distance, float width, float power) {
        if (width <= 0) return 1;
        float t = saturate(distance/width);
        float x = pow(t,power);
        return x/(x + pow(1-t,power));
    }
    fragment float4 shade(V v [[stage_in]], texture2d<float> src [[texture(0)]], constant float4 *a [[buffer(0)]]) {
        constexpr sampler s(filter::linear, address::clamp_to_edge);
        float2 uv = v.uv;
        float2 limits = float2(0,1);
        if (a[5].w > 0 && (a[24].z > 0 || a[24].w < 1)) {
            float2 band = a[24].zw;
            if (a[1].x == 0 && a[1].z == 0 && (uv.y < band.x || uv.y > band.y))
                return float4(0,0,0,1);
            float pad = min(0.5f/float(src.get_height()), (band.y-band.x)*0.5f);
            limits = band + float2(pad,-pad);
            uv.y = clamp(uv.y,limits.x,limits.y);
        }
        float3 rgb = mix(a[0].rgb, src.sample(s,uv).rgb, a[0].w);
        if (a[1].x > 0) {
            float2 grid = fract(v.uv * float2(48,9));
            float line = step(abs(v.uv.x - fract(a[1].y / 360)), .003);
            rgb = float3(.12 + .65 * float(min(grid.x,grid.y)<.035), v.uv.x, v.uv.y) + line;
            float2 digit = (v.local - float2(.32,.42)) * float2(16,7);
            if (all(digit>=0) && digit.x<6 && digit.y<1) {
                int bits[10] = { 31599, 11415, 29671, 29647, 23497, 31183, 31215, 29257, 31727, 31695 };
                int n = int(a[1].y / pow(10.0f, 5.0f-floor(digit.x))) % 10;
                int k = int(fract(digit.x)*4);
                int b = 14 - int(digit.y*5)*3 - min(k,2);
                rgb = float3(k<3 && (bits[n] & (1<<b)) ? 1.0 : 0.0);
            }
        }
        if (a[1].z > 0) rgb = float3(a[1].z);
        if (a[5].w > 0) {
            if (a[1].w == 0 && a[1].x == 0 && a[1].z == 0) return float4(0,0,0,1);
            float2 pos = v.pos.xy/a[24].xy;
            float4 screen = float4(pos.x,1-pos.x,pos.y,1-pos.y);
            float4 local = float4(v.local.x,1-v.local.x,v.local.y,1-v.local.y);
            if (any(screen < a[8]) || any(local < a[7])) return float4(0,0,0,1);
            bool test = a[1].x > 0 || a[1].z > 0;
            if (a[1].x > 0 && a[1].z == 0) {
                float2 px = v.local*a[5].xy;
                float2 cell = fmod(px,a[5].zz);
                float2 line = max(float2(1),fwidth(px));
                rgb = float3(any(cell<line) ? 1.0 : .03);
            }
            if (!test) {
                if (any(v.uv<0) || any(v.uv>1)) return float4(0,0,0,1);
                if (a[12].w != 0) {
                    float2 stepUV = 1.0/float2(src.get_width(),src.get_height());
                    float3 blur = (src.sample(s,uv+float2(stepUV.x,0)).rgb + src.sample(s,uv-float2(stepUV.x,0)).rgb
                                 + src.sample(s,float2(uv.x,min(limits.y,uv.y+stepUV.y))).rgb + src.sample(s,float2(uv.x,max(limits.x,uv.y-stepUV.y))).rgb)*.25;
                    rgb += a[12].w*(rgb-mix(a[0].rgb,blur,a[0].w));
                }
                float3 axis = normalize(float3(1));
                float angle = a[14].z;
                rgb = rgb*cos(angle) + cross(axis,rgb)*sin(angle) + axis*dot(axis,rgb)*(1-cos(angle));
                rgb = mix(float3(dot(rgb,float3(.2126,.7152,.0722))),rgb,a[14].w);
                rgb = (rgb-.5)*a[14].y + .5 + a[14].x;
            }
            float4 d = local-a[7];
            float4 e = a[6];
            float weight = edge(d.x,e.x,1)*edge(d.y,e.y,1)*edge(d.z,e.z,1)*edge(d.w,e.w,1);
            float4 bounds = e+a[13];
            int col = local.x<bounds.x ? 0 : (local.y<bounds.y ? 2 : 1);
            int row = local.z<bounds.z ? 0 : (local.w<bounds.w ? 2 : 1);
            float3 offset = a[15+row*3+col].rgb;
            rgb = rgb*a[11].rgb + a[12].rgb;
            float3 ramp = pow(float3(weight),1.0/a[9].rgb);
            rgb *= ramp * mix(float3(1),a[10].rgb,4*weight*(1-weight));
            return float4(saturate(rgb + offset*(1-rgb)),1);
        }
        float weight = edge(v.local.x, a[2].x, a[2].z) * edge(1-v.local.x, a[2].y, a[2].z);
        if (v.local.x < a[4].x || 1-v.local.x < a[4].y ||
            v.local.y < a[4].z || 1-v.local.y < a[4].w) return float4(0,0,0,1);
        float inside = step(a[2].x, v.local.x) * step(a[2].y, 1-v.local.x);
        float lift = a[3].w * inside;
        rgb = (lift + (1-lift)*rgb) * a[3].rgb * pow(weight, 1/a[2].w);
        return float4(rgb,1);
    }
    """

    @discardableResult func encode(_ buffer: MTLCommandBuffer, into texture: MTLTexture, input: MTLTexture?,
                panel: Panel, fade: SIMD4<Float>, pattern: Bool, frame: Int, level: Float = 0, channel: Int = 0) -> Bool {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0,0,0,1)
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return false }
        encoder.setRenderPipelineState(pipeline)
        if meshes[channel]?.panel != panel {
            let vertices = panel.geo?.vertices ?? panel.vertices
            guard let storage = device.makeBuffer(bytes: vertices, length: vertices.count * 16) else {
                encoder.endEncoding()
                return false
            }
            meshes[channel] = Mesh(panel:panel, buffer:storage, count:vertices.count/2,
                                   parameters:panel.geo?.uniforms ?? [.zero])
        }
        guard let mesh = meshes[channel] else { encoder.endEncoding(); return false }
        encoder.setVertexBuffer(mesh.buffer, offset:0, index:0)
        var args = [fade, SIMD4<Float>(pattern ? 1 : 0, Float(frame % 1000000), level, input == nil ? 0 : 1),
                    SIMD4(Float(panel.left), Float(panel.right), Float(panel.curve), Float(panel.gamma)),
                    SIMD4(Float(panel.red*panel.gain), Float(panel.green*panel.gain), Float(panel.blue*panel.gain), Float(panel.lift)),
                    SIMD4(Float(panel.maskLeft), Float(panel.maskRight), Float(panel.maskTop), Float(panel.maskBottom))]
        args += mesh.parameters
        let band = panel.geo?.inputBand
        args.append(SIMD4(Float(texture.width),Float(texture.height),Float(band?.start ?? 0),Float(band?.end ?? 1)))
        encoder.setFragmentBytes(args, length: args.count * 16, index: 0)
        encoder.setFragmentTexture(input ?? blank, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: mesh.count)
        encoder.endEncoding()
        return true
    }
}

// Immutable after encoding. Only the main actor presents completed drawables.
private struct WallBatch: @unchecked Sendable {
    let surfaces: [CAMetalDrawable]
    @MainActor func present() {
        guard surfaces.count == 3 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for surface in surfaces { surface.present() }
        CATransaction.commit()
    }
}

@MainActor
final class WallRenderer: ObservableObject {
    var onPanelEdit: (() -> Void)?
    @Published var panels = Panel.geoThirds() {
        didSet { if panels != oldValue { onPanelEdit?() } }
    }
    @Published var level: Float = 0
    @Published var pattern = false
    @Published var message = ""
    @Published private(set) var multi = false
    private(set) var frame = 0
    var expected: WallProfile?
    private var monitor = WallMonitor()
    @Published var metrics = "描画待機中"
    func resetMonitor() { monitor = WallMonitor(); metrics = "計測開始" }
    lazy var gpu = WallGPU()
    private weak var item: AVPlayerItem?
    private var tap: AVPlayerItemVideoOutput?
    private weak var image: NSImage?
    private var videoTexture: CVMetalTexture?
    private(set) var source: MTLTexture?
    private var windows: [NSWindow] = []
    private var outputs: [WallView] = []
    private var presentation = WallPresentation()
    private var pendingBatch: UUID?
    private(set) var presentedBatches = 0
    private var fallback = WallImageOutput()
    @Published var compatibility = false {
        didSet {
            guard oldValue != compatibility else { return }
            presentation.reset()
            pendingBatch = nil
            fallback = WallImageOutput()
            for view in outputs {
                view.isHidden = compatibility
                view.superview?.layer?.contents = nil
            }
            if active { outputStatus = "表示切替中" }
        }
    }
    @Published private(set) var outputStatus = ""
    private var lastStatusUpdate = 0.0
    private var previews = NSHashTable<MTKView>.weakObjects()
    var active: Bool { !windows.isEmpty }

    func view(_ index: Int, preview: Bool, frame: NSRect = .zero) -> WallView {
        let v = WallView(frame: frame, device: gpu?.device)
        v.index = index
        v.isPaused = true
        v.enableSetNeedsDisplay = false
        if preview { previews.add(v) }
        return v
    }

    func start(_ screens: [NSScreen]) {
        guard screens.count == 3, gpu != nil else { message = "Metal または出力先を確認してください"; return }
        openWindows(screens.map { ($0, $0.frame) })
    }

    func openWindows(_ targets: [(NSScreen, NSRect)]) {
        close()
        multi = true
        resetMonitor()
        for (index, target) in targets.enumerated() {
            let (screen, rect) = target
            let bounds = NSRect(origin:.zero, size:rect.size)
            let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false, screen: screen)
            window.isReleasedWhenClosed = false
            window.backgroundColor = .black
            window.isOpaque = true
            window.ignoresMouseEvents = true
            window.hidesOnDeactivate = false
            window.level = .screenSaver
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            // Keep AppKit's window backing layer separate from the Metal surface.
            let container = NSView(frame: bounds)
            container.wantsLayer = true
            let surface = view(index, preview:false, frame:bounds)
            surface.autoresizingMask = [.width, .height]
            surface.isHidden = compatibility
            container.addSubview(surface)
            window.contentView = container
            window.setFrame(rect, display:true)
            outputs.append(surface)
            windows.append(window)
            window.orderFrontRegardless()
            surface.syncDrawableSize()
            if let layer = surface.layer as? CAMetalLayer {
                layer.presentsWithTransaction = true
                layer.displaySyncEnabled = true
                layer.maximumDrawableCount = 3
                layer.isOpaque = true
            }
        }
        message = ""
        outputStatus = "3面の表示を確認中"
    }

    func close() {
        presentation.reset()
        pendingBatch = nil
        presentedBatches = 0
        fallback = WallImageOutput()
        outputs.removeAll()
        windows.forEach { $0.close() }
        windows.removeAll()
        outputStatus = ""
        level = 0; pattern = false
    }

    func hold() { multi = true }
    func single() { close(); expected = nil; multi = false; message = "" }

    func updateSource(_ media: LaneMedia, gpu: WallGPU) {
        let current = media.player.currentItem
        if current !== item || media.image !== image || (current == nil && media.image == nil && source != nil) {
            if let item, let tap { item.remove(tap) }
            item = current; image = media.image; tap = nil; source = nil; videoTexture = nil
            if let current {
                let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                    kCVPixelBufferMetalCompatibilityKey as String: true])
                current.add(output); tap = output
            } else if let cg = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                source = try? MTKTextureLoader(device: gpu.device).newTexture(cgImage: cg, options: [.SRGB:false])
            }
        }
        guard let tap, let cache = gpu.cache else { return }
        let time = media.player.currentTime()
        guard tap.hasNewPixelBuffer(forItemTime: time),
              let pixel = tap.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) else { return }
        upload(pixel,cache:cache)
    }

    private var lastCapture: CMSampleBuffer?
    func updateCamera(_ sample: CMSampleBuffer?, gpu: WallGPU) {
        if let item, let tap { item.remove(tap) }
        item = nil; tap = nil; image = nil
        guard let sample, let pixel = sample.imageBuffer, let cache = gpu.cache else {
            lastCapture = nil; source = nil; videoTexture = nil
            return
        }
        guard lastCapture !== sample || source == nil else { return }
        if lastCapture == nil { source = nil; videoTexture = nil }
        upload(pixel,cache:cache)
        lastCapture = sample
    }

    private func upload(_ pixel: CVPixelBuffer, cache: CVMetalTextureCache) {
        var texture: CVMetalTexture?
        if CVMetalTextureCacheCreateTextureFromImage(nil, cache, pixel, nil, .bgra8Unorm,
            CVPixelBufferGetWidth(pixel), CVPixelBufferGetHeight(pixel), 0, &texture) == kCVReturnSuccess, let texture {
            videoTexture = texture
            source = CVMetalTextureGetTexture(texture)
        }
    }

    func render(_ engine: PlaybackEngine) {
        let views = outputs + previews.allObjects.compactMap { $0 as? WallView }.filter { $0.window?.isVisible == true }
        guard !views.isEmpty else {
            if let item, let tap { item.remove(tap) }
            item = nil; tap = nil; source = nil; image = nil; videoTexture = nil
            lastCapture = nil
            monitor.previous = nil
            return
        }
        guard let gpu, let buffer = gpu.queue.makeCommandBuffer() else { return }
        if engine.schedulerSelected {
            if lastCapture != nil { lastCapture = nil; source = nil; videoTexture = nil }
            updateSource(engine.videoMedia, gpu: gpu)
        } else {
            updateCamera(engine.liveSample,gpu:gpu)
        }
        frame += 1
        let c = NSColor(hex: engine.videoFadeColorHex).usingColorSpace(.deviceRGB) ?? .black
        let fade = engine.videoVisible ? SIMD4(Float(c.redComponent), Float(c.greenComponent), Float(c.blueComponent), Float(engine.videoOpacity)) : .zero
        let content: WallPresentation.Content = pattern || level > 0 ? .pattern :
            !engine.videoVisible || engine.videoOpacity <= 0 ? .idle : source == nil ? .waiting : .media
        if presentation.content != content { presentation.reset(content) }
        let generation = presentation.generation
        let images = compatibility && active ? fallback : nil
        let copying = images?.prepare(device:gpu.device, sizes:outputs.map(\.drawableSize)) == true
        // Never block the main actor waiting for drawables held by our completion task.
        let submit = active && images == nil && pendingBatch == nil
        var surfaces: [CAMetalDrawable] = []
        var count = 0
        var imagesEncoded = 0
        for (slot, view) in views.enumerated() {
            if slot < outputs.count, let images {
                if copying {
                    if gpu.encode(buffer, into:images.textures[slot], input:source, panel:panels[slot],
                               fade:fade, pattern:pattern, frame:frame, level:level, channel:slot) { count += 1; imagesEncoded += 1 }
                }
                continue
            }
            if slot < outputs.count && (!submit || view.isHidden) { continue }
            guard let layer = view.layer as? CAMetalLayer, let drawable = layer.nextDrawable() else { continue }
            guard gpu.encode(buffer, into: drawable.texture, input: source, panel: panels[view.index], fade: fade, pattern: pattern, frame: frame, level: level, channel:view.index) else { continue }
            if slot < outputs.count {
                drawable.addPresentedHandler { [weak self] shown in
                    let time = shown.presentedTime
                    Task { @MainActor in
                        self?.presentation.record(slot, at:time, generation:generation)
                    }
                }
                surfaces.append(drawable)
            } else {
                buffer.present(drawable)
            }
            count += 1
        }
        let batch = surfaces.count == 3 ? WallBatch(surfaces: surfaces) : nil
        let token = batch.map { _ in UUID() }
        if let token { pendingBatch = token }
        let copyComplete = copying && imagesEncoded == 3
        let now = CACurrentMediaTime()
        if active && now - lastStatusUpdate > 0.25 {
            let status = (compatibility ? "互換 · " : "") + presentation.summary(at:now)
            if outputStatus != status { outputStatus = status }
            lastStatusUpdate = now
        }
        if monitor.tick(now, missed:count != views.count) {
            metrics = monitor.report + "   #\(frame)"
        }
        buffer.addCompletedHandler { [weak self, lease = FrameLease(texture: videoTexture)] cmd in
            withExtendedLifetime(lease) {}
            let duration = (cmd.gpuEndTime-cmd.gpuStartTime)*1000
            let failed = cmd.status == .error
            let frames = copyComplete && !failed ? images?.readImages() : nil
            Task { @MainActor in
                if let token, let batch, let self, self.pendingBatch == token {
                    self.pendingBatch = nil
                    if !failed && self.presentation.generation == generation {
                        batch.present()
                        self.presentedBatches += 1
                    }
                }
                if copying, let images, let self, self.fallback === images {
                    images.busy = false
                    if let frames, frames.count == 3, frames.allSatisfy({ $0 != nil }), self.presentation.generation == generation {
                        CATransaction.begin()
                        CATransaction.setDisableActions(true)
                        for (i, frame) in frames.enumerated() {
                            guard let layer = self.outputs[i].superview?.layer, let frame else { continue }
                            layer.contents = frame
                            self.presentation.record(i, at:CACurrentMediaTime(), generation:generation)
                        }
                        CATransaction.commit()
                    }
                }
                self?.monitor.gpuMS = duration
                if failed && self?.presentation.generation == generation {
                    self?.close()
                    self?.message = "GPU描画エラー。出力を確認してください"
                }
            }
        }
        buffer.commit()
    }
}
final class WallView: MTKView {
    var index = 0

    func syncDrawableSize() {
        guard window != nil else { return }
        let pixels = convertToBacking(bounds).size
        if pixels.width > 0 && pixels.height > 0 && drawableSize != pixels {
            drawableSize = pixels
        }
    }
    override func layout() { super.layout(); syncDrawableSize() }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        syncDrawableSize()
    }
}

// A single in-flight set bounds the cost of the optional image path. The main
// actor only changes textures after the Metal completion handler has read them.
private final class WallImageOutput: @unchecked Sendable {
    var busy = false
    private(set) var textures: [MTLTexture] = []

    @MainActor func prepare(device: MTLDevice, sizes: [CGSize]) -> Bool {
        guard !busy, sizes.count == 3 else { return false }
        if textures.count != sizes.count || zip(textures,sizes).contains(where: {
            $0.width != Int($1.width) || $0.height != Int($1.height)
        }) {
            textures = sizes.compactMap { size in
                guard size.width >= 1, size.height >= 1 else { return nil }
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,
                    width:Int(size.width), height:Int(size.height), mipmapped:false)
                d.storageMode = .shared
                d.usage = .renderTarget
                return device.makeTexture(descriptor:d)
            }
        }
        busy = textures.count == 3
        return busy
    }

    func readImages() -> [CGImage?] {
        textures.map { texture in
            let w = texture.width, h = texture.height
            var data = Data(count:w*h*4)
            data.withUnsafeMutableBytes { bytes in
                if let address = bytes.baseAddress {
                    texture.getBytes(address, bytesPerRow:w*4, from:MTLRegionMake2D(0,0,w,h), mipmapLevel:0)
                }
            }
            guard let provider = CGDataProvider(data:data as CFData) else { return nil }
            let info = CGBitmapInfo.byteOrder32Little.union(CGBitmapInfo(rawValue:CGImageAlphaInfo.noneSkipFirst.rawValue))
            return CGImage(width:w,height:h,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:w*4,
                           space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:info,provider:provider,
                           decode:nil,shouldInterpolate:false,intent:.defaultIntent)
        }
    }
}
