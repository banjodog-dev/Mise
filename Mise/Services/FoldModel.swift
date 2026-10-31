import SwiftUI
import Combine
#if DEBUG
import os
#endif

/// One instance per root window, shared with its descendants via environmentObject.
/// All rectangles use SwiftUI's global coordinate space (physical left/right).
@MainActor
final class FoldModel: ObservableObject {
    enum Posture: String { case unsupported, unknown, flat, book, chair, closed }
    enum HingeStatus: String { case unknown, closed, partiallyOpen, fullyOpen }
    /// Orientation of the fold line, not the axis along which panes are arranged.
    enum FoldAxis: String { case vertical, horizontal }

    struct Geometry: Equatable {
        var bounds: CGRect = .zero
        var divisions: [CGRect] = []
    }

    @Published private(set) var posture: Posture = .unsupported
    @Published private(set) var hingeStatus: HingeStatus?
    @Published private(set) var angle: Angle?
    @Published private(set) var geometry = Geometry()

    var divisionFrames: [CGRect] { geometry.divisions }
    var windowBounds: CGRect { geometry.bounds }
    var foldFrame: CGRect? { geometry.divisions.first(where: { axis(for: $0) != nil }) }
    var foldAxis: FoldAxis? { foldFrame.flatMap { axis(for: $0) } }

    // Leading/trailing follow the window's layout direction; frames remain global.
    var leadingRect: CGRect? { isRightToLeft ? rightRect : leftRect }
    var trailingRect: CGRect? { isRightToLeft ? leftRect : rightRect }
    var topRect: CGRect? {
        guard foldAxis == .horizontal, let fold = foldFrame else { return nil }
        return CGRect(x: windowBounds.minX, y: windowBounds.minY,
                      width: windowBounds.width, height: fold.minY - windowBounds.minY)
    }
    var bottomRect: CGRect? {
        guard foldAxis == .horizontal, let fold = foldFrame else { return nil }
        return CGRect(x: windowBounds.minX, y: fold.maxY,
                      width: windowBounds.width, height: windowBounds.maxY - fold.maxY)
    }
    private var leftRect: CGRect? {
        guard foldAxis == .vertical, let fold = foldFrame else { return nil }
        return CGRect(x: windowBounds.minX, y: windowBounds.minY,
                      width: fold.minX - windowBounds.minX, height: windowBounds.height)
    }
    private var rightRect: CGRect? {
        guard foldAxis == .vertical, let fold = foldFrame else { return nil }
        return CGRect(x: fold.maxX, y: windowBounds.minY,
                      width: windowBounds.maxX - fold.maxX, height: windowBounds.height)
    }

    @Published private var isRightToLeft = false
    private var pendingPosture: Posture?
    private var transition: Task<Void, Never>?
    private var transitionGeneration: UInt64 = 0

    #if DEBUG
    private static let logger = Logger(subsystem: "com.banjodog.mise", category: "fold")

    private func log(_ event: String, result: Posture) {
        let inputs = "model=\(ObjectIdentifier(self)) hinge=\(hingeStatus?.rawValue ?? "none") angle=\(angle?.degrees.description ?? "none") bounds=\(geometry.bounds) divisions=\(geometry.divisions) axis=\(foldAxis?.rawValue ?? "none") posture=\(posture.rawValue) result=\(result.rawValue)"
        Self.logger.debug("\(event, privacy: .public) \(inputs, privacy: .public)")
    }
    #endif

    private func axis(for frame: CGRect) -> FoldAxis? {
        // A usable division must leave space on both sides and span >= 80% of
        // the other dimension. This rejects small/edge-only reserved regions.
        let bounds: CGRect = windowBounds
        let verticalAspectThreshold: CGFloat = frame.width * 1.2
        let horizontalAspectThreshold: CGFloat = frame.height * 1.2
        let minimumHeight: CGFloat = bounds.height * 0.8
        let minimumWidth: CGFloat = bounds.width * 0.8
        if frame.height > verticalAspectThreshold,
           frame.height >= minimumHeight,
           frame.minX > bounds.minX, frame.maxX < bounds.maxX {
            return .vertical
        }
        if frame.width > horizontalAspectThreshold,
           frame.width >= minimumWidth,
           frame.minY > bounds.minY, frame.maxY < bounds.maxY {
            return .horizontal
        }
        return nil
    }

