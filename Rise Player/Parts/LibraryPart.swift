import AppKit

/// The library's own commands and menu items.
@MainActor
enum LibraryPart {
    static func start() {
        Commands.add("openFiles", "Open…", "folder") { Actions.open() }
        Commands.add("openFolder", "Add Folder to Library…", "folder.badge.plus") { Actions.addFolder() }
        Commands.add("openAddress", "Open Address…", "link") { Actions.openAddress() }
        Commands.add("newPlaylist", "New Playlist…", "plus") { Actions.newPlaylist() }
        Commands.add("importPlaylist", "Import Playlist…", "square.and.arrow.down") { Actions.importPlaylist() }
        Commands.add("clearRecent", "Clear Recently Played…", "clock.arrow.circlepath", available: { !Settings.shared.recent().isEmpty }) { Actions.clearRecent() }
        Commands.add("customiseSidebar", "Customise Sidebar…", "slider.horizontal.3") { SidebarLayout.customise() }
        Commands.add("findInLibrary", "Find in Library", "magnifyingglass") { RootViewController.current?.focusSearch() }

        Menus.add(to: .view) {
            let root = RootViewController.current
            let groups = submenu("Go to Group", nil, root?.jumps?.menuItems() ?? []).enabled(root?.jumps != nil)
            // A page with nothing to arrange shows what others have, dimmed.
            let items = root?.arrangement?.viewItems() ?? Arrangement.home().viewItems().map { $0.state = .off; return $0.isSeparatorItem ? $0 : $0.enabled(false) }
            return items + [groups]
        }
    }
}
