import AppKit
import SwiftUI
import WebKit

/// Stable AppKit container view hosting a single active `WKWebView`.
///
/// Enforces Contract A:
/// - NEVER calls `WKWebView.load(_:)` during layout updates or view reattachment.
/// - Reattaches the exact same `WKWebView` instance across layout architecture transitions
///   (Side <-> Compact <-> Classic), replacing Auto Layout constraints cleanly once and
///   preserving first responder when focus was inside the hosted view.
/// - Safely checks `current.superview === self` before detaching so a dismantling old host
///   never detaches a `WKWebView` that has already moved into a new host.
@MainActor
public final class WebViewContainerView: NSView {
    public private(set) weak var hostedWebView: WKWebView?
    private var managedConstraints: [NSLayoutConstraint] = []

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func attach(_ webView: WKWebView?, preserveFocus: Bool = true) {
        // Fast path: already hosting this exact view with active constraints.
        if let webView, hostedWebView === webView, webView.superview === self, !managedConstraints.isEmpty {
            return
        }

        let shouldRestoreFirstResponder = preserveFocus && (webView.map { isFirstResponderInside($0) } ?? false)

        // Detach any previous view ONLY if it is still attached to this container.
        if let previous = hostedWebView, previous !== webView {
            NSLayoutConstraint.deactivate(managedConstraints)
            managedConstraints.removeAll()
            if previous.superview === self {
                previous.removeFromSuperview()
            }
        } else {
            NSLayoutConstraint.deactivate(managedConstraints)
            managedConstraints.removeAll()
        }

        hostedWebView = webView
        guard let webView else {
            return
        }

        if webView.superview !== self {
            if let priorContainer = webView.superview as? WebViewContainerView {
                priorContainer.detachIfCurrentlyHosting(webView)
            } else {
                webView.removeFromSuperview()
            }
            webView.translatesAutoresizingMaskIntoConstraints = false
            addSubview(webView)
        }

        let constraints = [
            webView.leadingAnchor.constraint(equalTo: leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: trailingAnchor),
            webView.topAnchor.constraint(equalTo: topAnchor),
            webView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ]
        NSLayoutConstraint.activate(constraints)
        managedConstraints = constraints

        if shouldRestoreFirstResponder, let targetWindow = window {
            targetWindow.makeFirstResponder(webView)
        }
    }

    /// Detaches the hosted web view ONLY if it is still owned by this container (`superview === self`).
    public func detachIfCurrentlyHosting(_ target: WKWebView? = nil) {
        guard let current = hostedWebView else {
            NSLayoutConstraint.deactivate(managedConstraints)
            managedConstraints.removeAll()
            return
        }
        if let target, current !== target {
            return
        }

        NSLayoutConstraint.deactivate(managedConstraints)
        managedConstraints.removeAll()

        if current.superview === self {
            current.removeFromSuperview()
        }
        hostedWebView = nil
    }

    private func isFirstResponderInside(_ webView: WKWebView) -> Bool {
        guard let responder = webView.window?.firstResponder as? NSView else {
            return false
        }
        return responder === webView || responder.isDescendant(of: webView)
    }
}

/// SwiftUI bridge hosting the active `WKWebView` without triggering navigations on layout updates.
@MainActor
public struct WebViewHostView: NSViewRepresentable {
    public let webView: WKWebView?
    public let preserveFocusOnAttach: Bool

    public init(webView: WKWebView?, preserveFocusOnAttach: Bool = true) {
        self.webView = webView
        self.preserveFocusOnAttach = preserveFocusOnAttach
    }

    public func makeNSView(context: Context) -> WebViewContainerView {
        let container = WebViewContainerView(frame: .zero)
        container.attach(webView, preserveFocus: preserveFocusOnAttach)
        return container
    }

    public func updateNSView(_ nsView: WebViewContainerView, context: Context) {
        nsView.attach(webView, preserveFocus: preserveFocusOnAttach)
    }

    public static func dismantleNSView(_ nsView: WebViewContainerView, coordinator: ()) {
        nsView.detachIfCurrentlyHosting()
    }
}
