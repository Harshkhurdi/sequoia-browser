import AppKit
import Foundation

/// User choice when application termination encounters a persistence or storage-close failure/timeout (A73 & A84).
public enum TerminationFailureDecision: Sendable, Equatable {
    case retrySaveAndQuit
    case cancelQuit
    case quitWithoutSaving
}

/// Coordinates bounded, non-reentrant application termination persistence flushing and storage shutdown (A67, A73, A84).
///
/// Guarantees:
/// - Normal healthy quit finishes rapidly and closes SQLite storage cleanly within a bounded timeout.
/// - Repeated quit requests (`⌘Q`) while a flush/close or failure prompt is in progress are coalesced
///   so duplicate alerts or infinite termination loops never occur.
/// - Genuine write failures, close failures, timeouts, or degraded temporary sessions with unsaved changes
///   present explicit Retry / Cancel / Quit Without Saving choices rather than silently discarding data.
/// - Cancelling quit leaves storage open and healthy; a monotonic `attemptGeneration` prevents late timed-out
///   tasks from corrupting a retry or closing storage after cancellation.
@MainActor
public final class AppTerminationCoordinator {
    public typealias FlushOperation = @MainActor (_ timeoutSeconds: TimeInterval) async -> TerminationFlushReport
    public typealias CloseOperation = @MainActor (_ timeoutSeconds: TimeInterval) async -> TerminationFlushReport
    public typealias DiscardOperation = @MainActor () -> Void
    public typealias PromptOperation = @MainActor (_ report: TerminationFlushReport, _ retryAttempt: Int) async -> TerminationFailureDecision
    public typealias ReplyOperation = @MainActor (_ shouldTerminate: Bool) -> Void

    public static let defaultFlushTimeoutSeconds: TimeInterval = 5.0
    public static let defaultCloseTimeoutSeconds: TimeInterval = 3.0
    public static let maxRetryAttempts: Int = 3

    private let flushTimeoutSeconds: TimeInterval
    private let closeTimeoutSeconds: TimeInterval
    private let flushOperation: FlushOperation
    private let closeOperation: CloseOperation
    private let discardOperation: DiscardOperation
    private let promptOperation: PromptOperation

    public private(set) var isTerminationInProgress: Bool = false
    public private(set) var lastReport: TerminationFlushReport?
    public private(set) var lastCloseReport: TerminationFlushReport?
    private var terminationGeneration: UInt64 = 0

    public init(
        timeoutSeconds: TimeInterval = AppTerminationCoordinator.defaultFlushTimeoutSeconds,
        closeTimeoutSeconds: TimeInterval = AppTerminationCoordinator.defaultCloseTimeoutSeconds,
        flushOperation: @escaping FlushOperation,
        closeOperation: @escaping CloseOperation,
        discardOperation: @escaping DiscardOperation = {},
        promptOperation: @escaping PromptOperation = AppTerminationCoordinator.presentSystemAlert
    ) {
        self.flushTimeoutSeconds = timeoutSeconds
        self.closeTimeoutSeconds = closeTimeoutSeconds
        self.flushOperation = flushOperation
        self.closeOperation = closeOperation
        self.discardOperation = discardOperation
        self.promptOperation = promptOperation
    }

    /// Entry point invoked by `NSApplicationDelegate.applicationShouldTerminate(_:)`.
    /// Returns `.terminateLater` and drives the bounded async flush/close/prompt loop once per active quit.
    public func handleApplicationShouldTerminate(
        reply: @escaping ReplyOperation
    ) -> NSApplication.TerminateReply {
        guard !isTerminationInProgress else {
            return .terminateLater
        }
        isTerminationInProgress = true
        terminationGeneration &+= 1
        let activeGeneration = terminationGeneration

        Task { @MainActor [weak self] in
            guard let self else {
                reply(true)
                return
            }
            let shouldTerminate = await self.runTerminationSequence(generation: activeGeneration)
            guard self.terminationGeneration == activeGeneration else { return }
            self.isTerminationInProgress = false
            reply(shouldTerminate)
        }
        return .terminateLater
    }

    /// Directly executable async sequence for deterministic unit/integration testing (A73 & A84).
    public func runTerminationSequence() async -> Bool {
        terminationGeneration &+= 1
        return await runTerminationSequence(generation: terminationGeneration)
    }

    private func runTerminationSequence(generation: UInt64) async -> Bool {
        var retryAttempt = 0
        while true {
            guard terminationGeneration == generation else { return false }
            let report = await flushOperation(flushTimeoutSeconds)
            guard terminationGeneration == generation else { return false }
            lastReport = report

            if report.outcome.isSuccess {
                let closeReport = await closeOperation(closeTimeoutSeconds)
                guard terminationGeneration == generation else { return false }
                lastCloseReport = closeReport
                if closeReport.outcome.isSuccess {
                    return true
                }
                // A84: Explicit handling when storage close itself fails or times out!
                let closeDecision = await promptOperation(closeReport, retryAttempt)
                guard terminationGeneration == generation else { return false }
                switch closeDecision {
                case .retrySaveAndQuit:
                    retryAttempt += 1
                    if retryAttempt > Self.maxRetryAttempts {
                        let finalDecision = await promptOperation(closeReport, retryAttempt)
                        if finalDecision == .quitWithoutSaving {
                            discardOperation()
                            return true
                        }
                        return false
                    }
                    continue
                case .cancelQuit:
                    return false
                case .quitWithoutSaving:
                    discardOperation()
                    return true
                }
            }

            let decision = await promptOperation(report, retryAttempt)
            guard terminationGeneration == generation else { return false }
            switch decision {
            case .retrySaveAndQuit:
                retryAttempt += 1
                if retryAttempt > Self.maxRetryAttempts {
                    let finalDecision = await promptOperation(report, retryAttempt)
                    if finalDecision == .quitWithoutSaving {
                        discardOperation()
                        lastCloseReport = await closeOperation(closeTimeoutSeconds)
                        return true
                    }
                    return false
                }
                continue

            case .cancelQuit:
                // A84: Cancelled quit NEVER closes storage; keep active session usable!
                return false

            case .quitWithoutSaving:
                discardOperation()
                lastCloseReport = await closeOperation(closeTimeoutSeconds)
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
