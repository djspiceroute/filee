import XCTest
@testable import FileeCore

/// A command has 1 icon, in the toolbar as in the right-click menus (bug 60).
final class CommandIconTests: XCTestCase {
    func testTheToolbarUsesTheMenusIcons() {
        // The switch shows what it does: the crossed eye while invisible files are off.
        let own: Set<String> = ["toggleHidden"]
        for item in TopBarLayout.groups.flatMap(\.items) where !own.contains(item.id) {
            guard let menu = MenuIcons.commands[item.id] else { continue }
            XCTAssertEqual(item.symbol, menu, item.id)
        }
    }
}
