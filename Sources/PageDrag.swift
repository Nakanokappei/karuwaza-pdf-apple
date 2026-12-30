import SwiftUI

// How the layers over the pages take a drag: the drawing tools, Select Annotation and Black Out. One
// finger draws, places, selects or marks. On iPhone and iPad two fingers scroll the pages under the
// layer meanwhile, as the scroll wheel does on the Mac (ScrollWheelForwarder in PDFKitView.swift).

/// Decides which touches are a drag of the picked tool: those of one finger, alone from beginning to end.
struct OneFingerDrag {
    enum Step { case begin, discard, ignore }

    private(set) var isUnderway = false

    /// A finger has landed; `fingersDown` counts it and those already on the pages.
    mutating func fingerLanded(fingersDown: Int, arePagesMoving: Bool) -> Step {
        // A second finger means scrolling, so what the first one began is not wanted.
        if isUnderway {
            isUnderway = false
            return .discard
        }
        // A finger put down beside one left over from scrolling does not draw either. And a touch on
        // pages still moving on stops them, as everywhere on iOS, and places nothing.
        guard fingersDown == 1, !arePagesMoving else { return .ignore }
        isUnderway = true
        return .begin
    }
}

extension View {
    /// Takes the drags of a tool on a layer that covers the page view exactly. Points are in the
    /// layer's coordinates. A tap is a drag that goes nowhere.
    ///
    /// - Parameters:
    ///   - onChanged: where the drag began and is now; called first where it begins.
    ///   - onEnded: the same, once it is lifted.
    ///   - onDiscarded: called instead of `onEnded` for a drag that counts for nothing: a second finger
    ///     landed, or the system called it off.
    func pageDrag(model: ViewerModel,
                  onChanged: @escaping (_ start: CGPoint, _ location: CGPoint) -> Void,
                  onEnded: @escaping (_ start: CGPoint, _ location: CGPoint) -> Void,
                  onDiscarded: @escaping () -> Void) -> some View {
        #if os(iOS)
        overlay {
            PageTouchArea(model: model, onChanged: onChanged, onEnded: onEnded, onDiscarded: onDiscarded)
        }
        #else
        modifier(PointerDrag(onChanged: onChanged, onEnded: onEnded, onDiscarded: onDiscarded))
        #endif
    }
}

#if os(macOS)
private struct PointerDrag: ViewModifier {
    let onChanged: (CGPoint, CGPoint) -> Void
    let onEnded: (CGPoint, CGPoint) -> Void
    let onDiscarded: () -> Void
    /// True during a drag; SwiftUI turns it off also when the system calls the drag off.
    @GestureState private var isDragging = false
    /// Whether a drag has begun and not ended.
    @State private var isUnended = false

