import ApplicationServices
import Foundation

// Electron and Chromium expose different accessibility requests. A successful
// request is held for the lifetime of this connection.
struct RendererAccessibility {
    enum Attribute: String, CaseIterable {
        case manual = "AXManualAccessibility"
        case enhanced = "AXEnhancedUserInterface"
    }

    private(set) var active: Attribute?
    private(set) var lastResult: [Attribute: AXError] = [:]
    private var ownedRequest: Attribute?
    private var nextAttempt = -Double.infinity
    private var unsupported = false
    private var settlingUntil = -Double.infinity

    mutating func connect(now: Double, enabled: (Attribute) -> Bool,
                          request: (Attribute) -> AXError) {
        guard active == nil, !unsupported, now >= nextAttempt else { return }
        for attribute in Attribute.allCases {
            if enabled(attribute) {
                active = attribute
                return
            }
            let result = request(attribute)
            lastResult[attribute] = result
            switch result {
            case .success:
                active = attribute
                ownedRequest = attribute
                // Chromium debounces requests before creating its renderer tree.
                settlingUntil = now + 2.5
                return
            case .attributeUnsupported, .notImplemented, .illegalArgument:
                continue
            default:
                // Retry an unfinished renderer instead of requesting on every scan.
                nextAttempt = now + 2.5
                return
            }
        }
        unsupported = true
    }

    func isConnecting(at now: Double) -> Bool {
        now < settlingUntil || (active == nil && now < nextAttempt)
    }

    mutating func disconnect(release: (Attribute) -> Void) {
        if let ownedRequest { release(ownedRequest) }
        self = RendererAccessibility()
    }
}
