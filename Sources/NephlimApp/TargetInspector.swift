import AppKit
import ApplicationServices

/// Result of the *local* (native) validation of a model-proposed action.
/// This never trusts the model or prompt regex alone: it re-checks the
/// point, frame age, and — when Accessibility permits — the actual UI
/// element/role/title under the target point.
struct TargetValidation {
    var role: String?
    var title: String?
    /// Hard block: Approve must stay disabled.
    var blockedReason: String?
    /// Soft warning: Approve allowed only after explicit review.
    var warning: String?

    var isBlocked: Bool { blockedReason != nil }
    var summary: String {
        if let blockedReason { return "Blocked: \(blockedReason)" }
        if let warning { return "Review required: \(warning)" }
        if let role, let title, !title.isEmpty { return "Target: \(role) “\(title)”" }
        if let role { return "Target role: \(role)" }
        return "No Accessibility details available for this point."
    }
}

enum TargetInspector {
    /// Words that, appearing in the target element's role/title/help,
    /// make an automated click/move/scroll unsafe without a human rethink.
    static let sensitiveWords = [
        "password", "secure", "delete", "send", "buy", "purchase",
        "pay", "payment", "checkout", "trash", "remove", "erase",
        "submit", "uninstall", "sign out", "log out", "publish",
        "transfer", "empty trash", "format"
    ]

    static func isAccessibilityTrusted(prompt: Bool = false) -> Bool {
        let options: [String: Any] = ["AXTrustedCheckOptionPrompt": prompt]
        return AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    /// Must mirror the point computation in `Action.perform`.
    static func point(for action: Action, frame: Frame) -> CGPoint {
        CGPoint(x: axis(action.x, Int(frame.bounds.width)),
                y: axis(action.y, Int(frame.bounds.height)))
    }

    static func validate(action: Action, frame: Frame) -> TargetValidation {
        var result = TargetValidation()
        let point = point(for: action, frame: frame)

        guard frame.bounds.contains(point), point.y > 25 else {
            result.blockedReason = "Target is outside the workspace."
            return result
        }
        guard Date().timeIntervalSince(frame.time) < 120 else {
            result.blockedReason = "Frame is stale (captured over 120s ago). Capture again."
            return result
        }
        if !action.risk.isEmpty {
            result.warning = "The request was flagged “\(action.risk)” by the safety rules."
        }

        // Accessibility lookup of the element actually under the point.
        guard isAccessibilityTrusted() else {
            if result.warning == nil {
                result.warning = "Accessibility is not trusted, so the target control could not be identified locally. Action.perform will prompt/check trust and re-verify the front window before any input."
            }
            return result
        }
        let systemWide = AXUIElementCreateSystemWide()
        var element: AXUIElement?
        let err = AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &element)
        guard err == .success, let element else {
            if result.warning == nil {
                result.warning = "No Accessibility element reported at the target point (AX error \(err.rawValue)). Action.perform will still re-verify window, focus and the unchanged patch before input."
            }
            return result
        }

        let role = stringAttribute(element, kAXRoleAttribute)
        let subrole = stringAttribute(element, kAXSubroleAttribute)
        let title = stringAttribute(element, kAXTitleAttribute)
            ?? stringAttribute(element, kAXDescriptionAttribute)
            ?? stringAttribute(element, kAXHelpAttribute)
        result.role = role
        result.title = title

        if (subrole ?? "").localizedCaseInsensitiveContains("secure") {
            result.blockedReason = "Target is a secure/password field."
            return result
        }
        let haystack = [role, subrole, title].compactMap { $0 }.joined(separator: " ").lowercased()
        if let hit = sensitiveWords.first(where: { haystack.contains($0) }) {
            result.blockedReason = "Sensitive control detected (“\(hit)” in \(role ?? "element")\(title.map { " “\($0)”" } ?? "")). Refusing to bind approval to this target."
            result.warning = nil
            return result
        }
        return result
    }

    private static func stringAttribute(_ element: AXUIElement, _ name: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success,
              let string = value as? String, !string.isEmpty else { return nil }
        return string
    }
}
