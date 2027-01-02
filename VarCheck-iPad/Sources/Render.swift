import UIKit
import CoreVideo
import Metal
import QuartzCore
import SwiftUI
import VideoToolbox

private let shaderSource = """
#include <metal_stdlib>
using namespace metal;
struct U { float2 scale; float2 offset; };
struct V { float4 pos [[position]]; float2 uv; };
vertex V vs(uint i [[vertex_id]], constant U &u [[buffer(0)]]) {
    float2 c = float2(i & 1, i >> 1);
    V o;
    o.pos = float4((c * 2 - 1) * u.scale + u.offset, 0, 1);
    o.uv = float2(c.x, 1 - c.y);
    return o;
}
constexpr sampler smp(filter::linear, address::clamp_to_edge);
// Rec.709, dải 16–235 (bộ giải mã luôn trả về dạng này)
fragment float4 nv12(V in [[stage_in]], texture2d<float> y [[texture(0)]], texture2d<float> c [[texture(1)]]) {
    float l = (y.sample(smp, in.uv).r - 16.0 / 255.0) * (255.0 / 219.0);
    float2 k = (c.sample(smp, in.uv).rg - 128.0 / 255.0) * (255.0 / 224.0);
    return float4(saturate(float3(l + 1.5748 * k.y, l - 0.1873 * k.x - 0.4681 * k.y, l + 1.8556 * k.x)), 1);
}
fragment float4 rgba(V in [[stage_in]], texture2d<float> t [[texture(0)]]) { return t.sample(smp, in.uv); }
"""

/// Vẽ 1 hình camera (hoặc hình PROGRAM) vào khung đích, kèm bảng điểm.
final class Renderer {
    /// Phóng to + dời hình (đơn vị: nửa khung).
    struct Zoom: Equatable {
        var scale: CGFloat = 1
        var x: CGFloat = 0
        var y: CGFloat = 0
    }
    struct Overlay {
        let texture: MTLTexture
        /// Vị trí trong khung, đơn vị 0…1, gốc trên trái.
        let rect: CGRect
    }

    static let device = MTLCreateSystemDefaultDevice()
    private static let library: MTLLibrary? = {
        do { return try device?.makeLibrary(source: shaderSource, options: nil) } catch {
            Log.write("vẽ", "\(error)")
            return nil
        }
    }()
    let device: MTLDevice
    let queue: MTLCommandQueue
    private let nv12: MTLRenderPipelineState
    private let rgba: MTLRenderPipelineState
    private var cache: CVMetalTextureCache
    private var draws = 0

