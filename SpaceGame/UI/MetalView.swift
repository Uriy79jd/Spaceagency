import SwiftUI
import MetalKit
import UIKit
import QuartzCore

/// MTKView with the editor's touch camera: one-finger orbit, two-finger pan, pinch zoom, tap to select.
final class GameMTKView: MTKView, UIGestureRecognizerDelegate {
    weak var engine: GameEngine?
    private var lastPan = CGPoint.zero
    private var lastOrbit = CGPoint.zero
    private var lastPinch: CGFloat = 1
    private var movingPart = false          // BUILDER: this one-finger pan grabbed a part (moves it instead of orbiting)
    private var steering = false            // FLIGHT: this one-finger pan grabbed a steering ring / knob (steers instead of orbiting)

    private var observers: [NSObjectProtocol] = []

    /// Stop rendering entirely while the app is in the background / inactive (no GPU work, no heat).
    func installLifecycleObservers() {
        let nc = NotificationCenter.default
        let pause: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.isPaused = true }
        }
        let resume: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated {
                // start a fresh fixed-step clock: no catch-up of the time spent inactive (FixedStepClock)
                self?.engine?.resetFrameClock()
                self?.isPaused = false
            }
        }
        observers.append(nc.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main, using: pause))
        observers.append(nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main, using: pause))
        observers.append(nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main, using: resume))
    }

    func installGestures() {
        isMultipleTouchEnabled = true
        let orbit = UIPanGestureRecognizer(target: self, action: #selector(onOrbit(_:)))
        orbit.maximumNumberOfTouches = 1
        let pan = UIPanGestureRecognizer(target: self, action: #selector(onPan(_:)))
        pan.minimumNumberOfTouches = 2
        pan.maximumNumberOfTouches = 2
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(onPinch(_:)))
        let tap = UITapGestureRecognizer(target: self, action: #selector(onTap(_:)))
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(onDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        tap.require(toFail: doubleTap)
        for g in [orbit, pan, pinch, tap, doubleTap] as [UIGestureRecognizer] {
            g.delegate = self
            addGestureRecognizer(g)
        }
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        let twoFinger = { (x: UIGestureRecognizer) -> Bool in
            x is UIPinchGestureRecognizer || ((x as? UIPanGestureRecognizer)?.minimumNumberOfTouches ?? 0) == 2
        }
        return twoFinger(g) && twoFinger(other)
    }

    @objc private func onOrbit(_ g: UIPanGestureRecognizer) {
        guard let engine = engine else { return }
        engine.noteInteraction()
        let t = g.translation(in: self)
        let loc = g.location(in: self)
        if g.state == .began {
            lastOrbit = .zero
            movingPart = false
            steering = false
            // where the finger first touched (the pan begins after a little slop)
            let start = CGPoint(x: loc.x - t.x, y: loc.y - t.y)
            if engine.builderMode {
                movingPart = engine.builderPanBegan(at: start)
            } else if engine.ringsShown {
                steering = engine.ringPanBegan(at: start)
            }
        }
        if steering {
            switch g.state {
            case .ended, .cancelled, .failed:
                engine.ringPanMoved(to: loc)
                engine.ringPanEnded()
                steering = false
            default:
                engine.ringPanMoved(to: loc)
            }
            return
        }
        if movingPart {
            let overTray = engine.builderTrayFrame.contains(loc)
            switch g.state {
            case .ended, .cancelled, .failed:
                engine.builderPanEnded(overTray: overTray)
                movingPart = false
            default:
                engine.builderPanMoved(to: loc, overTray: overTray)
            }
            return
        }
        let k: Double = GameSettings.cameraSensitivity
        engine.camera.orbit(dx: Double(t.x - lastOrbit.x) * k, dy: Double(t.y - lastOrbit.y) * k)
        lastOrbit = t
    }

    @objc private func onPan(_ g: UIPanGestureRecognizer) {
        engine?.noteInteraction()
        let t = g.translation(in: self)
        if g.state == .began { lastPan = .zero }
        let k: Double = GameSettings.cameraSensitivity
        let dx: Double = Double(t.x - lastPan.x) * k
        let dy: Double = Double(t.y - lastPan.y) * k
        if engine?.builderMode == true {
            engine?.builderPan(dx: dx, dy: dy, viewHeight: Double(bounds.height))   // pivot up / down the craft
        } else {
            engine?.camera.pan(dx: dx, dy: dy, viewHeight: Double(bounds.height))
        }
        lastPan = t
    }

    @objc private func onPinch(_ g: UIPinchGestureRecognizer) {
        engine?.noteInteraction()
        if g.state == .began { lastPinch = 1 }
        engine?.camera.zoom(scale: Double(g.scale / lastPinch))
        lastPinch = g.scale
    }

    @objc private func onDoubleTap(_ g: UITapGestureRecognizer) {
        engine?.noteInteraction()
        if let e = engine, e.builderMode {
            e.builderDoubleTap(at: g.location(in: self))           // part = focus on it, empty = frame craft
        } else {
            engine?.resetCamera()
        }
    }

    @objc private func onTap(_ g: UITapGestureRecognizer) {
        engine?.noteInteraction()
        // feedback comes from the engine (UIFeedback .select / .back) only when a part is picked or dropped
        engine?.tap(at: g.location(in: self))
    }
}

struct MetalView: UIViewRepresentable {
    let engine: GameEngine

    final class Coordinator {
        var renderer: Renderer?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> GameMTKView {
        let v = GameMTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        // drawable at the native scale (a reduced drawable reads as soft/grainy); the 3-D scene renders at the
        // quality tier's px-per-point density and is upscaled in the composite, so this costs only the final pass
        v.contentScaleFactor = UIScreen.main.nativeScale
        v.engine = engine
        v.installGestures()
        v.installLifecycleObservers()
        GameSettings.displayPotentialHeadroom = Double(UIScreen.main.potentialEDRHeadroom)
        do {
            let r = try Renderer(view: v, engine: engine)
            // EDR (Renderer+HDR): the screen's headroom, read once per frame on the main thread (draw(in:))
            r.displayHeadroom = { [weak v] in
                let screen: UIScreen = v?.window?.windowScene?.screen ?? UIScreen.main
                return (Float(screen.potentialEDRHeadroom), Float(screen.currentEDRHeadroom))
            }
            // EDR on: rgba16Float drawable (set by the renderer) in extended-linear Display P3, 1.0 = SDR white;
            // off: the default SDR layer (bgra8Unorm, no colour space = sRGB as before)
            r.applyDisplayMode = { [weak v] edr in
                guard let layer = v?.layer as? CAMetalLayer else { return }
                layer.wantsExtendedDynamicRangeContent = edr
                layer.colorspace = edr ? CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3) : nil
            }
            context.coordinator.renderer = r
            v.delegate = r
        } catch {
            // required GPU core unavailable: no crash, no draw loop; the UI shows RenderErrorCard
            v.isPaused = true
            v.enableSetNeedsDisplay = true
            engine.reportRendererFailure(String(describing: error))
        }
        return v
    }

    func updateUIView(_ uiView: GameMTKView, context: Context) {}
}
