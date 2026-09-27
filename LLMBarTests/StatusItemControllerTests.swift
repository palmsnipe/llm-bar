import AppKit
import Foundation
import Testing
@testable import LLMBar

/// A tiny thread-safe mutable box for observation callbacks.
final class Locked: @unchecked Sendable {
    private let lock = NSLock()
    private var wrapped = false
    var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return wrapped }
        set { lock.lock(); defer { lock.unlock() }; wrapped = newValue }
    }
}

@MainActor
@Suite
struct StatusItemControllerTests {
    private func freshModel() -> AppModel {
        let name = "llmbar-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return AppModel(defaults: defaults, detector: .none)
    }

    @Test func combinedModeCreatesOneItemWithText() {
        let model = freshModel()
        let controller = StatusItemController(model: model)

        #expect(controller.statusButtons.count == 1)
        #expect(controller.statusButtons.first?.title == "–")

        let account = Account(name: "A", provider: .mistralVibe, enabled: true)
        model.accounts = [account]
        model.states = [account.id: .loaded(UsageSnapshot(used: 20, limit: 100))]

        // Observation should have rebuilt inline; rebuild() is also callable
        // directly, which distinguishes a delivery bug from a rebuild bug.
        #expect(controller.statusButtons.first?.title == "80%")
        controller.rebuild()
        #expect(controller.statusButtons.first?.title == "80%")
    }

    @Test func perAccountModeCreatesOneItemPerAccount() {
        let model = freshModel()
        model.statusBarMode = .perAccount
        let controller = StatusItemController(model: model)

        #expect(controller.statusButtons.count == 1)

        let a = Account(name: "A", provider: .mistralVibe, enabled: true)
        let b = Account(name: "B", provider: .chatgpt, enabled: true)
        model.accounts = [a, b]
        #expect(controller.statusButtons.count == 2)
        #expect(controller.statusButtons[0].image != nil)

        model.removeAccount(a)
        #expect(controller.statusButtons.count == 1)
    }

    @Test func twoLineItemsBoldTheFirstLine() {
        let model = freshModel()
        model.statusBarMode = .perAccount
        let account = Account(name: "Vibe", provider: .mistralVibe, enabled: true)
        let snapshot = UsageSnapshot(
            used: 20, limit: 150,
            meters: [UsageMeter(used: 0.47, limit: 15, unit: .currency("USD"),
                                label: "Included API", resetDate: nil)]
        )
        model.accounts = [account]
        model.states = [account.id: .loaded(snapshot)]

        let controller = StatusItemController(model: model)
        guard let title = controller.statusButtons.first?.attributedTitle else {
            Issue.record("expected an attributed title")
            return
        }

        let firstLine = (title.string as NSString).range(of: "\n")
        guard firstLine.location != NSNotFound else {
            Issue.record("expected a two-line title")
            return
        }

        let boldFont = title.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        #expect(boldFont?.fontDescriptor.symbolicTraits.contains(.bold) == true)

        let secondLineStart = firstLine.location + 1
        let regularFont = title.attribute(.font, at: secondLineStart, effectiveRange: nil) as? NSFont
        #expect(regularFont?.fontDescriptor.symbolicTraits.contains(.bold) == false)

        // Ahead of pace: no orange coloring on either line.
        #expect(title.attribute(.foregroundColor, at: 0, effectiveRange: nil) == nil)
        #expect(title.attribute(.foregroundColor, at: secondLineStart, effectiveRange: nil) == nil)

        // Behind pace on the meter: the second line turns orange, the main
        // line stays uncolored.
        let now = Date()
        model.states = [account.id: .loaded(UsageSnapshot(
            used: 10, limit: 150,
            resetDate: now.addingTimeInterval(20 * 86_400),
            periodStart: now.addingTimeInterval(-10 * 86_400),
            meters: [UsageMeter(used: 98.5, limit: 100, unit: .currency("USD"),
                                label: "Included API",
                                resetDate: now.addingTimeInterval(20 * 86_400),
                                periodStart: now.addingTimeInterval(-10 * 86_400))]
        ))]

        guard let flagged = controller.statusButtons.first?.attributedTitle else {
            Issue.record("expected an attributed title")
            return
        }
        let orangeAtMeter = flagged.attribute(.foregroundColor, at: secondLineStart,
                                              effectiveRange: nil) as? NSColor
        #expect(orangeAtMeter == NSColor.systemOrange)
        #expect(flagged.attribute(.foregroundColor, at: 0, effectiveRange: nil) == nil)
    }

    @Test func clickingStatusItemSizesPopoverContent() {        let model = freshModel()
        let account = Account(name: "A", provider: .mistralVibe, enabled: true)
        model.accounts = [account]
        model.states = [account.id: .loaded(UsageSnapshot(used: 20, limit: 100))]

        let controller = StatusItemController(model: model)
        guard let button = controller.statusButtons.first else {
            Issue.record("expected a status button")
            return
        }

        // Direct invocation first: isolates the handler from target-action
        // delivery, which behaves differently under a test host.
        controller.statusItemClicked(button)
        #expect(controller.popoverContentSize.width == 360)
        #expect(controller.popoverContentSize.height >= 120)

        // performClick drives the same target/action as a real click.
        button.performClick(nil)
        #expect(controller.popoverContentSize.width == 360)
    }
}
