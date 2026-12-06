import Engine
import XCTest

@testable import MacEase

@MainActor
final class OrganizationControllerTests: XCTestCase {
    func testAddingFolderKeepsOtherFolderPolicyAndDraft() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        let first = root.appending(path: "first")
        let second = root.appending(path: "second")
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let support = root.appending(path: "support")
        let persistence = OrganizationStore(supportDirectory: support)
        let original = try OrganizationRegistration(root: first, policy: OrganizationPolicy(categories: ["Custom"]))
        try await persistence.save([original])
        let settings = SettingsStore(defaults: try makeIsolatedDefaults())
        let engine = try JobEngine(supportDirectory: support, concurrency: 1)
        let jobs = JobCenter(engine: engine, settings: settings, notifier: BatchNotifier(settings: settings))
        let entered = expectation(description: "Adding folder reached persistence")
        var resume: CheckedContinuation<Void, Never>?
        var saves = 0
        var suggestedRoots: [URL] = []
        let controller = OrganizationController(
            jobs: jobs, store: settings, supportDirectory: support,
            save: { registrations in
                saves += 1
                if saves == 2 {
                    entered.fulfill()
                    await withCheckedContinuation { resume = $0 }
                }
                try await persistence.save(registrations)
            },
            suggest: { url, _, _ in
                suggestedRoots.append(url)
                return ["Suggested"]
            })
        await controller.start()
        controller.select(original.id)
        let addition = Task { await controller.add(second) }
        await fulfillment(of: [entered], timeout: 10)
        controller.select(original.id)
        controller.categoriesText = "Draft"
        resume?.resume()
        await addition.value
        let saved = try await persistence.load()
        let normalizedSecond = try OrganizationSafety.normalizedRoot(second)
        XCTAssertEqual(saved.first { $0.id == original.id }?.policy.categories, ["Custom"])
        XCTAssertEqual(controller.categoriesText, "Draft")
        XCTAssertEqual(saved.first { $0.path == normalizedSecond.path }?.policy.categories, ["Suggested"])
        XCTAssertEqual(suggestedRoots.map(\.path), [normalizedSecond.path])
    }
}
