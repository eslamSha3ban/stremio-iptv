#if os(iOS)
import UIKit

/// Shrinks the system tab bar while the finger scrolls a page down, and restores it going up.
/// One pan recogniser on the window covers every scroll view without touching any of them.
final class DockShrink: NSObject, UIGestureRecognizerDelegate {
    static let shared = DockShrink()
    private weak var window: UIWindow?
    private var small = false

    func install() {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        guard let found = windows.first(where: \.isKeyWindow) ?? windows.first, found !== window else { return }
        window = found
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        pan.cancelsTouchesInView = false
        pan.delaysTouchesEnded = false
        pan.delegate = self
        found.addGestureRecognizer(pan)
    }

    @objc private func panned(_ pan: UIPanGestureRecognizer) {
        guard pan.state == .changed else { return }
        let move = pan.translation(in: pan.view)
        // Sideways drags belong to the poster rows.
        guard abs(move.y) > 24, abs(move.y) > abs(move.x) * 1.5 else { return }
        set(small: move.y < 0)
        pan.setTranslation(.zero, in: pan.view)
    }

    func set(small: Bool) {
        guard small != self.small, let window else { return }
        self.small = small
        let bars = Self.tabBars(in: window)
        UIView.animate(withDuration: 0.4, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0,
                       options: [.allowUserInteraction, .beginFromCurrentState]) {
            for bar in bars {
                bar.transform = small
                    ? CGAffineTransform(translationX: 0, y: 6).scaledBy(x: 0.82, y: 0.82)
                    : .identity
            }
        }
    }

    private static func tabBars(in view: UIView) -> [UITabBar] {
        if let bar = view as? UITabBar { return [bar] }
        return view.subviews.flatMap { tabBars(in: $0) }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    /// Dragging the glass lens along the bar is not a scroll.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var view = touch.view
        while let current = view {
            if current is UITabBar { return false }
            view = current.superview
        }
        return true
    }
}

/// Hiding the system back button also turns off swipe-to-go-back; this keeps it.
extension UINavigationController: UIGestureRecognizerDelegate {
    open override func viewDidLoad() {
        super.viewDidLoad()
        interactivePopGestureRecognizer?.delegate = self
    }

    public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        viewControllers.count > 1
    }
}
#endif
