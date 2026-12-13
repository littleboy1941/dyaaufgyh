import XCTest
@testable import NewsFeedSupport

final class NewsLocalCategoryTests: XCTestCase {
    func testRenameKeepsOtherCategoriesAndDeduplicatesChannels() throws {
        let categories: [String: [Int64]] = ["Кино": [1, 2]]
        let edit = try XCTUnwrap(NewsLocalCategoryEdit(categories: categories, original: "Кино", title: "  КИНО ", ids: [3, 2, 3]))
        XCTAssertEqual(edit.applying(to: ["Кино": [1, 2], "Спорт": [5]]), ["КИНО": [2, 3], "Спорт": [5]])
        XCTAssertNil(edit.applying(to: ["Кино": [2]]))
        XCTAssertNil(edit.applying(to: [:]))
    }

    func testConcurrentCreateCannotReplaceAnotherCategory() throws {
        let edit = try XCTUnwrap(NewsLocalCategoryEdit(categories: [:], original: nil, title: "Новости", ids: [1]))
        XCTAssertNil(edit.applying(to: ["новости": [2]]))
        XCTAssertEqual(edit.applying(to: [:]), ["Новости": [1]])
    }

    func testExplicitDeletionCanLeaveNoCategories() throws {
        let edit = try XCTUnwrap(NewsLocalCategoryEdit(categories: ["A": [1]], original: "A", title: nil, ids: []))
        XCTAssertEqual(edit.applying(to: ["A": [1]]), [:])
        XCTAssertNil(NewsLocalCategoryEdit(categories: ["A": [1]], original: "A", title: "B", ids: []))
        XCTAssertNil(NewsLocalCategoryEdit(categories: [:], original: nil, title: nil, ids: []))
    }

    func testLimitsAndNames() {
        let full = Dictionary(uniqueKeysWithValues: (0 ..< 50).map { (String($0), [Int64($0)]) })
        XCTAssertNil(NewsLocalCategoryEdit(categories: full, original: nil, title: "A", ids: [1]))
        XCTAssertNotNil(NewsLocalCategoryEdit(categories: full, original: "0", title: "A", ids: (1 ... 500).map { Int64($0) }))
        XCTAssertNil(NewsLocalCategoryEdit(categories: [:], original: nil, title: "A", ids: (1 ... 501).map { Int64($0) }))
        for title in ["", "  ", "A\nB", "A\u{0}B", String(repeating: "ф", count: 49)] {
            XCTAssertNil(NewsLocalCategoryEdit(categories: [:], original: nil, title: title, ids: [1]))
        }
    }
}
