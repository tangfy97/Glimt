import AppKit
import XCTest
@testable import Glimt

/// What file operations report, and what the grid and viewer select as files come and go.
@MainActor
final class OperationTests: XCTestCase {
    private var model: FolderModel!
    private var operations: FileOperations!
    private var folder: URL!
    private var target: URL!
    private var outcomes: [FileOperations.Outcome] = []
    private var errors: [String] = []

    private func setUp(names: [String]) async throws {
        let root = try Fixtures.temporaryFolder().resolvingSymlinksInPath()
        folder = root.appendingPathComponent("photos")
        target = root.appendingPathComponent("keep")
        for url in [folder!, target!] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        for name in names { try Fixtures.image(at: file(name)) }
        model = FolderModel()
        // The test host shares its settings with an installed Glimt: put them back afterwards.
        let (sortKey, ascending) = (model.sortKey, model.ascending)
        addTeardownBlock { @MainActor [model] in
            model?.sortKey = sortKey
            model?.ascending = ascending
        }
        model.sortKey = .name
        model.ascending = true
        operations = FileOperations()
        operations.model = model
        operations.onFinished = { [unowned self] in outcomes.append($0) }
        operations.onError = { [unowned self] in errors.append($0) }
        await model.load(folder)
        XCTAssertEqual(model.media.count, names.count)
    }

    private func file(_ name: String) -> URL { folder.appendingPathComponent(name) }

    private func wait(_ condition: () -> Bool, line: UInt = #line) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition(), line: line)
    }

    private func grid(selecting names: String...) -> BrowserController {
        let grid = BrowserController(model: model)
        grid.showsFolderTiles = false
        grid.reload()
        select(names, in: grid)
        model.observe { [weak grid] in grid?.reload($0) }
        return grid
    }

    private func select(_ names: [String], in grid: BrowserController) {
        let indices = names.compactMap { name in model.media.firstIndex { $0.name == name } }
        grid.collectionView.selectionIndexPaths = Set(indices.map { IndexPath(item: $0, section: 0) })
    }

    private func names(_ grid: BrowserController) -> [String] { grid.selectedItems.map(\.name) }

    // MARK: - Outcomes

    func testMoveCountsTheChosenFilesNotTheirCompanions() async throws {
        try await setUp(names: ["a.jpg", "a.png", "b.jpg"])
        operations.move([file("a.jpg"), file("b.jpg")], into: target)
        XCTAssertTrue(outcomes.isEmpty, "Nothing is confirmed before it is done")
        try await wait { !self.outcomes.isEmpty }
        XCTAssertEqual(outcomes, [.moved(2, to: target)])
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.appendingPathComponent("a.png").path))
    }

    func testMovingIntoTheSameFolderReportsThat() async throws {
        try await setUp(names: ["a.jpg"])
        operations.move([file("a.jpg")], into: folder)
        operations.copy([file("a.jpg")], into: folder)
        XCTAssertEqual(outcomes, [.alreadyIn(folder), .alreadyIn(folder)])
        XCTAssertFalse(operations.undoManager.canUndo)
    }

    func testOnlyWhatWorkedIsConfirmed() async throws {
        try await setUp(names: ["a.jpg", "b.jpg"])
        try FileManager.default.removeItem(at: file("b.jpg"))
        operations.move([file("a.jpg"), file("b.jpg")], into: target)
        try await wait { !self.errors.isEmpty }
        XCTAssertEqual(outcomes, [.moved(1, to: target)])
        XCTAssertEqual(errors.count, 1)
    }

    func testUndoAndRedoReportTheActionAndItsFiles() async throws {
        try await setUp(names: ["a.jpg"])
        operations.undoManager.groupsByEvent = false
        operations.undoManager.beginUndoGrouping()
        operations.transform([file("a.jpg")], .rotateRight)
        operations.undoManager.endUndoGrouping()
        operations.undoManager.undo()
        operations.undoManager.redo()
        try await wait { self.outcomes.count == 2 }
        let name = ImageRotator.Transform.rotateRight.actionName
        XCTAssertEqual(outcomes, [.undone(name, files: [file("a.jpg")]), .redone(name, files: [file("a.jpg")])])
    }

    // MARK: - Grid selection

    func testSelectionFollowsTheFilesWhenTheOrderChanges() async throws {
        try await setUp(names: ["a.jpg", "b.jpg", "c.jpg", "d.jpg"])
        let grid = grid(selecting: "a.jpg", "b.jpg")
        model.ascending.toggle()
        XCTAssertEqual(Set(names(grid)), ["a.jpg", "b.jpg"])
    }

    func testOnePictureIsSelectedAfterSeveralLeave() async throws {
        try await setUp(names: ["a.jpg", "b.jpg", "c.jpg", "d.jpg", "e.jpg"])
        let grid = grid(selecting: "b.jpg", "c.jpg")
        model.remove([file("b.jpg"), file("c.jpg")])
        XCTAssertEqual(names(grid), ["d.jpg"])
        select(["e.jpg"], in: grid)
        model.remove([file("e.jpg")])
        XCTAssertEqual(names(grid), ["d.jpg"], "The last one left: the one before it")
    }

    func testRenamedFileStaysSelectedAndFilteredOneIsNotReplaced() async throws {
        try await setUp(names: ["a.jpg", "b.jpg", "c.jpg"])
        let grid = grid(selecting: "a.jpg")
        model.rename(from: file("a.jpg"), to: file("z.jpg"))
        XCTAssertEqual(names(grid), ["z.jpg"])
        model.searchText = "b"
        XCTAssertEqual(names(grid), [])
    }

    func testRevealWaitsUntilTheFileIsListed() async throws {
        try await setUp(names: ["a.jpg", "b.jpg"])
        let grid = grid(selecting: "a.jpg")
        grid.reveal([file("new.jpg")])
        XCTAssertEqual(names(grid), ["a.jpg"])
        try Fixtures.image(at: file("new.jpg"))
        await model.refresh()
        XCTAssertEqual(names(grid), ["new.jpg"])
    }

    // MARK: - Shortcut sheet

    func testShortcutSheetFitsAnyWindowWithColumnsLevel() {
        let sheet = ShortcutSheetView()
        for size in [NSSize(width: 1180, height: 780), NSSize(width: 760, height: 600), NSSize(width: 480, height: 250)] {
            let area = NSRect(origin: .zero, size: size)
            sheet.fit(in: area)
            XCTAssertTrue(area.contains(sheet.frame), "\(sheet.frame) in \(size)")
        }
        sheet.fit(in: NSRect(x: 0, y: 0, width: 1600, height: 900))
        let tops = grids(in: sheet).map(\.frame.minY)
        XCTAssertEqual(tops.count, Shortcuts.groups.count)
        XCTAssertEqual(Set(tops).count, 1)
    }

    private func grids(in view: NSView) -> [NSGridView] {
        view.subviews.flatMap { ($0 as? NSGridView).map { [$0] } ?? grids(in: $0) }
    }
}