    init?() {
        guard let d = Renderer.device, let lib = Renderer.library, let q = d.makeCommandQueue() else { return nil }
        do {
            func pipe(_ f: String, blend: Bool) throws -> MTLRenderPipelineState {
                let p = MTLRenderPipelineDescriptor()
                p.vertexFunction = lib.makeFunction(name: "vs")
                p.fragmentFunction = lib.makeFunction(name: f)
                let a = p.colorAttachments[0]!
                a.pixelFormat = .bgra8Unorm
                if blend {
                    a.isBlendingEnabled = true
                    a.sourceRGBBlendFactor = .one // ảnh bảng điểm đã nhân sẵn độ trong
                    a.destinationRGBBlendFactor = .oneMinusSourceAlpha
                    a.sourceAlphaBlendFactor = .one
                    a.destinationAlphaBlendFactor = .oneMinusSourceAlpha
                }
                return try d.makeRenderPipelineState(descriptor: p)
            }
            nv12 = try pipe("nv12", blend: false)
            rgba = try pipe("rgba", blend: true)
        } catch {
            Log.write("vẽ", "\(error)")
            return nil
        }
        var c: CVMetalTextureCache?
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, d, nil, &c)
        guard let c else { return nil }
        cache = c
        device = d
        queue = q
    }

    private func plane(_ pb: CVPixelBuffer, _ i: Int, _ f: MTLPixelFormat) -> CVMetalTexture? {
        let planar = CVPixelBufferIsPlanar(pb)
        let w = planar ? CVPixelBufferGetWidthOfPlane(pb, i) : CVPixelBufferGetWidth(pb)
        let h = planar ? CVPixelBufferGetHeightOfPlane(pb, i) : CVPixelBufferGetHeight(pb)
        var t: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, cache, pb, nil, f, w, h, i, &t)
        return t
    }

    /// Khung đích là CVPixelBuffer BGRA (để nén live).
    func target(_ pb: CVPixelBuffer) -> CVMetalTexture? { plane(pb, 0, .bgra8Unorm) }

    func draw(_ pb: CVPixelBuffer?, to dst: MTLTexture, zoom: Zoom = Zoom(), overlays: [Overlay] = [], _ cmd: MTLCommandBuffer) {
        draws += 1
        if draws % 120 == 0 { CVMetalTextureCacheFlush(cache, 0) }
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = dst
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        rp.colorAttachments[0].storeAction = .store
        guard let e = cmd.makeRenderCommandEncoder(descriptor: rp) else { return }
        var keep = [CVMetalTexture]()
        if let pb {
            let sa = CGFloat(CVPixelBufferGetWidth(pb)) / CGFloat(max(1, CVPixelBufferGetHeight(pb)))
            let da = CGFloat(dst.width) / CGFloat(max(1, dst.height))
            let fit = sa > da ? CGSize(width: 1, height: da / sa) : CGSize(width: sa / da, height: 1)
            let u: [Float] = [Float(fit.width * zoom.scale), Float(fit.height * zoom.scale), Float(zoom.x), Float(zoom.y)]
            if CVPixelBufferIsPlanar(pb) {
                if let y = plane(pb, 0, .r8Unorm), let c = plane(pb, 1, .rg8Unorm) {
                    keep = [y, c]
                    e.setRenderPipelineState(nv12)
                    e.setFragmentTexture(CVMetalTextureGetTexture(y), index: 0)
                    e.setFragmentTexture(CVMetalTextureGetTexture(c), index: 1)
                }
            } else if let t = plane(pb, 0, .bgra8Unorm) {
                keep = [t]
                e.setRenderPipelineState(rgba)
                e.setFragmentTexture(CVMetalTextureGetTexture(t), index: 0)
            }
            if !keep.isEmpty {
                e.setVertexBytes(u, length: 16, index: 0)
                e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
        }
        for o in overlays {
            let r = o.rect
            let u: [Float] = [Float(r.width), Float(r.height), Float(r.midX * 2 - 1), Float(1 - r.midY * 2)]
            e.setRenderPipelineState(rgba)
            e.setFragmentTexture(o.texture, index: 0)
            e.setVertexBytes(u, length: 16, index: 0)
            e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        e.endEncoding()
        // Giữ ảnh nguồn sống tới khi GPU vẽ xong
        cmd.addCompletedHandler { _ in withExtendedLifetime((keep, pb)) {} }
    }

    func texture(_ img: CGImage) -> MTLTexture? {
        let w = img.width, h = img.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let ok: Bool = px.withUnsafeMutableBytes { p in
            guard let c = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info) else { return false }
            c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        guard ok, let t = device.makeTexture(descriptor: d) else { return nil }
        t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: px, bytesPerRow: w * 4)
        return t
    }
}

/// Phần vẽ của 1 ô hình, gọi được từ mọi luồng. Vẽ trên luồng riêng và chỉ giữ khung mới nhất,
/// nên màn hình có kẹt cũng không kéo live theo.
final class FrameSink: @unchecked Sendable {
    let layer = CAMetalLayer()
    private let renderer = Renderer() // bộ nhớ ảnh Metal không dùng chung giữa các luồng được
    private let q = DispatchQueue(label: "view", qos: .userInteractive)
    private struct State {
        var next: CVPixelBuffer?
        var size = CGSize(width: 2, height: 2)
        var zoom = Renderer.Zoom()
        var visible = false
        var busy = false
        var dirty = false
    }
    private let state = Locked(State())

