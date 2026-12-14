import Foundation

/// Where the palette's "Search <engine>" row goes among the matches.
///
/// Owner decision (2026-12-11): typed text that is not a URL always has the search row first,
/// above every match, however many and however sure. It used to go after the "concrete"
/// matches and scrolled out of sight behind up to 30 rows.
public enum PaletteRanking {
    /// `search`, then the matches in the order given.
    public static func placingSearch<Item>(_ search: Item, among matches: [Item]) -> [Item] {
        [search] + matches
    }
}
