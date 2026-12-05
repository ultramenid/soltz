// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import QuartzCore
import simd

/// What a spring can move: a number, a point, a size or a rectangle, as up to four numbers.
public protocol SpringValue {
    var springLanes: SIMD4<Double> { get }
    init(springLanes: SIMD4<Double>)
}

extension CGFloat: SpringValue {
    public var springLanes: SIMD4<Double> { SIMD4(Double(self), 0, 0, 0) }
    public init(springLanes lanes: SIMD4<Double>) { self.init(lanes.x) }
}

extension CGPoint: SpringValue {
    public var springLanes: SIMD4<Double> { SIMD4(Double(x), Double(y), 0, 0) }
    public init(springLanes lanes: SIMD4<Double>) { self.init(x: lanes.x, y: lanes.y) }
}

extension CGSize: SpringValue {
    public var springLanes: SIMD4<Double> { SIMD4(Double(width), Double(height), 0, 0) }
    public init(springLanes lanes: SIMD4<Double>) { self.init(width: lanes.x, height: lanes.y) }
}

extension CGRect: SpringValue {
    public var springLanes: SIMD4<Double> { SIMD4(Double(minX), Double(minY), Double(width), Double(height)) }
    public init(springLanes lanes: SIMD4<Double>) { self.init(x: lanes.x, y: lanes.y, width: lanes.z, height: lanes.w) }
}

/// A value that follows its target critically damped, settling as quickly as it can with no bounce, as the app's one
/// motion (`Theme.motion`) does: `response` is the spring's period, as SwiftUI's spring's `duration` is. A new target
/// while it moves keeps its speed, so a motion changed midway does not jump. It is stepped by its canvas's display
/// link (`CanvasView.animate`), and calls `onChange` with each step's value; without a response (Reduce Motion, tests)
/// or a canvas, it is at its target at once.
@MainActor
public final class Spring<Value: SpringValue> {
    public var response: Double?
    public private(set) var value: Value
    public private(set) var target: Value
    public private(set) var isMoving = false
    public var onChange: (@MainActor (Value) -> Void)?
    /// How near its target, and how little it moves in a frame, for it to be there: nil, a thousandth of the way it
    /// set out to go, so an opacity from 0 to 1 ends as smoothly as a frame moved 300 points. A list's spring back is
    /// there within a quarter of a point.
    public var precision: Double?
    /// The motion as it is since `began`: the value is target + (distance + slope × t) × e^(−ωt).
    private var distance = SIMD4<Double>(), slope = SIMD4<Double>()
    private(set) var began: CFTimeInterval = 0
    /// Where it is and how fast it goes, last stepped.
    private(set) var velocity = SIMD4<Double>()
    /// Within this of the target, and moving less in a frame: there.
    private var settle = 0.25

    public init(_ value: Value, response: Double? = 0.3) {
        (self.value, target, self.response) = (value, value, response)
    }

    private var omega: Double { 2 * .pi / max(response ?? 1, 0.001) }

    /// Moves to `target` over `canvas`'s frames.
    public func move(to target: Value, in canvas: CanvasView?) {
        guard response != nil, let canvas else { return jump(to: target) }
        let now = CACurrentMediaTime()
        if isMoving { step(at: now) } else { velocity = .zero }
        self.target = target
        distance = value.springLanes - target.springLanes
        slope = velocity + omega * distance
        began = now
        settle = precision ?? max(simd_reduce_max(simd_abs(distance)) / 1000, 1e-6)
        guard !isMoving else { return }
        isMoving = true
        canvas.animate { [weak self] now in
            guard let self else { return false }
            return advance(to: now)
        }
    }

    /// One step, at `now`: its value then, the target once it is near enough and slow enough. False once there.
    func advance(to now: CFTimeInterval) -> Bool {
        guard isMoving else { return false }
        step(at: now)
        let left = value.springLanes - target.springLanes
        if max(simd_reduce_max(simd_abs(left)), simd_reduce_max(simd_abs(velocity)) / 60) < settle {
            isMoving = false
            value = target
        }
        onChange?(value)
        return isMoving
    }