    init() {
        layer.device = Renderer.device
        layer.pixelFormat = .bgra8Unorm
        layer.framebufferOnly = true
        layer.allowsNextDrawableTimeout = true
        layer.maximumDrawableCount = 3
        layer.isOpaque = true
    }

    func show(_ pb: CVPixelBuffer?) {
        state.with { $0.next = pb; $0.dirty = true }
        kick()
    }
    func set(visible v: Bool) {
        state.with { $0.visible = v; $0.dirty = true }
        kick()
    }
    func set(size: CGSize) {
        state.with { $0.size = size; $0.dirty = true }
        kick()
    }
    /// Ảnh nhỏ của khung đang hiện (danh sách góc trong VAR).
    func snapshot() -> CGImage? {
        guard let pb = state.with({ $0.next }) else { return nil }
        var img: CGImage?
        VTCreateCGImageFromCVPixelBuffer(pb, options: nil, imageOut: &img)
        return img
    }
    var scale: CGFloat { state.with { $0.zoom.scale } }
    var zoomState: Renderer.Zoom { state.with { $0.zoom } }
    /// Điểm trên ô hình (−1…1, gốc giữa, y hướng lên) → điểm trên hình gốc (0…1, gốc trên trái); ngoài hình thì nil.
    func imagePoint(_ p: CGPoint) -> CGPoint? {
        let s = state.value
        guard let pb = s.next else { return nil }
        let sa = CGFloat(CVPixelBufferGetWidth(pb)) / CGFloat(max(1, CVPixelBufferGetHeight(pb)))
        let da = s.size.width / max(1, s.size.height)
        let fit = sa > da ? CGSize(width: 1, height: da / sa) : CGSize(width: sa / da, height: 1)
        let u = ((p.x - s.zoom.x) / (fit.width * s.zoom.scale) + 1) / 2
        let v = 1 - ((p.y - s.zoom.y) / (fit.height * s.zoom.scale) + 1) / 2
        return (0...1).contains(u) && (0...1).contains(v) ? CGPoint(x: u, y: v) : nil
    }
    /// Ngược với [imagePoint]: điểm trên hình gốc (0…1) → điểm trên ô (−1…1, gốc giữa, y hướng lên).
    func viewPoint(_ u: CGPoint) -> CGPoint {
        let s = state.value
        let sa: CGFloat = s.next.map { CGFloat(CVPixelBufferGetWidth($0)) / CGFloat(max(1, CVPixelBufferGetHeight($0))) } ?? 16.0 / 9
        let da = s.size.width / max(1, s.size.height)
        let fit = sa > da ? CGSize(width: 1, height: da / sa) : CGSize(width: sa / da, height: 1)
        return CGPoint(x: (2 * u.x - 1) * fit.width * s.zoom.scale + s.zoom.x,
                       y: (1 - 2 * u.y) * fit.height * s.zoom.scale + s.zoom.y)
    }
    func zoom(_ f: (inout Renderer.Zoom) -> Void) {
        state.with { s in
            var z = s.zoom
            f(&z)
            z.scale = min(12, max(1, z.scale))
            let m = z.scale - 1
            z.x = min(m, max(-m, z.x))
            z.y = min(m, max(-m, z.y))
            s.zoom = z
            s.dirty = true
        }
        kick()
    }

    private func kick() {
        let go = state.with { s -> Bool in
            guard !s.busy, s.dirty, s.visible else { return false }
            s.busy = true
            return true
        }
        if go { q.async { self.render() } }
    }

    private func render() {
        while true {
            let s = state.with { s -> State? in
                guard s.dirty, s.visible else { s.busy = false; return nil }
                s.dirty = false
                return s
            }
            guard let s else { return }
            autoreleasepool {
                if layer.drawableSize != s.size { layer.drawableSize = s.size }
                guard let r = renderer, let d = layer.nextDrawable(), let cmd = r.queue.makeCommandBuffer() else { return }
                r.draw(s.next, to: d.texture, zoom: s.zoom, cmd)
                cmd.present(d)
                cmd.commit()
            }
        }
    }
}

