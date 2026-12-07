import CoreImage
import IOSurface
import MetalKit
import os
import SwiftUI

final class SurfaceMailbox: Sendable {
    struct Frame: @unchecked Sendable {
        let surface: IOSurfaceRef

        var size: CGSize {
            CGSize(width: IOSurfaceGetWidth(surface), height: IOSurfaceGetHeight(surface))
        }
    }

    private struct State {
        var size: CGSize?
        var latest: Frame?
        var frameReady: (@Sendable () -> Void)?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func offer(_ surface: IOSurfaceRef) -> CGSize? {
        let frame = Frame(surface: surface)
        let (newSize, notify) = state.withLock { state -> (CGSize?, (@Sendable () -> Void)?) in
            let notify = state.latest == nil ? state.frameReady : nil
            state.latest = frame
            let size = frame.size
            guard size != state.size else { return (nil, notify) }
            state.size = size
            return (size, notify)
        }
        notify?()
        return newSize
    }

    func onFrame(_ handler: (@Sendable () -> Void)?) {
        let hasFrame = state.withLock { state in
            state.frameReady = handler
            return state.latest != nil
        }
        if hasFrame { handler?() }
    }

    func take() -> Frame? {
        state.withLock { state in
            let frame = state.latest
            state.latest = nil
            return frame
        }
    }
}

struct SurfaceCanvas: NSViewRepresentable {
    let mailbox: SurfaceMailbox
    var probe: PreviewFrameProbe?

    func makeNSView(context: Context) -> MetalSurfaceView {
        MetalSurfaceView(mailbox: mailbox, probe: probe)
    }

    func updateNSView(_ view: MetalSurfaceView, context: Context) {
        view.setMailbox(mailbox)
    }

    static func dismantleNSView(_ view: MetalSurfaceView, coordinator: ()) {
        view.stopDrawing()
    }
}

final class MetalSurfaceView: MTKView, MTKViewDelegate {
    private var mailbox: SurfaceMailbox
    private let probe: PreviewFrameProbe?
    private let queue: (any MTLCommandQueue)?
    private let imageContext: CIContext?
    private let colorSpace = CGColorSpace(name: CGColorSpace.displayP3)!
    private var previousFrame: SurfaceMailbox.Frame?
    private var previousSize = CGSize.zero

    init(mailbox: SurfaceMailbox, probe: PreviewFrameProbe?) {
        self.mailbox = mailbox
        self.probe = probe
        let metal = MTLCreateSystemDefaultDevice()
        queue = metal?.makeCommandQueue()
        imageContext = metal.map { CIContext(mtlDevice: $0, options: [.cacheIntermediates: false]) }
        super.init(frame: .zero, device: metal)
        framebufferOnly = false
        colorPixelFormat = .bgra8Unorm
        colorspace = colorSpace
        isPaused = true
        enableSetNeedsDisplay = false
        delegate = self
        watchFrames()
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError()
    }

    func setMailbox(_ mailbox: SurfaceMailbox) {
        guard self.mailbox !== mailbox else { return }
        stopDrawing()
        self.mailbox = mailbox
        watchFrames()
    }

    func stopDrawing() {
        mailbox.onFrame(nil)
    }

    private func watchFrames() {
        mailbox.onFrame { [weak self] in
            DispatchQueue.main.async { self?.draw() }
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        DispatchQueue.main.async { [weak self] in self?.draw() }
    }

    func draw(in view: MTKView) {
        let frame = mailbox.take()
        guard frame != nil || drawableSize != previousSize else { return }
        if let frame { previousFrame = frame }
        guard let previousFrame, let drawable = currentDrawable, let buffer = queue?.makeCommandBuffer() else { return }

        let image = CIImage(ioSurface: previousFrame.surface, options: [.colorSpace: colorSpace])
        let width = CGFloat(drawable.texture.width)
        let height = CGFloat(drawable.texture.height)
        let transform = CGAffineTransform(scaleX: width / image.extent.width, y: height / image.extent.height)
        imageContext?.render(
            image.transformed(by: transform), to: drawable.texture,
            commandBuffer: buffer, bounds: CGRect(x: 0, y: 0, width: width, height: height),
            colorSpace: colorSpace
        )
        buffer.present(drawable)
        buffer.commit()
        if frame != nil { probe?.submit() }
        previousSize = drawableSize
    }
}

@MainActor
final class AndroidImageSurface {
    private weak var layer: CALayer?
    private var latest: CGImage?
    private var dimensions: CGSize?
    private let probe: PreviewFrameProbe?

    init(probe: PreviewFrameProbe? = nil) {
        self.probe = probe
    }

    func attach(_ layer: CALayer?) {
        guard self.layer !== layer || (layer?.contents as AnyObject?) !== latest else { return }
        self.layer = layer
        layer?.contents = latest
    }

    func draw(_ image: CGImage) -> CGSize? {
        latest = image
        if let layer {
            layer.contents = image
            probe?.submit()
        }
        let size = CGSize(width: image.width, height: image.height)
        guard size != dimensions else { return nil }
        dimensions = size
        return size
    }
}

struct AndroidCanvas: NSViewRepresentable {
    let source: AndroidImageSurface

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.contentsGravity = .resize
        view.layer?.actions = ["contents": NSNull()]
        source.attach(view.layer)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        source.attach(view.layer)
    }
}
