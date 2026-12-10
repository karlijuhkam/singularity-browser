import AppKit
import SingularityCore
import SwiftUI

/// The Space's favorites as a grid of 44 pt tiles above the tab list (classic sidebar only: focus
/// mode and the topic list draw none). Nothing is drawn with no favorites, except one dashed row
/// while a tab is dragged, to drop the first one on.
///
/// Outside the List on purpose, like `ClassicTopicsSection`: the List's rows and drags stay as
/// they were. A row dragged from the List reaches the drop targets here because every row carries
/// `ListDragOperations` (the outline view then offers copy, which SwiftUI's `onDrop` proposes).
struct FavoritesGrid: View {
    @Environment(AppState.self) private var state
    @Environment(\.browserWindowID) private var windowID
    @State private var width: CGFloat = 216
    @State private var isDraggingTab = false
    @State private var trailingTargeted = false

    static let tile: CGFloat = 44
    static let gap: CGFloat = 6

    /// How many 44 pt tiles with 6 pt gaps fit across `width` (at least one).
    static func columnCount(width: CGFloat) -> Int {
        max(1, Int((width + gap) / (tile + gap)))
    }

    var body: some View {
        let space = state.shownSpace(in: windowID)
        let favorites = space?.favorites ?? []
        Group {
            if favorites.isEmpty {
                if isDraggingTab, space != nil { EmptyFavoritesDropRow(onDrop: drop) }
            } else if let space {
                let columns = Array(repeating: GridItem(.fixed(Self.tile), spacing: Self.gap),
                                    count: Self.columnCount(width: width))
                LazyVGrid(columns: columns, alignment: .leading, spacing: Self.gap) {
                    ForEach(Array(favorites.enumerated()), id: \.element.id) { index, tab in
                        FavoriteTile(tab: tab, space: space, index: index, onDrop: drop)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // The space after the last tile appends.
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.accentColor.opacity(trailingTargeted ? 0.12 : 0))
                )
                .onDrop(of: TabDrop.types, isTargeted: $trailingTargeted) { providers in
                    TabDrop.handle(providers) { dragged in drop(dragged, at: .max) }
                }
            }
        }
        // Measure the width the sidebar offers, not the grid's own: the fixed columns hold the grid
        // at its old width, so measuring the grid itself never lets it shrink, and a narrowed
        // sidebar was pushed wider than its column (cut off on both sides). `minWidth: 0` makes
        // this frame take the offered width even while the grid inside is still wider.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onReceive(NotificationCenter.default.publisher(for: TabDragSession.didBegin)) { _ in isDraggingTab = true }
        .onReceive(NotificationCenter.default.publisher(for: TabDragSession.didEnd)) { _ in isDraggingTab = false }
    }

    /// The grid position a drop on tile `index` asks `dropOnFavorites` for. A web tab goes in
    /// before that tile; a dragged tile takes the slot of the tile it is dropped on
    /// (`Space.moveFavorite` inserts after taking the tile out), so A onto B in A,B,C is B,A,C
    /// and A onto C is B,C,A. `ids` is the grid's order, for a drop past the end.
    static func slot(for payload: TabDragPayload, droppedOnTileAt index: Int, in ids: [UUID]) -> Int {
        max(0, min(index, ids.count))
    }

    /// A drop at grid position `index` in the shown Space. The state's favorites rules refuse a
    /// terminal, a split, a folder or a 13th.
    private func drop(_ dragged: TabDragPayload, at index: Int) {
        guard let space = state.shownSpace(in: windowID) else { return }
        let target = index == .max ? index
            : Self.slot(for: dragged, droppedOnTileAt: index, in: space.favorites.map(\.id))
        _ = state.dropOnFavorites(dragged, at: target, in: space.id)
    }
}

/// One favorite: its icon in a rounded square. A click selects it, a drag moves it (or drops it on
/// the tab list to nothing: the list ignores `.favorite`).
struct FavoriteTile: View {
    @Environment(AppState.self) private var state
    let tab: BrowserTab
    let space: Space
    let index: Int
    let onDrop: (TabDragPayload, Int) -> Void
    @State private var isTargeted = false

    var body: some View {
        let isSelected = space.selectedTabID == tab.id
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(isSelected ? 0.12 : 0.05))
            TabIcon(tab: tab, space: space)
                .frame(width: 28, height: 28)
            if let badge = state.favoriteBadge(tab.id) {
                FavoriteBadgeView(badge: badge)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .offset(x: 3, y: -3)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: FavoritesGrid.tile, height: FavoritesGrid.tile)
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.accentColor, lineWidth: isTargeted ? 2 : 0)
        )
        // A click and a drag through AppKit: a SwiftUI tap would take the mouse-down from a drag.
        .overlay {
            SidebarDragHandle(payload: .favorite(tab.id), title: tab.displayTitle) { state.selectTab(tab.id) }
        }
        .help(tab.displayTitle) // the grid is below the title-bar strip, where `.help` is safe
        .contextMenu {
            Button("Remove from Favorites") { state.removeFavorite(tab.id, in: space.id) }
            if let url = tab.url {
                Button("Copy Link") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(url.absoluteString, forType: .string)
                }
            }
            Button("Reload") { state.web.existingController(tab.id)?.reload() }
        }
        .onDrop(of: TabDrop.types, isTargeted: $isTargeted) { providers in
            TabDrop.handle(providers) { dragged in onDrop(dragged, index) }
        }
    }
}

/// A red capsule with the number, or a dot. The number is the page's own title count or the
/// unseen notices (`Favorites.badge`).
private struct FavoriteBadgeView: View {
    let badge: FavoriteBadge

    var body: some View {
        if let text = badge.text {
            Text(verbatim: text)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 4)
                .frame(minWidth: 14, minHeight: 14)
                .background(Color.red, in: Capsule())
        } else {
            Circle().fill(Color.red).frame(width: 8, height: 8)
        }
    }
}

/// The only thing the grid draws with no favorites, and only while a tab is dragged.
private struct EmptyFavoritesDropRow: View {
    let onDrop: (TabDragPayload, Int) -> Void
    @State private var isTargeted = false

    var body: some View {
        Label("Drop here to add to Favorites", systemImage: "star")
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 26)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(isTargeted ? Color.accentColor : Color.secondary.opacity(0.4),
                                  style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            )
            .onDrop(of: TabDrop.types, isTargeted: $isTargeted) { providers in
                TabDrop.handle(providers) { dragged in onDrop(dragged, 0) }
            }
    }
}
