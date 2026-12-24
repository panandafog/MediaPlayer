//
//  PlaybackQueueWindow.swift
//  MediaPlayer
//
//

enum PlaybackQueueWindow {
    static let precedingItemLimit = 10
    static let followingItemLimit = 50

    /// MusicKit only needs a neighborhood of the full order. A long repeating
    /// queue crosses its true end inside this window, never at the native edge.
    static func indices(count: Int, current: Int, repeating: Bool) -> [Int] {
        guard (0..<count).contains(current) else { return [] }
        if count <= precedingItemLimit + followingItemLimit + 1 {
            return Array(0..<count)
        }
        if repeating {
            return (-precedingItemLimit...followingItemLimit).map { (current + $0 + count) % count }
        }
        return Array(max(0, current - precedingItemLimit)..<min(count, current + followingItemLimit + 1))
    }

    static func needsRefill(_ indices: [Int], current: Int, count: Int, repeating: Bool) -> Bool {
        guard let offset = indices.firstIndex(of: current) else { return true }
        guard indices.count < count else { return false }
        let before = offset
        let after = indices.count - offset - 1
        return (before < 3 && (repeating || indices.first != 0))
            || (after < 15 && (repeating || indices.last != count - 1))
    }
}
