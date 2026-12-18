import AppKit
import CoreText
import MetalKit
import SwiftUI

/// The engraved texture (engrave-sat.glsl, ported to Metal). It's compiled from source when the
/// app starts, so the app builds without Xcode's Metal toolchain.
@MainActor
final class EngraveRenderer {
    static let shared = EngraveRenderer()
    let device: MTLDevice?
    let queue: MTLCommandQueue?
    let pipeline: MTLRenderPipelineState?

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct VOut { float4 pos [[position]]; float2 uv; };
    vertex VOut tw_vertex(uint vid [[vertex_id]]) {
        float2 p = float2((vid & 1) ? 1.0 : -1.0, (vid & 2) ? 1.0 : -1.0);
        VOut o; o.pos = float4(p, 0.0, 1.0); o.uv = float2((p.x + 1.0) * 0.5, 1.0 - (p.y + 1.0) * 0.5);
        return o;
    }
    struct U { float2 res; float time; float sat; float sp; float scale; float boost; float pad; };
    float tw_lines(float2 fc, float sp, float t, float l) {
        float2x2 R = float2x2(float2(0.866, -0.5), float2(0.5, 0.866));
        float2 p = R * fc;
        p.y += sin(p.x * 0.045 + t * 0.8) * sp * 0.35 + sin(p.x * 0.011 - t * 0.3) * sp * 0.8;
        float d = abs(fract(p.y / sp) - 0.5) * 2.0;
        float th = clamp(l * 1.05, 0.05, 0.95);
        return 1.0 - smoothstep(th - 0.12, th + 0.04, d);
    }
    fragment float4 tw_engrave(VOut in [[stage_in]], texture2d<float> tex [[texture(0)]], constant U &u [[buffer(0)]]) {
        constexpr sampler s(filter::linear, address::clamp_to_edge);
        float2 res = u.res / u.scale;
        float2 fc = float2(in.pos.x, u.res.y - in.pos.y) / u.scale;
        float4 c = tex.sample(s, in.uv);
        float a = c.a;
        float3 col = a > 0.001 ? c.rgb / a : float3(0.0);
        float l = dot(col, float3(0.299, 0.587, 0.114));
        float2 org = float2(0.5, 0.6) * res;
        float d = length(fc - org) / res.y;
        float w = smoothstep(0.25, 0.85, 0.5 + 0.5 * sin(d * 7.0 - u.time * 1.3));
        float m = mix(tw_lines(fc, u.sp, u.time, l), tw_lines(fc, u.sp * 0.45, u.time, l), w);
        float3 ink = mix(float3(l), col, u.sat) * u.boost;
        float3 o2 = ink * m + float3(0.015);
        return float4(o2 * a, a);
    }
    """

    init() {
        let dev = MTLCreateSystemDefaultDevice()
        device = dev
        queue = dev?.makeCommandQueue()
        var state: MTLRenderPipelineState?
        if let dev {
            do {
                let lib = try dev.makeLibrary(source: Self.source, options: nil)
                let d = MTLRenderPipelineDescriptor()
                d.vertexFunction = lib.makeFunction(name: "tw_vertex")
                d.fragmentFunction = lib.makeFunction(name: "tw_engrave")
                let a = d.colorAttachments[0]!
                a.pixelFormat = .bgra8Unorm
                a.isBlendingEnabled = true
                a.sourceRGBBlendFactor = .one
                a.destinationRGBBlendFactor = .oneMinusSourceAlpha
                a.sourceAlphaBlendFactor = .one
                a.destinationAlphaBlendFactor = .oneMinusSourceAlpha
                state = try dev.makeRenderPipelineState(descriptor: d)
            } catch {
                NSLog("Tracewell: engraving shader failed to compile: \(error)")
            }
        }
        pipeline = state
    }

    private var stills: [String: CGImage] = [:]
    private var sources: [ObjectIdentifier: MTLTexture] = [:]
    private var targets: [String: MTLTexture] = [:]
    /// One clock for every engraving on screen, so they all move together.
    static let epoch = Date()

    /// One frame drawn at time 0 and cached (used when Reduce Motion is on).
    func still(_ image: CGImage, size: CGSize, scale: CGFloat, spacing: Float, saturation: Float, boost: Float) -> CGImage? {
        let key = "\(ObjectIdentifier(image as AnyObject).hashValue)|\(Int(size.width * scale))x\(Int(size.height * scale))|\(spacing)|\(saturation)|\(boost)"
        if let hit = stills[key] { return hit }
        let out = frame(image, size: size, scale: scale, spacing: spacing, saturation: saturation, boost: boost, time: 0)
        if stills.count > 64 { stills.removeAll() }
        stills[key] = out
        return out
    }

    /// One frame of the engraving at `time`, drawn offscreen and read back as an image. Rendering to an
    /// image (instead of a live Metal view) keeps engravings under SwiftUI panels and toasts.
    func frame(_ image: CGImage, size: CGSize, scale: CGFloat, spacing: Float, saturation: Float, boost: Float, time: Float) -> CGImage? {
        let w = Int((size.width * scale).rounded()), h = Int((size.height * scale).rounded())
        guard w > 0, h > 0, w * h < 40_000_000, let device, let pipeline, let queue else { return nil }
        let id = ObjectIdentifier(image as AnyObject)
        let tex: MTLTexture
        if let hit = sources[id] { tex = hit } else {
            guard let t = texture(image) else { return nil }
            if sources.count > 32 { sources.removeAll() }
            sources[id] = t; tex = t
        }
        let tkey = "\(w)x\(h)"
        let target: MTLTexture
        if let hit = targets[tkey] { target = hit } else {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .shared
            guard let t = device.makeTexture(descriptor: d) else { return nil }
            if targets.count > 16 { targets.removeAll() }
            targets[tkey] = t; target = t
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        pass.colorAttachments[0].storeAction = .store
        guard let buf = queue.makeCommandBuffer(), let enc = buf.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        var u: [Float] = [Float(w), Float(h), time, saturation, spacing, Float(scale), boost, 0]
        enc.setRenderPipelineState(pipeline)
        enc.setFragmentTexture(tex, index: 0)
        enc.setFragmentBytes(&u, length: MemoryLayout<Float>.size * u.count, index: 0)
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        enc.endEncoding()
        buf.commit()
        buf.waitUntilCompleted()
        var bytes = Data(count: w * h * 4)
        bytes.withUnsafeMutableBytes { target.getBytes($0.baseAddress!, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0) }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        guard let provider = CGDataProvider(data: bytes as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info, provider: provider,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// ImageRenderer can hand back wide-gamut or 16-bit images the texture loader rejects,
    /// so redraw into plain 8-bit premultiplied RGBA and upload that.
    func texture(_ image: CGImage) -> MTLTexture? {
        guard let device else { return nil }
        let w = image.width, h = image.height
        guard w > 0, h > 0,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data else { return nil }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: w, height: h, mipmapped: false)
        d.usage = .shaderRead
        guard let tex = device.makeTexture(descriptor: d) else { return nil }
        tex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: data, bytesPerRow: w * 4)
        return tex
    }
}

/// Shows an image through the engraving shader, always moving (24 fps) unless Reduce Motion is on.
/// Frames are rendered offscreen and shown as images, so the engraving stays under panels and toasts.
struct EngraveView: View {
    let image: CGImage
    var spacing: Float = 5
    var saturation: Float = 0.25
    var boost: Float = 1.3
    @Environment(\.displayScale) private var scale

    var body: some View {
        GeometryReader { g in
            if Motion.reduce {
                if let still = EngraveRenderer.shared.still(image, size: g.size, scale: scale, spacing: spacing,
                                                             saturation: saturation, boost: boost) {
                    Image(decorative: still, scale: scale).resizable().frame(width: g.size.width, height: g.size.height)
                }
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 24)) { t in
                    let time = Float(t.date.timeIntervalSince(EngraveRenderer.epoch))
                    if let f = EngraveRenderer.shared.frame(image, size: g.size, scale: scale, spacing: spacing,
                                                            saturation: saturation, boost: boost, time: time) {
                        Image(decorative: f, scale: scale).resizable().frame(width: g.size.width, height: g.size.height)
                    }
                }
            }
        }
    }
}

@MainActor
enum EngraveCache {
    private static var texts: [String: (CGImage, CGSize)] = [:]

    /// White text that fades towards the bottom right, so the engraving thins out there.
    static func text(_ s: String, size: CGFloat, weight: Font.Weight, tracking: CGFloat) -> (CGImage, CGSize)? {
        let key = "\(s)|\(size)|\(weight)|\(tracking)"
        if let hit = texts[key] { return hit }
        let view = Text(s)
            .font(.system(size: size, weight: weight))
            .tracking(tracking)
            .foregroundStyle(LinearGradient(stops: [.init(color: .white, location: 0),
                                                    .init(color: .white, location: 0.38),
                                                    .init(color: Color(white: 0.42), location: 1)],
                                            startPoint: .topLeading, endPoint: .bottomTrailing))
            .fixedSize()
            .padding(.horizontal, 2)
        let r = ImageRenderer(content: view)
        r.scale = 2
        guard let cg = r.cgImage else { return nil }
        let out = (cg, CGSize(width: CGFloat(cg.width) / 2, height: CGFloat(cg.height) / 2))
        texts[key] = out
        return out
    }
}

/// A word in the display face, engraved. `lit` false shows it as plain grey type (a finished or
/// waiting phase); switching wipes the engraving in from the left (glide 320).
struct EngravedText: View {
    let text: String
    var size: CGFloat = 64
    var weight: Font.Weight = .bold
    var lit = true
    var idle: Color = Noir.text3
    var spacing: Float = 4
    var animating = false
    @State private var wipe: CGFloat = 1

    var body: some View {
        let tracking = -size * 0.035
        ZStack(alignment: .leading) {
            Text(text)
                .font(.system(size: size, weight: weight))
                .tracking(tracking)
                .foregroundStyle(idle)
                .fixedSize()
                .padding(.horizontal, 2)
                .opacity(lit ? 0 : 1)
            if let (cg, sz) = EngraveCache.text(text, size: size, weight: weight, tracking: tracking) {
                EngraveView(image: cg, spacing: spacing, saturation: 0, boost: 1.25)
                    .frame(width: sz.width, height: sz.height)
                    .mask(alignment: .leading) {
                        GeometryReader { g in
                            LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: max(0, wipe - 0.08)),
                                                   .init(color: .clear, location: wipe)],
                                           startPoint: .leading, endPoint: .trailing)
                                .frame(width: g.size.width)
                        }
                    }
                    .opacity(lit ? 1 : 0)
            }
        }
        .fixedSize()
        .onChange(of: lit) { _, on in
            guard on else { return }
            wipe = 0
            withAnimation(Motion.glide(Motion.gentle)) { wipe = 1.08 }
        }
        .accessibilityLabel(text)
    }
}

// MARK: - Wordmark

/// "Tracewell" as real glyph outlines, so it can be traced (stroke trim), engraved and shown with
/// its anchor points like an SVG.
@MainActor
enum WordmarkGeometry {
    /// Path in a unit space: width 1, height = aspect.
    static let unit: (path: CGPath, aspect: CGFloat, anchors: [CGPoint], letters: [CGRect]) = build()

    private static func build() -> (CGPath, CGFloat, [CGPoint], [CGRect]) {
        let font = NSFont.systemFont(ofSize: 400, weight: .heavy) as CTFont
        let attr = NSAttributedString(string: "Tracewell", attributes: [.font: font, .kern: -14])
        let line = CTLineCreateWithAttributedString(attr)
        let path = CGMutablePath()
        var letters: [CGRect] = []
        for run in (CTLineGetGlyphRuns(line) as? [CTRun]) ?? [] {
            let n = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: n)
            var pos = [CGPoint](repeating: .zero, count: n)
            CTRunGetGlyphs(run, CFRange(location: 0, length: n), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: n), &pos)
            let attrs = CTRunGetAttributes(run) as NSDictionary
            let runFont = (attrs[kCTFontAttributeName] as! CTFont?) ?? font
            for i in 0..<n {
                var t = CGAffineTransform(translationX: pos[i].x, y: pos[i].y)
                if let g = CTFontCreatePathForGlyph(runFont, glyphs[i], &t) {
                    path.addPath(g)
                    letters.append(g.boundingBoxOfPath)
                }
            }
        }
        let box = path.boundingBoxOfPath
        // Flip (fonts are y-up) and normalise to width 1.
        let k = 1 / box.width
        var t = CGAffineTransform(a: k, b: 0, c: 0, d: -k, tx: -box.minX * k, ty: box.maxY * k)
        let unit = path.copy(using: &t) ?? path
        var anchors: [CGPoint] = []
        unit.applyWithBlock { el in
            let e = el.pointee
            switch e.type {
            case .moveToPoint, .addLineToPoint: anchors.append(e.points[0])
            case .addQuadCurveToPoint: anchors.append(e.points[1])
            case .addCurveToPoint: anchors.append(e.points[2])
            default: break
            }
        }
        let rects = letters.map { r in
            CGRect(x: (r.minX - box.minX) * k, y: (box.maxY - r.maxY) * k, width: r.width * k, height: r.height * k)
        }
        return (unit, box.height * k, anchors, rects)
    }
}

struct WordmarkShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = WordmarkGeometry.unit
        var t = CGAffineTransform(scaleX: rect.width, y: rect.width).translatedBy(x: rect.minX / rect.width, y: rect.minY / rect.width)
        return Path(w.path.copy(using: &t) ?? w.path)
    }
}

@MainActor
enum WordmarkRaster {
    private static var cache: CGImage?
    /// The filled wordmark with a top-left to bottom fade, for the engraving.
    static var filled: CGImage? {
        if let cache { return cache }
        let w: CGFloat = 1600, h = w * WordmarkGeometry.unit.aspect
        let view = WordmarkShape()
            .fill(LinearGradient(stops: [.init(color: .white, location: 0), .init(color: .white, location: 0.25),
                                         .init(color: Color(white: 0.30), location: 1)],
                                 startPoint: UnitPoint(x: 0.1, y: 0), endPoint: UnitPoint(x: 0.35, y: 1.15)))
            .frame(width: w, height: h)
        let r = ImageRenderer(content: view)
        r.scale = 1
        cache = r.cgImage
        return cache
    }
}

/// The wordmark with its tracer line. Left of the line it's engraved ("the image it painted"),
/// right of it it's an outline with anchor points ("the SVG you keep").
struct Wordmark: View {
    /// 0...1 across the wordmark; nil hides the line and the engraving (setup: outline only).
    var tracer: CGFloat?
    /// Stroke trim of the outline, 0...1 (the splash traces it in).
    var trim: CGFloat = 1
    /// A dashed segment travels the outline while scanning for models.
    var scanning = false
    var showAnchors = true

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = w * WordmarkGeometry.unit.aspect
            let tx = (tracer ?? 0) * w
            ZStack(alignment: .topLeading) {
                if let img = WordmarkRaster.filled, tracer != nil {
                    EngraveView(image: img, spacing: 5, saturation: 0, boost: 1.2)
                        .frame(width: w, height: h)
                        .mask(alignment: .leading) { Rectangle().frame(width: max(0, tx)) }
                }
                WordmarkShape()
                    .trim(from: 0, to: trim)
                    .stroke(Color.white.opacity(0.92), lineWidth: 1.1)
                    .frame(width: w, height: h)
                    .mask(alignment: .trailing) { Rectangle().frame(width: max(0, w - (tracer == nil ? 0 : tx))) }
                if scanning {
                    TimelineView(.animation(paused: Motion.reduce)) { t in
                        let p = CGFloat(t.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.4) / 2.4)
                        WordmarkShape()
                            .trim(from: p, to: min(1, p + 0.06))
                            .stroke(Color.white, style: StrokeStyle(lineWidth: 2.2, lineCap: .round, dash: [3, 4]))
                            .frame(width: w, height: h)
                    }
                }
                if showAnchors, tracer != nil {
                    Canvas { ctx, _ in
                        for a in WordmarkGeometry.unit.anchors where a.x * w > tx + 4 {
                            let r = CGRect(x: a.x * w - 3.5, y: a.y * w - 3.5, width: 7, height: 7)
                            ctx.fill(Path(r), with: .color(.black))
                            ctx.stroke(Path(r), with: .color(.white.opacity(0.9)), lineWidth: 1)
                        }
                    }
                    .frame(width: w, height: h)
                    .allowsHitTesting(false)
                }
            }
            .frame(width: w, height: h)
        }
        .aspectRatio(1 / WordmarkGeometry.unit.aspect, contentMode: .fit)
    }
}

/// The tracer line: a full-height hairline with a round handle.
struct TracerLine: View {
    var handleY: CGFloat
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .top) {
                Rectangle().fill(Color.white.opacity(0.55)).frame(width: 1)
                Circle().fill(Color(hex: 0x2A2A2D))
                    .overlay(Image(systemName: "chevron.left.chevron.right").font(.system(size: 8, weight: .bold)).foregroundStyle(Noir.text1))
                    .frame(width: 26, height: 26)
                    .offset(y: handleY - 13)
            }
            .frame(width: 26, height: g.size.height)
        }
        .frame(width: 26)
        .allowsHitTesting(false)
    }
}
