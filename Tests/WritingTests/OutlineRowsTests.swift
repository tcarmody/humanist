import XCTest
@testable import Writing

final class OutlineRowsTests: XCTestCase {

    private var project = WritingProject(title: "Essay", by: "a")
    private var ids: [String: UUID] = [:]

    /// One (A, B), Two (C), Three
    override func setUp() {
        project = WritingProject(title: "Essay", by: "a")
        for (name, parent) in [
            ("One", nil), ("A", "One"), ("B", "One"), ("Two", nil), ("C", "Two"), ("Three", nil),
        ] as [(String, String?)] {
            ids[name] = project.add(name, under: parent.flatMap { ids[$0] }, by: "a")
        }
    }

    private var list: String {
        project.rows().map { String(repeating: "-", count: $0.depth) + $0.item.title.value }
            .joined(separator: " ")
    }

    private func drop(_ name: String, before row: Int, collapsed: [String] = []) {
        let rows = project.rows(collapsed: Set(collapsed.compactMap { ids[$0] }))
        project.move(ids[name]!, before: row, in: rows, by: "a")
    }

    func test_collapsedItemsHideWhatIsBelow() {
        let rows = project.rows(collapsed: [ids["One"]!])
        XCTAssertEqual(rows.map(\.item.title.value), ["One", "Two", "C", "Three"])
        XCTAssertTrue(rows[0].hasChildren)
    }

    func test_dropping() {
        drop("Three", before: 0)
        XCTAssertEqual(list, "Three One -A -B Two -C")
        drop("Three", before: 2)
        XCTAssertEqual(list, "One -Three -A -B Two -C")
        drop("One", before: 6)
        XCTAssertEqual(list, "Two -C -One --Three --A --B")
    }

    func test_droppingAnItemOnItselfOrInItselfLeavesItThere() {
        let before = list
        drop("One", before: 1)
        XCTAssertEqual(list, before)
        drop("One", before: 3)
        XCTAssertEqual(list, before)
    }

    func test_droppingBelowACollapsedItem() {
        drop("Three", before: 1, collapsed: ["One"])
        XCTAssertEqual(list, "One -A -B Three Two -C")
    }

    func test_steps() {
        project.move(ids["Two"]!, .up, by: "a")
        XCTAssertEqual(list, "Two -C One -A -B Three")
        project.move(ids["Three"]!, .inward, by: "a")
        XCTAssertEqual(list, "Two -C One -A -B -Three")
        project.move(ids["A"]!, .outward, by: "a")
        XCTAssertEqual(list, "Two -C One -B -Three A")
        project.move(ids["B"]!, .down, by: "a")
        XCTAssertEqual(list, "Two -C One -Three -B A")
        XCTAssertFalse(project.canMove(ids["Two"]!, .up))
        XCTAssertFalse(project.canMove(ids["Two"]!, .outward))
        XCTAssertFalse(project.canMove(ids["C"]!, .inward))
    }
}
