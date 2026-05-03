import Foundation

@MainActor
final class RemoteInputRouter {
    enum Result: Equatable {
        case executed
        case rejected(Reason)
    }

    enum Reason: Equatable {
        case remoteDisabled
        case unsupportedInput
        case textTooLong
        case sessionUnavailable
    }

    private let sessionRegistry: RemoteSessionRegistry
    private let maxTextLength: Int

    init(sessionRegistry: RemoteSessionRegistry, maxTextLength: Int = 8_000) {
        self.sessionRegistry = sessionRegistry
        self.maxTextLength = maxTextLength
    }

    func route(_ input: RemotePhoneInputSubmit, remoteEnabled: Bool) -> Result {
        guard remoteEnabled else { return .rejected(.remoteDisabled) }

        switch input.input {
        case .text(let text):
            guard !text.isEmpty else { return .rejected(.unsupportedInput) }
            guard text.count <= maxTextLength else { return .rejected(.textTooLong) }
        case .action(.enter), .action(.escape):
            break
        }

        guard let handle = sessionRegistry.handle(forSessionId: input.sessionId) else {
            return .rejected(.sessionUnavailable)
        }

        handle.injectInput(input.input)
        return .executed
    }
}