/// Ô hình trên màn (cảm ứng): chạm = chọn, giữ = khoá nét, chụm 2 ngón = phóng to, kéo = dời hình, chạm đúp = về 1×.
final class VideoView: UIView {
    let sink = FrameSink()
    var zoomable = false
    var onClick: (() -> Void)?
    /// Chạm (false) hoặc giữ nửa giây (true) ở 1 điểm của hình gốc, 0…1.
    var onTap: ((CGPoint, Bool) -> Void)?
    /// Mức phóng vừa đổi.
    var onZoom: ((CGFloat) -> Void)?

    /// Camera vạch: vạch đã căn (2 điểm 0…1 trên hình gốc) vẽ đè lên hình, theo cả phóng to / dời hình.
    var lineMarks: [CGPoint]? { didSet { drawMarks() } }
    /// Điểm bóng chạm đất (0…1), bán kính (theo bề ngang hình) và màu — chỉ hiện đúng lúc nảy.
    var bounceDot: (p: CGPoint, r: CGFloat, color: UIColor)? { didSet { drawMarks() } }
    private let lineLayer = CAShapeLayer()
    private let dotLayer = CAShapeLayer()

    /// Điểm trên hình gốc (0…1) → điểm trên ô (UIKit).
    private func screen(_ u: CGPoint) -> CGPoint {
        let v = sink.viewPoint(u)
        return CGPoint(x: (v.x + 1) / 2 * bounds.width, y: (1 - v.y) / 2 * bounds.height)
    }

