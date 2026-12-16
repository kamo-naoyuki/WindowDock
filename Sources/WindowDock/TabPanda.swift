import AppKit
import QuartzCore
import WindowDockCore

private final class PandaOverlay: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The space above the panda may extend past the menu bar. Don't move its starting point down to fit.
private final class PandaJumpPanel: NSPanel {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// A decorative layer so the tabs keep all hover, click and drag handling.
@MainActor
final class TabPanda {
    static let size = CGSize(width: 40, height: 26)
    private static var drawings: [TabPandaWalk.Pose: CGImage] = [:]
    private static let breath = (0 ..< 32).map { TabPandaWalk.Pose.sleeping(phase: CGFloat($0) / 32) }
    private static let doubleTake: [TabPandaWalk.Pose] = [
        .startled(lift: -1.5, gaze: 0), .startled(lift: 4.5, gaze: 0), .startled(lift: 3, gaze: 0),
        .startled(lift: 3, gaze: -0.5), .startled(lift: 3, gaze: -1), .startled(lift: 3, gaze: 0),
        .startled(lift: 3, gaze: 1), .startled(lift: 3, gaze: 0), .startled(lift: 1.5, gaze: 0), .asleep,
    ]
    let layer = CALayer()
    private let overlay = PandaOverlay()
    private weak var lastTab: NSView?
    private var lastIndex: Int?
    private(set) var jumpPanel: NSPanel?

    init() {
        overlay.wantsLayer = true
        overlay.setAccessibilityElement(false)
        layer.anchorPoint = CGPoint(x: 0.5, y: 0)
        layer.contents = Self.drawing(.asleep)
        layer.contentsScale = 2
    }

    func hide() {
        layer.removeFromSuperlayer()
        layer.removeAllAnimations()
        overlay.removeFromSuperview()
    }

    func place(at frame: CGRect, on tab: NSView, index: Int, in strip: NSView) {
        guard !frame.isEmpty else { return hide() }
        overlay.frame = strip.bounds
        if strip.subviews.last !== overlay { strip.addSubview(overlay, positioned: .above, relativeTo: nil) }
        guard let parent = overlay.layer else { return }
        let target = CGPoint(x: frame.midX, y: frame.minY)
        let moved = lastTab !== tab || lastIndex != index
        lastTab = tab
        lastIndex = index
        guard layer.superlayer !== parent || layer.position != target || layer.bounds.size != frame.size else { return }

        let start = layer.presentation()?.position ?? layer.position
        let continuing = start != layer.position && layer.animation(forKey: "walk") != nil
        let animate = layer.superlayer === parent && (moved || continuing) && strip.window?.isVisible == true
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if layer.superlayer !== parent { parent.addSublayer(layer) }
        layer.bounds.size = frame.size
        layer.position = target
        layer.removeAllAnimations()
        var delay: TimeInterval = 0
        defer { rest(after: delay) }
        guard animate, start != target else { return }

        // Let Core Animation keep walking even while the main thread is bringing a window forward.
        let walk = TabPandaWalk(from: start, to: target, continuing: continuing)
        let positions = CAKeyframeAnimation(keyPath: "position")
        positions.values = walk.frames.map { NSValue(point: $0.position) }
        positions.duration = walk.duration
        guard let poses = Self.animation(walk.frames.map(\.pose), duration: walk.duration) else { return }
        let animation = CAAnimationGroup()
        animation.animations = [positions, poses]
        animation.duration = walk.duration
        layer.add(animation, forKey: "walk")
        delay = walk.duration
    }

    func cancelJump() {
        jumpPanel?.close()
        jumpPanel = nil
    }

    /// The toolbar panel is about to order out. Only the panda lingers, in a click-through panel.
    func jump(from strip: NSView) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, layer.superlayer != nil,
              let window = strip.window, window.isVisible else { return }
        let current = layer.presentation() ?? layer
        guard strip.visibleRect.intersects(current.frame),
              let surprise = Self.animation([.startled(lift: 0, gaze: 0), .startled(lift: 4, gaze: 0),
                                             .rising(0.7), .jumping], duration: 0.22)
        else { return }
        cancelJump()
        let origin = window.convertToScreen(strip.convert(current.frame, to: nil))
        let frame = NSRect(x: origin.minX, y: origin.minY, width: origin.width, height: origin.height + 40)
        let panel = PandaJumpPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                   backing: .buffered, defer: false)
        panel.level = window.level
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isExcludedFromWindowsMenu = true
        panel.collectionBehavior = [.transient, .ignoresCycle]
        panel.animationBehavior = .none
        let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        panel.contentView = view
        let sprite = CALayer()
        sprite.frame = NSRect(origin: .zero, size: origin.size)
        sprite.contents = current.contents
        sprite.contentsScale = layer.contentsScale
        view.layer?.addSublayer(sprite)
        jumpPanel = panel
        panel.orderFrontRegardless()

