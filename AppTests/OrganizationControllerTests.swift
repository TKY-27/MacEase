import Engine
import XCTest

@testable import MacEase

@MainActor
final class OrganizationControllerTests: XCTestCase {
    func testUndoExplainsTheOccupiedOriginalName() async throws {
        let root = try makeTemporaryFolder().resolvingSymlinksInPath()
        let support = root.appending(path: "support")
        let settings = SettingsStore(defaults: try makeIsolatedDefaults())
        let engine = try JobEngine(supportDirectory: support, concurrency: 1)
        let jobs = JobCenter(engine: engine, settings: settings, notifier: BatchNotifier(settings: settings))
        let controller = OrganizationController(jobs: jobs, store: settings, supportDirectory: support)
        try FileManager.default.createDirectory(
            at: root.appending(path: "Documents"), withIntermediateDirectories: false)
        let source = root.appending(path: "invoice.txt")
        try Data("original".utf8).write(to: source)
        let plan = try OrganizationMovePlan(root: root, source: source, category: "Documents")
        let work = WorkItem(inputs: [source]) { _ in .organize(plan) }
        let outcome = await engine.run(Batch(operation: .folderOrganize, items: [work]), settings: Settings()) { _ in }
        let record = try XCTUnwrap(outcome.record)
        try Data("replacement".utf8).write(to: source)
        controller.undo(record)
        let deadline = ContinuousClock.now + .seconds(5)
        while controller.status.isEmpty, controller.failure == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(controller.failure)
        XCTAssertEqual(controller.status, "0 of 1 restored\nAnother file now uses the name “invoice.txt”.")
    }

    func testInvalidPolicyPreviewExplainsTheValidationFailure() async throws {
        let root = try makeTemporaryFolder()
        let support = root.appending(path: "support")
        let settings = SettingsStore(defaults: try makeIsolatedDefaults())
        let engine = try JobEngine(supportDirectory: support, concurrency: 1)
        let jobs = JobCenter(engine: engine, settings: settings, notifier: BatchNotifier(settings: settings))
        let controller = OrganizationController(
            jobs: jobs, store: settings, supportDirectory: support, suggest: { _, _, _ in ["Documents"] })
        await controller.add(root)
        controller.categoriesText = ""
        controller.preview()
        let deadline = ContinuousClock.now + .seconds(5)
        while controller.failure == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(controller.failure, "Invalid organization policy")
        XCTAssertFalse(controller.hasPreview)
    }

    func testSuggestionPreservesSameFolderEditsDuringFirstSaveOrSuggestion() async throws {
        for editDuringSave in [true, false] {
            let root = try makeTemporaryFolder()
            let folder = root.appending(path: "folder")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let support = root.appending(path: "support")
            let settings = SettingsStore(defaults: try makeIsolatedDefaults())
            let engine = try JobEngine(supportDirectory: support, concurrency: 1)
            let jobs = JobCenter(engine: engine, settings: settings, notifier: BatchNotifier(settings: settings))
            let entered = expectation(description: "Initial registration or suggestion suspended")
            var resume: CheckedContinuation<Void, Never>?
            var firstSave = true
            let controller = OrganizationController(
                jobs: jobs, store: settings, supportDirectory: support,
                save: { _ in
                    if firstSave && editDuringSave {
                        firstSave = false
                        entered.fulfill()
                        await withCheckedContinuation { resume = $0 }
                    }
                },
                suggest: { _, _, _ in
                    if !editDuringSave {
                        entered.fulfill()
                        await withCheckedContinuation { resume = $0 }
                    }
                    return ["Suggested"]
                })
            let addition = Task { await controller.add(folder) }
            await fulfillment(of: [entered], timeout: 10)
            controller.categoriesText = "Hand-picked"
            controller.policy.instructions = "Keep these categories"
            resume?.resume()
            await addition.value
            XCTAssertEqual(controller.categoriesText, "Hand-picked")
            XCTAssertEqual(controller.policy.instructions, "Keep these categories")
        }
    }

    func testAddingFolderKeepsOtherFolderPolicyAndDraft() async throws {
        let root = try makeTemporaryFolder().resolvingSymlinksInPath()
        let first = root.appending(path: "first")
        let second = root.appending(path: "second")
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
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