    private func drawMarks() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        lineLayer.frame = bounds
        dotLayer.frame = bounds
        if let l = lineMarks, l.count == 2, hypot(l[1].x - l[0].x, l[1].y - l[0].y) > 0.001 {
            // Kéo dài vạch ra hết khung hình
            let a = l[0], d = CGPoint(x: l[1].x - l[0].x, y: l[1].y - l[0].y)
            var ts = [CGFloat]()
            if abs(d.x) > 1e-6 { ts += [(0 - a.x) / d.x, (1 - a.x) / d.x] }
            if abs(d.y) > 1e-6 { ts += [(0 - a.y) / d.y, (1 - a.y) / d.y] }
            let pts = ts.map { CGPoint(x: a.x + d.x * $0, y: a.y + d.y * $0) }.filter { $0.x >= -0.001 && $0.x <= 1.001 && $0.y >= -0.001 && $0.y <= 1.001 }
            let p = UIBezierPath()
            if let lo = pts.min(by: { ($0.x - a.x) * d.x + ($0.y - a.y) * d.y < ($1.x - a.x) * d.x + ($1.y - a.y) * d.y }),
               let hi = pts.max(by: { ($0.x - a.x) * d.x + ($0.y - a.y) * d.y < ($1.x - a.x) * d.x + ($1.y - a.y) * d.y }) {
                p.move(to: screen(lo)); p.addLine(to: screen(hi))
            }
            lineLayer.path = p.cgPath
        } else {
            lineLayer.path = nil
        }
        if let b = bounceDot {
            let c = screen(b.p)
            let r = max(6, b.r * bounds.width * sink.scale * 1.6)
            dotLayer.path = UIBezierPath(ovalIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)).cgPath
            dotLayer.strokeColor = b.color.cgColor
        } else {
            dotLayer.path = nil
        }
        CATransaction.commit()
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true
        layer.addSublayer(sink.layer)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        let dbl = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        dbl.numberOfTapsRequired = 2
        tap.require(toFail: dbl)
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(held(_:)))
        hold.minimumPressDuration = 0.5
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        pan.maximumNumberOfTouches = 1
        for g in [tap, dbl, hold, pinch, pan] as [UIGestureRecognizer] { addGestureRecognizer(g) }
        lineLayer.strokeColor = UIColor(red: 0.2, green: 0.9, blue: 1, alpha: 0.85).cgColor
        lineLayer.fillColor = nil
        lineLayer.lineWidth = 1.5
        lineLayer.lineDashPattern = [10, 6]
        dotLayer.fillColor = nil
        dotLayer.lineWidth = 3
        layer.addSublayer(lineLayer)
        layer.addSublayer(dotLayer)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sink.layer.frame = bounds
        CATransaction.commit()
        resized()
        drawMarks()
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        resized()
        sink.set(visible: window != nil)
    }
    private func resized() {
        let k = window?.screen.scale ?? UIScreen.main.scale
        sink.layer.contentsScale = k
        sink.set(size: CGSize(width: max(2, (bounds.width * k).rounded()), height: max(2, (bounds.height * k).rounded())))
    }

    // MARK: Phóng to

    func resetZoom() {
        sink.zoom { $0 = Renderer.Zoom() }
        onZoom?(1)
        drawMarks()
    }
    /// Phóng quanh giữa hình (nút − / +).
    func zoom(by k: CGFloat) { zoom(by: k, cx: 0, cy: 0) }

    private func zoom(by k: CGFloat, cx: CGFloat, cy: CGFloat) {
        sink.zoom { z in
            let n = min(12, max(1, z.scale * k))
            let r = n / z.scale
            z.x = cx - (cx - z.x) * r // điểm dưới ngón tay đứng yên
            z.y = cy - (cy - z.y) * r
            z.scale = n
        }
        onZoom?(sink.scale)
        drawMarks()
    }
    /// Điểm trên ô (UIKit, gốc trên trái) → −1…1, gốc giữa, y hướng lên.
    private func norm(_ p: CGPoint) -> CGPoint {
        CGPoint(x: p.x / max(1, bounds.width) * 2 - 1, y: 1 - p.y / max(1, bounds.height) * 2)
    }

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        onClick?()
        if let i = sink.imagePoint(norm(g.location(in: self))) { onTap?(i, false) }
    }
    /// Chạm đúp (như Tab): đang phóng thì về vừa màn, chưa phóng thì phóng 3× tại chỗ chạm.
    @objc private func doubleTapped(_ g: UITapGestureRecognizer) {
        guard zoomable else { tapped(g); return }
        if sink.scale > 1.001 { resetZoom() } else {
            let c = norm(g.location(in: self))
            zoom(by: 3, cx: c.x, cy: c.y)
        }
    }
    @objc private func held(_ g: UILongPressGestureRecognizer) {
        guard g.state == .began, let i = sink.imagePoint(norm(g.location(in: self))) else { return }
        onTap?(i, true)
    }
    @objc private func pinched(_ g: UIPinchGestureRecognizer) {
        guard zoomable else { return }
        let c = norm(g.location(in: self))
        zoom(by: g.scale, cx: c.x, cy: c.y)
        g.scale = 1
    }
    @objc private func panned(_ g: UIPanGestureRecognizer) {
        guard zoomable, sink.scale > 1.001 else { return }
        let d = g.translation(in: self)
        g.setTranslation(.zero, in: self)
        let dx = d.x / max(1, bounds.width) * 2
        let dy = d.y / max(1, bounds.height) * 2
        sink.zoom { $0.x += dx; $0.y -= dy }
        drawMarks()
        if g.state == .ended { onZoom?(sink.scale) }
    }

    /// Chỉ nhận cử chỉ kéo khi đang phóng to (để cuộn hàng camera vẫn được).
    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        if g is UIPanGestureRecognizer { return zoomable && sink.scale > 1.001 }
        return super.gestureRecognizerShouldBegin(g)
    }
}

/// Gắn [VideoView] có sẵn vào SwiftUI. Bọc trong 1 khung riêng để đổi bố cục không làm mất hình.
struct VideoPane: UIViewRepresentable {
    let view: VideoView
    func makeUIView(context: Context) -> UIView {
        let box = UIView()
        box.backgroundColor = .black
        hold(box)
        return box
    }
    func updateUIView(_ box: UIView, context: Context) { if view.superview !== box { hold(box) } }
    private func hold(_ box: UIView) {
        view.removeFromSuperview()
        view.frame = box.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        box.addSubview(view)
    }
}