        surprise.beginTime = 0.24
        surprise.fillMode = .forwards
        let hop = CAKeyframeAnimation(keyPath: "transform.translation.y")
        hop.values = [0, 0, 25, 40]
        hop.keyTimes = [0, 0.44, 0.68, 1]
        hop.duration = 0.9
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.beginTime = 0.48
        fade.duration = 0.42
        fade.fromValue = 1
        fade.toValue = 0
        let exit = CAAnimationGroup()
        exit.animations = [surprise, hop, fade]
        exit.duration = hop.duration
        exit.fillMode = .forwards
        exit.isRemovedOnCompletion = false
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self, weak panel] in
            Task { @MainActor in
                panel?.close()
                if self?.jumpPanel === panel { self?.jumpPanel = nil }
            }
        }
        sprite.add(exit, forKey: "jump")
        CATransaction.commit()
    }

    private static func animation(_ poses: [TabPandaWalk.Pose], duration: TimeInterval) -> CAKeyframeAnimation? {
        let images = poses.compactMap(drawing)
        guard images.count == poses.count else { return nil }
        let animation = CAKeyframeAnimation(keyPath: "contents")
        animation.values = images
        animation.calculationMode = .discrete
        animation.duration = duration
        return animation
    }

    private func rest(after delay: TimeInterval = 0, startled: Bool = false) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let animation = Self.animation(startled ? Self.doubleTake : Self.breath, duration: startled ? 1.6 : 3.2)
        else { return }
        if startled {
            animation.keyTimes = [0, 0.06, 0.13, 0.23, 0.27, 0.47, 0.52, 0.76, 0.86, 0.93, 1]
        }
        animation.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + delay
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            Task { @MainActor in
                // Replacing an animation also completes its transaction. Never interrupt a newer walk or nap.
                guard let self, self.layer.superlayer != nil,
                      self.layer.animation(forKey: "rest") == nil else { return }
                self.rest(startled: !startled && Int.random(in: 0 ..< 20) == 0)
            }
        }
        layer.add(animation, forKey: "rest")
        CATransaction.commit()
    }

    private static func drawing(_ pose: TabPandaWalk.Pose) -> CGImage? {
        if let image = drawings[pose] { return image }
        guard let context = CGContext(data: nil, width: Int(size.width) * 2, height: Int(size.height) * 2,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            WindowAccess.logger.error("Could not create tab panda drawing context")
            return nil
        }
        context.scaleBy(x: 2, y: 2)
        // Keep the dark ears and feet distinct from a dark tab bar.
        context.setShadow(offset: .zero, blur: 1.6, color: CGColor(gray: 1, alpha: 0.95))
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        draw(pose, in: context)
        context.endTransparencyLayer()
        guard let image = context.makeImage() else {
            WindowAccess.logger.error("Could not render tab panda")
            return nil
        }
        drawings[pose] = image
        return image
    }

    private static func draw(_ pose: TabPandaWalk.Pose, in context: CGContext) {
        let up: CGFloat
        var stride: CGFloat = 0
        var lift: CGFloat = 0
        var breath: CGFloat = 0
        var headLift: CGFloat = 0
        var gaze: CGFloat = 0
        var eyesClosed = false
        switch pose {
        case .sleeping(let phase):
            up = 0
            eyesClosed = true
            breath = (1 - cos(2 * .pi * phase)) / 2
            headLift = 0.35 * breath
        case .startled(let height, let direction):
            up = 0
            headLift = height
            gaze = direction
            eyesClosed = height < 0
        case .jumping: up = 1
        case .rising(let height): up = height
        case .walking(let phase, let left):
            up = 1
            stride = cos(phase)
            lift = sin(phase)
            if left {
                context.translateBy(x: size.width, y: 0)
                context.scaleBy(x: -1, y: 1)
            }
        }
        let down = 1 - up
        let ink = CGColor(red: 0.13, green: 0.12, blue: 0.18, alpha: 1)
        let fur = CGColor(red: 1, green: 0.985, blue: 0.94, alpha: 1)
        let pink = CGColor(red: 1, green: 0.56, blue: 0.61, alpha: 1)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        func oval(_ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat, _ color: CGColor,
                  outline: Bool = false) {
            let rect = CGRect(x: x - rx, y: y - ry, width: 2 * rx, height: 2 * ry)
            context.setFillColor(color)
            context.fillEllipse(in: rect)
            if outline {
                context.setStrokeColor(ink)
                context.setLineWidth(0.95)
                context.strokeEllipse(in: rect)
            }
        }

        let bob = 0.8 * abs(lift)
        let bodyX = 20 - 6 * down + 0.7 * lift
        oval(20, 1.6, 8 + 9 * down, 1.4, CGColor(gray: 0, alpha: 0.16))
        oval(bodyX - 6 - 4 * down, 7.5, 2.3, 2.1, fur, outline: true)
        oval(bodyX, 8.5 + bob + 0.8 * breath, 6.2 + 3.9 * down + 0.55 * breath, 6.4 + 0.8 * breath, fur,
             outline: true)
        oval(bodyX + 5 * down, 12 + bob - 3 * down + 0.5 * headLift, 6.1 - 2 * down, 3.2 + 2.5 * down, ink)
        for side: CGFloat in [-1, 1] {
            let raised = max(0, side * lift)
            let x = bodyX - 6 * down + side * (3.6 - 1.6 * stride)
            let y = 2.8 + 2.4 * raised + down
            oval(x, y, 2.8 + down, 2.4 + down, ink)
            if raised > 0.3 || (down > 0.7 && side < 0) { oval(x, y, 1.3, 1, pink) }
        }

        // A round, slightly tilted head, with the cheek resting on the paws when asleep.
        context.saveGState()
        context.translateBy(x: 20.7 + 6 * down + lift + 1.5 * gaze, y: 15.5 - 6.4 * down + bob + headLift)
        context.rotate(by: -0.13 * down - 0.09 * lift - 0.16 * gaze)
        for side: CGFloat in [-1, 1] {
            oval(6.5 * side, 5.7, 3.1, 3.1, ink)
            oval(6.5 * side, 5.7, 1.55, 1.55, CGColor(gray: 0.35, alpha: 1))
        }
        oval(0, 0, 9.7, 7.5, fur, outline: true)
        context.translateBy(x: 1.5 * gaze, y: 0)
        for side: CGFloat in [-1, 1] {
            context.saveGState()
            context.translateBy(x: 4.3 * side + 0.5, y: 0.35)
            context.rotate(by: side * 0.5)
            oval(0, 0, 2.45, 3.05, ink)
            context.rotate(by: -side * 0.5)
            if eyesClosed {
                context.setStrokeColor(fur)
                context.setLineWidth(0.85)
                context.move(to: CGPoint(x: -1.35, y: 0.25))
                context.addQuadCurve(to: CGPoint(x: 1.35, y: 0.25), control: CGPoint(x: 0, y: -1.2))
                context.strokePath()
            } else {
                oval(0.25 + 0.7 * gaze, 0.5, 0.95, 1.05, fur)
            }
            context.restoreGState()
            oval(6 * side + 0.5, -2.7, 1.65, 0.9, pink)
        }
        oval(0.6, -1.45, 1.15, 0.8, ink)
        if headLift > 1 || pose == .jumping {
            oval(0.6, -3.6, 0.95, 1.15, ink)
        } else {
            context.setStrokeColor(ink)
            context.setLineWidth(0.65)
            context.move(to: CGPoint(x: -0.6, y: -2.75))
            context.addQuadCurve(to: CGPoint(x: 1.8, y: -2.75), control: CGPoint(x: 0.6, y: -4.25))
            context.strokePath()
        }
        context.restoreGState()

        let push = max(0, headLift - 0.4) / 2
        for side: CGFloat in [-1, 1] {
            if pose == .jumping {
                context.setStrokeColor(ink)
                context.setLineWidth(4)
                context.move(to: CGPoint(x: bodyX + side * 5, y: 8))
                context.addLine(to: CGPoint(x: bodyX + side * 11, y: 13))
                context.strokePath()
                oval(bodyX + side * 11, 13, 1.2, 1.1, pink)
                continue
            }
            let x = bodyX + 12 * down + side * (5.8 + 1.7 * stride)
            oval(x, 7.5 - 4.8 * down + bob + push, 2.25 + down, 3.5 - 1.25 * down + push, ink)
        }
        if case .sleeping(let phase) = pose {
            context.setLineWidth(1.2)
            for offset: CGFloat in [0.2, 0.7] {
                let t = (phase + offset).truncatingRemainder(dividingBy: 1)
                let x = 13 - 11 * t
                let y = 16 + 4 * t + 0.7 * breath
                let s = 2.6 + 2.5 * t
                let alpha = min(1, 4 * min(t, 1 - t))
                context.setStrokeColor(CGColor(red: 0.42, green: 0.55, blue: 0.85, alpha: alpha))
                context.move(to: CGPoint(x: x, y: y + s))
                context.addLine(to: CGPoint(x: x + s, y: y + s))
                context.addLine(to: CGPoint(x: x, y: y))
                context.addLine(to: CGPoint(x: x + s, y: y))
                context.strokePath()
            }
        }
    }
}