    func updateGeometry(_ value: Geometry, rightToLeft: Bool) {
        if isRightToLeft != rightToLeft { isRightToLeft = rightToLeft }
        guard geometry != value else { return }
        geometry = value
        #if DEBUG
        log("geometry change", result: desiredPosture())
        #endif
        classify()
    }

    @available(iOS 27.1, *)
    func updateHinge(_ context: DeviceHingeContext) {
        let hinge = context.hinge
        let status: HingeStatus?
        if let hinge {
            if hinge.status == .closed { status = .closed }
            else if hinge.status == .partiallyOpen { status = .partiallyOpen }
            else if hinge.status == .fullyOpen { status = .fullyOpen }
            else { status = .unknown }
        } else {
            status = nil
        }
        if hingeStatus != status { hingeStatus = status }
        let newAngle = hinge.flatMap { $0.angle.degrees.isFinite ? $0.angle : nil }
        if angle != newAngle { angle = newAngle }
        #if DEBUG
        log("hinge callback", result: desiredPosture())
        #endif
        classify()
    }

    private func desiredPosture() -> Posture {
        // Closed is authoritative regardless of geometry or debounce state.
        if hingeStatus == .closed { return .closed }
        // SDK: fullyOpen means "as far as the device allows"; angle is not
        // guaranteed to reach 180°. We assume 0° closed / ~180° flat for display
        // only, pending hardware verification. Status is authoritative.
        // Chair = usable horizontal division + partiallyOpen; book = usable
        // vertical division + either open status; no usable division = flat.
        // A fullyOpen horizontal fold is flat. With unknown/missing hinge data,
        // geometry gives book for a usable vertical division, otherwise flat
        // (a horizontal division cannot confirm partly open). Only return unknown
        // when hinge data is unavailable and bounds == .zero (no geometry sample).
        // UIHingeInteraction delivers an initial state; assume onHingeChange does
        // too, but keep the geometry fallback before callbacks or without a hinge.
        let hingeIsUnavailable: Bool = hingeStatus == nil || hingeStatus == .unknown
        let hasNoGeometry: Bool = geometry.bounds == .zero
        let isPartlyOpen: Bool = hingeStatus == .partiallyOpen
        let currentAxis: FoldAxis? = foldAxis
        let isChair: Bool = currentAxis == .horizontal && isPartlyOpen

        if hingeIsUnavailable && hasNoGeometry { return .unknown }
        if currentAxis == .vertical { return .book }
        if isChair { return .chair }
        return .flat
    }

    private func cancelTransition() {
        transitionGeneration &+= 1
        transition?.cancel()
        transition = nil
        pendingPosture = nil
    }

    private func commit(_ next: Posture) {
        #if DEBUG
        log("posture commit", result: next)
        #endif
        posture = next
    }

    private func classify() {
        let next = desiredPosture()
        // Require 180 ms of stable classification, not stable angle: frequent
        // angle updates must not postpone a transition indefinitely. Closing
        // is immediate. This also debounces region/rotation boundary changes.
        if next == .closed {
            cancelTransition()
            if posture != .closed { commit(.closed) }
            return
        }
        guard next != posture else {
            cancelTransition()
            return
        }
        guard next != pendingPosture else { return }
        cancelTransition()
        pendingPosture = next
        let generation = transitionGeneration
        transition = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(180)) }
            catch { return }
            guard !Task.isCancelled, let self,
                  self.transitionGeneration == generation else { return }
            // Never publish a captured classification. Hinge and geometry may
            // have changed since this task was scheduled. Only this generation
            // may clear the pending transition or commit a result.
            let current = self.desiredPosture()
            guard current == self.pendingPosture else {
                self.cancelTransition()
                self.classify()
                return
            }
            self.cancelTransition()
            if current != self.posture { self.commit(current) }
        }
    }
}