    func body(content: Content) -> some View {
        content
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($isDragging) { _, isDragging, _ in isDragging = true }
                    .onChanged { value in
                        isUnended = true
                        onChanged(value.startLocation, value.location)
                    }
                    .onEnded { value in
                        isUnended = false
                        onEnded(value.startLocation, value.location)
                    }
            )
            // A drag called off has no end, and what it began would stay on the screen.
            .onChange(of: isDragging) { _, isDragging in
                guard !isDragging, isUnended else { return }
                isUnended = false
                onDiscarded()
            }
    }
}
#else
/// The clear view that takes the touches on iOS.
///
/// While it is there it borrows the pan gesture of PDFKit's scroll view, set to two fingers. So the
/// scroll view itself scrolls, with its own momentum and its bounce at the ends of the document. A
/// SwiftUI `DragGesture` does not work beside it: when the second finger lands later than the first,
/// it begins a new drag with that finger and places something (seen on iOS 26.2).
private struct PageTouchArea: UIViewRepresentable {
    let model: ViewerModel
    let onChanged: (CGPoint, CGPoint) -> Void
    let onEnded: (CGPoint, CGPoint) -> Void
    let onDiscarded: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> TouchView {
        let view = TouchView()
        view.model = model
        view.isMultipleTouchEnabled = true
        view.addGestureRecognizer(OneFingerDragRecognizer(target: context.coordinator,
                                                          action: #selector(Coordinator.dragChanged(_:))))
        return view
    }

    func updateUIView(_ view: TouchView, context: Context) {
        context.coordinator.area = self
        view.borrowScrolling()
    }

    static func dismantleUIView(_ view: TouchView, coordinator: Coordinator) { view.giveScrollingBack() }

    @MainActor
    final class Coordinator: NSObject {
        var area: PageTouchArea
        /// Whether `onChanged` was called for the drag under way.
        private var isBegun = false

        init(_ area: PageTouchArea) { self.area = area }

        @objc func dragChanged(_ recognizer: OneFingerDragRecognizer) {
            let (start, location) = (recognizer.start, recognizer.location)
            switch recognizer.state {
            case .began, .changed:
                isBegun = true
                area.onChanged(start, location)
            case .ended:
                // A very short tap may be told of only once it is over.
                if !isBegun { area.onChanged(start, location) }
                isBegun = false
                area.onEnded(start, location)
            default:
                if isBegun { area.onDiscarded() }
                isBegun = false
            }
        }
    }

    final class TouchView: UIView {
        weak var model: ViewerModel?
        /// The scroll view whose pan gesture is here.
        private(set) weak var scrollView: UIScrollView?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            borrowScrolling()
        }

        func borrowScrolling() {
            guard window != nil, let scrollView = model?.pdfView?.documentView?.superview as? UIScrollView,
                  scrollView.panGestureRecognizer.view !== self else { return }
            giveScrollingBack()
            self.scrollView = scrollView
            scrollView.panGestureRecognizer.minimumNumberOfTouches = 2
            // This takes it away from the view it was on.
            addGestureRecognizer(scrollView.panGestureRecognizer)
        }

        func giveScrollingBack() {
            // The layer of the next tool may have borrowed it already.
            guard let scrollView, scrollView.panGestureRecognizer.view === self else { return }
            scrollView.panGestureRecognizer.minimumNumberOfTouches = 1
            scrollView.addGestureRecognizer(scrollView.panGestureRecognizer)
            self.scrollView = nil
        }
    }

    /// Recognizes `OneFingerDrag` from the moment the finger lands.
    final class OneFingerDragRecognizer: UIGestureRecognizer {
        private var drag = OneFingerDrag()
        /// Where the drag began and is now, in the view's coordinates.
        private(set) var start = CGPoint.zero
        private(set) var location = CGPoint.zero

        private var scrollView: UIScrollView? { (view as? TouchView)?.scrollView }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            let isMoving = scrollView?.isDecelerating ?? false
            switch drag.fingerLanded(fingersDown: fingersDown(in: event), arePagesMoving: isMoving) {
            case .begin:
                guard let touch = touches.first else { return }
                start = touch.location(in: view)
                location = start
                state = .began
            case .discard:
                state = .cancelled
            case .ignore:
                // Two fingers go on scrolling from where the pages are, so stopping them is right too.
                if isMoving, let scrollView { scrollView.setContentOffset(scrollView.contentOffset, animated: false) }
                state = .failed
            }
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
            guard drag.isUnderway, let touch = touches.first else { return }
            location = touch.location(in: view)
            state = .changed
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
            if drag.isUnderway { state = .ended }
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
            if drag.isUnderway { state = .cancelled }
        }

        override func reset() { drag = OneFingerDrag() }

        /// The drag begins as the finger lands, which would shut out every other gesture; the second
        /// finger must still be able to scroll.
        override func canPrevent(_ other: UIGestureRecognizer) -> Bool { other !== scrollView?.panGestureRecognizer }

        /// The fingers on this view. A touch that a gesture has taken over no longer names its view,
        /// so `touches(for:)` would leave out the very finger that is drawing or scrolling.
        private func fingersDown(in event: UIEvent) -> Int {
            (event.allTouches ?? []).count { touch in
                touch.phase != .ended && touch.phase != .cancelled && touch.window === view?.window
                    && (touch.view == nil || touch.view === view)
            }
        }
    }
}
#endif