    /// At `target` at once, its motion stopped.
    public func jump(to target: Value) {
        isMoving = false
        (self.target, value, velocity) = (target, target, .zero)
        onChange?(value)
    }

    /// Stopped where it is.
    public func stop() {
        isMoving = false
        velocity = .zero
    }

    func step(at now: CFTimeInterval) {
        let t = max(now - began, 0), decay = exp(-omega * t)
        let along = distance + slope * t
        value = Value(springLanes: target.springLanes + along * decay)
        velocity = (slope - omega * along) * decay
    }
}

/// Scrolling by the trackpad and the wheel along one axis, as a scroll view does: the trackpad's own deltas, its
/// momentum included, past the ends with resistance while the fingers are down and back to them with a spring when they
/// lift; a wheel by lines, never past the ends. A list scrolls down with it; a strip of tabs sideways.
@MainActor
public final class ScrollMotion {
    public enum Axis: Sendable {
        case vertical, horizontal
    }

    public let axis: Axis
    /// How far along the content is scrolled, in points: below 0 or past the end while it is pulled past one.
    public var offset: CGFloat = 0
    /// Whether it is pulled past its ends while the content fits the view: off, a scroll there is not taken, as
    /// SwiftUI's `.scrollBounceBehavior(.basedOnSize)`.
    public var bouncesWhenContentFits = true
    /// Each step of a spring back to an end.
    public var onStep: (@MainActor () -> Void)?
    /// Critically damped back to the end with a time constant of 0.07 s: e^(−t/0.07)·(1 + t/0.07).
    private let spring = Spring<CGFloat>(0, response: 2 * .pi * 0.07)

    public init(axis: Axis) {
        self.axis = axis
        spring.precision = 0.25 // a quarter of a point: as it always stopped
        spring.onChange = { [weak self] value in
            guard let self else { return }
            offset = value
            onStep?()
        }
    }

    /// Springing back to an end.
    public var springing: Bool { spring.isMoving }

    /// `event` scrolls content `maxOffset` longer than its view, which is `length` long; a wheel's line is `line`
    /// points. False when it is not taken: across the axis, or nothing to scroll and no bounce.
    public func scroll(_ event: NSEvent, maxOffset: CGFloat, length: CGFloat, line: CGFloat, canvas: CanvasView?) -> Bool {
        let precise = event.hasPreciseScrollingDeltas
        var delta = axis == .vertical ? event.scrollingDeltaY : event.scrollingDeltaX
        if axis == .horizontal {
            if precise, abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) { return false } // mostly down: not a strip's
            if !precise, delta == 0 { delta = event.scrollingDeltaY } // a wheel turns a strip as it would a list
        }
        if !bouncesWhenContentFits, maxOffset <= 0, offset == 0 { return false }
        if !precise { delta *= line }
        if event.phase == .began || event.phase == .mayBegin { spring.stop() }
        let past = offset < 0 || offset > maxOffset
        if !precise {
            offset = min(max(offset - delta, 0), maxOffset) // a wheel stops at the ends
        } else if event.momentumPhase != [], past {
            // Momentum that reached an end stops there; the spring takes it back when it ends.
        } else {
            let next = offset - delta
            // Past an end the content follows the fingers at a third of their pace.
            offset = next < 0 || next > maxOffset ? offset - delta / 3 : next
            if event.momentumPhase != [] { offset = min(max(offset, -length / 8), maxOffset + length / 8) }
        }
        let lifted = event.phase == .ended || event.phase == .cancelled || event.momentumPhase == .ended
        if lifted, offset < 0 || offset > maxOffset { springBack(maxOffset: maxOffset, canvas: canvas) }
        return true
    }

    /// Back to the nearest end; at once without a canvas.
    public func springBack(maxOffset: CGFloat, canvas: CanvasView?) {
        guard !springing else { return }
        guard canvas != nil else {
            offset = min(max(offset, 0), maxOffset)
            return
        }
        spring.jump(to: offset) // from where the fingers left it, standing
        spring.move(to: min(max(offset, 0), maxOffset), in: canvas)
    }

    /// The spring stopped where it is: the content changed under it.
    public func stop() { spring.stop() }
}