private struct FoldObservationModifier: ViewModifier {
    @ObservedObject var model: FoldModel
    @Environment(\.layoutDirection) private var layoutDirection

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) {
            content
                .background {
                    GeometryReader { proxy in
                        let sample = geometry(in: proxy)
                        Color.clear
                            .onChange(of: sample, initial: true) { _, value in
                                model.updateGeometry(value, rightToLeft: layoutDirection == .rightToLeft)
                            }
                            .onChange(of: layoutDirection) { _, direction in
                                model.updateGeometry(sample, rightToLeft: direction == .rightToLeft)
                            }
                    }
                    .allowsHitTesting(false)
                }
                .onHingeChange(isEnabled: true) { _, newContext in
                    model.updateHinge(newContext)
                }
        } else {
            content
        }
    }

    @available(iOS 27.1, *)
    private func geometry(in proxy: GeometryProxy) -> FoldModel.Geometry {
        let bounds: CGRect = proxy.frame(in: .global)
        let localWidth: CGFloat = proxy.size.width
        let rightToLeft: Bool = layoutDirection == .rightToLeft
        let regions = proxy.reservedRegions(kind: .division, options: [], layoutDirectionBehavior: .mirrors)
        var frames: [CGRect] = []
        for region in regions {
            let frame: CGRect = globalFrame(
                from: region.frame, bounds: bounds,
                localWidth: localWidth, rightToLeft: rightToLeft
            )
            guard isUsable(frame, in: bounds) else { continue }
            frames.append(clippedFrame(frame, to: bounds))
        }
        frames.sort(by: comesBefore)
        return FoldModel.Geometry(bounds: bounds, divisions: frames)
    }

    private func globalFrame(
        from local: CGRect, bounds: CGRect, localWidth: CGFloat, rightToLeft: Bool
    ) -> CGRect {
        // The query defaults to mirrored local coordinates in RTL.
        // Undo that mirroring before translating into global space.
        let localX: CGFloat
        if rightToLeft {
            localX = localWidth - local.maxX
        } else {
            localX = local.minX
        }
        let globalX: CGFloat = localX + bounds.minX
        let globalY: CGFloat = local.minY + bounds.minY
        return CGRect(x: globalX, y: globalY, width: local.width, height: local.height)
    }

    private func isUsable(_ frame: CGRect, in bounds: CGRect) -> Bool {
        // Keep zero-thickness fold lines, but exclude off-window regions.
        guard frame.minX.isFinite, frame.minY.isFinite else { return false }
        guard frame.width.isFinite, frame.height.isFinite else { return false }
        guard frame.width >= 0, frame.height >= 0 else { return false }
        guard frame.maxX >= bounds.minX, frame.minX <= bounds.maxX else { return false }
        guard frame.maxY >= bounds.minY, frame.minY <= bounds.maxY else { return false }
        return true
    }

    private func clippedFrame(_ frame: CGRect, to bounds: CGRect) -> CGRect {
        let x: CGFloat = max(bounds.minX, frame.minX)
        let y: CGFloat = max(bounds.minY, frame.minY)
        let maxX: CGFloat = min(bounds.maxX, frame.maxX)
        let maxY: CGFloat = min(bounds.maxY, frame.maxY)
        let width: CGFloat = maxX - x
        let height: CGFloat = maxY - y
        return CGRect(x: x, y: y, width: width, height: height)
    }

    private func comesBefore(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        if lhs.minX != rhs.minX { return lhs.minX < rhs.minX }
        return lhs.minY < rhs.minY
    }
}

extension View {
    func observeFold(using model: FoldModel) -> some View {
        modifier(FoldObservationModifier(model: model))
    }
}
