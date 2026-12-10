import Foundation
import SingularityCore

/// Making, removing and loading favorites for the front window's Space. The rules (at most 12, web
/// tabs only, never in a folder or split) live in `Space`; this adds what the app does around them.
extension AppState {
    /// Makes a tab of the front window's Space a favorite at grid position `index`. Its web view is
    /// built again: a favorite's configuration differs (`FavoriteKeepAlive`), and it can't change
    /// once the view exists. False when `Space.canAddFavorite` says no.
    @discardableResult
    func addFavorite(_ tabID: UUID, at index: Int = .max, in spaceID: UUID? = nil) -> Bool {
        guard let spaceID = spaceID ?? selectedSpaceID, space(spaceID)?.canAddFavorite(tabID) == true else { return false }
        mutateSpace(spaceID) { $0.makeFavorite(tabID, at: index) }
        web.rebuild(tabID)
        followClassicTopics()
        return true
    }

    /// Takes a favorite out of the grid: it becomes a pinned tab, with an ordinary web view again.
    func removeFavorite(_ tabID: UUID, in spaceID: UUID? = nil) {
        guard let spaceID = spaceID ?? selectedSpaceID, space(spaceID)?.tab(tabID)?.isFavorite == true else { return }
        mutateSpace(spaceID) { $0.removeFavorite(tabID) }
        web.rebuild(tabID)
        inbox.removeSite(tabID: tabID)
        followClassicTopics()
    }

    func moveFavorite(_ tabID: UUID, to index: Int, in spaceID: UUID? = nil) {
        guard let spaceID = spaceID ?? selectedSpaceID, space(spaceID)?.tab(tabID)?.isFavorite == true else { return }
        mutateSpace(spaceID) { $0.moveFavorite(tabID, to: index) }
    }

    /// A drop on the grid: a web tab joins the favorites at `index`; a favorite's own tile moves.
    /// Anything else (a terminal, a split, a 13th) is refused and nothing changes.
    func dropOnFavorites(_ payload: TabDragPayload, at index: Int, in spaceID: UUID? = nil) -> Bool {
        switch payload {
        case .tab(let id):
            return addFavorite(id, at: index, in: spaceID)
        case .favorite(let id):
            guard (spaceID.flatMap { space($0) } ?? selectedSpace)?.tab(id)?.isFavorite == true else { return false }
            moveFavorite(id, to: index, in: spaceID)
            return true
        case .split, .folder:
            return false
        }
    }

    /// Starts every Space's favorites (web views made, pages loading) without selecting any: a
    /// favorite has to run to notify, shown or not.
    func loadFavorites() {
        for space in spaces {
            for tab in space.favorites { _ = web.controller(for: tab, in: space) }
        }
    }

    /// Once per run, from the first window. A test home skips it unless `SINGULARITY_LOAD_FAVORITES=1`.
    func loadFavoritesAtLaunch(environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard !favoritesLoadedAtLaunch else { return }
        favoritesLoadedAtLaunch = true
        guard Favorites.loadsAtLaunch(environment: environment) else { return }
        loadFavorites()
    }

    /// A favorite's page raised a notification (`FavoriteBridge.onNotice`).
    func favoriteNotified(tabID: UUID, spaceID: UUID, notice: FavoriteNotice, host: String) {
        inbox.siteNotice(notice, tabID: tabID, spaceID: spaceID, siteName: Favorites.siteName(host: host))
    }

    /// The number or dot on a favorite's tile.
    func favoriteBadge(_ tabID: UUID) -> FavoriteBadge? {
        let title = spaces.lazy.compactMap { $0.tab(tabID) }.first?.title ?? ""
        return Favorites.badge(title: title, unseen: inbox.favoriteUnseen[tabID] ?? 0)
    }
}
