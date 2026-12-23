import AppKit
import Foundation

/// User choice when application termination encounters a persistence failure or timeout (A73).
public enum TerminationFailureDecision: Sendable, Equatable {
    case retrySaveAndQuit
    case cancelQuit
    case quitWithoutSaving
}

/// Coordinates bounded, non-reentrant application termination persistence flushing (A67 & A73).
///
/// Guarantees:
/// - Normal healthy quit finishes rapidly and closes SQLite storage cleanly.
/// - Repeated quit requests (`⌘Q`) while a flush or failure prompt is in progress are coalesced
///   so duplicate alerts or infinite termination loops never occur.
/// - Genuine write failures, timeouts, or degraded temporary sessions with unsaved changes present
///   explicit Retry / Cancel / Quit Without Saving choices rather than silently discarding data.
@MainActor
public final class AppTerminationCoordinator {
    public typealias FlushOperation = @MainActor (_ timeoutSeconds: TimeInterval) async -> TerminationFlushReport
    public typealias CloseOperation = @MainActor () async -> Void
    public typealias PromptOperation = @MainActor (_ report: TerminationFlushReport, _ retryAttempt: Int) async -> TerminationFailureDecision
    public typealias ReplyOperation = @MainActor (_ shouldTerminate: Bool) -> Void

    public static let defaultFlushTimeoutSeconds: TimeInterval = 5.0
    public static let maxRetryAttempts: Int = 3

    private let timeoutSeconds: TimeInterval
    private let flushOperation: FlushOperation
    private let closeOperation: CloseOperation
    private let promptOperation: PromptOperation

    public private(set) var isTerminationInProgress: Bool = false
    public private(set) var lastReport: TerminationFlushReport?

    public init(
        timeoutSeconds: TimeInterval = AppTerminationCoordinator.defaultFlushTimeoutSeconds,
        flushOperation: @escaping FlushOperation,
        closeOperation: @escaping CloseOperation,
        promptOperation: @escaping PromptOperation = AppTerminationCoordinator.presentSystemAlert
    ) {
        self.timeoutSeconds = timeoutSeconds
        self.flushOperation = flushOperation
        self.closeOperation = closeOperation
        self.promptOperation = promptOperation
    }

    /// Entry point invoked by `NSApplicationDelegate.applicationShouldTerminate(_:)`.
    /// Returns `.terminateLater` and drives the bounded async flush/prompt loop once per active quit.
    public func handleApplicationShouldTerminate(
        reply: @escaping ReplyOperation
    ) -> NSApplication.TerminateReply {
        // Coalesce repeated ⌘Q presses while an existing flush or prompt is already active.
        guard !isTerminationInProgress else {
            return .terminateLater
        }
        isTerminationInProgress = true

        Task { @MainActor [weak self] in
            guard let self else {
                reply(true)
                return
            }
            let shouldTerminate = await self.runTerminationSequence()
            self.isTerminationInProgress = false
            reply(shouldTerminate)
        }
        return .terminateLater
    }

    /// Directly executable async sequence for deterministic unit/integration testing (A73).
    public func runTerminationSequence() async -> Bool {
        var retryAttempt = 0
        while true {
            let report = await flushOperation(timeoutSeconds)
            lastReport = report

            if report.outcome.isSuccess {
                await closeOperation()
                return true
            }

            let decision = await promptOperation(report, retryAttempt)
            switch decision {
            case .retrySaveAndQuit:
                retryAttempt += 1
                if retryAttempt > Self.maxRetryAttempts {
                    // Prevent unbounded retry loops if storage remains permanently broken.
                    let finalDecision = await promptOperation(report, retryAttempt)
                    if finalDecision == .quitWithoutSaving {
                        await closeOperation()
                        return true
                    }
                    return false
                }
                continue

            case .cancelQuit:
                return false

            case .quitWithoutSaving:
                await closeOperation()
                return true
            }
        }
    }

    public static func presentSystemAlert(
        report: TerminationFlushReport,
        retryAttempt: Int
    ) async -> TerminationFailureDecision {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Could Not Save Browsing Data"
        if retryAttempt > 0 {
            alert.informativeText = "\(report.userFacingMessage)\n\nRetry attempt \(retryAttempt) also failed. You can cancel quitting to inspect your tabs, or quit without saving."
        } else {
            alert.informativeText = "\(report.userFacingMessage)\n\nChoose Retry Save & Quit to try again, Cancel to keep browsing, or Quit Without Saving to exit anyway."
        }

        if retryAttempt < maxRetryAttempts {
            alert.addButton(withTitle: "Retry Save & Quit")
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Quit Without Saving")

            let response = alert.runModal()
            switch response {
            case .alertFirstButtonReturn:
                return .retrySaveAndQuit
            case .alertThirdButtonReturn:
                return .quitWithoutSaving
            default:
                return .cancelQuit
            }
        } else {
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Quit Without Saving")

            let response = alert.runModal()
            return response == .alertSecondButtonReturn ? .quitWithoutSaving : .cancelQuit
        }
    }
}
