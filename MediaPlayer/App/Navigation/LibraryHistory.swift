import Foundation

struct LibraryPage: Equatable {
    let section: MusicLibrarySection
    var path: [LibraryNavigationDestination] = []
    var search = ""
}

struct LibraryHistory {
    private var past: [LibraryPage] = []
    private var future: [LibraryPage] = []
    var canGoBack: Bool { !past.isEmpty }
    var canGoForward: Bool { !future.isEmpty }

    mutating func record(from current: LibraryPage, to destination: LibraryPage, nativePop: Bool = false) {
        guard current != destination else { return }
        // Native back gestures and toolbar pops also populate Forward.
        if nativePop, current.section == destination.section, current.path.count > destination.path.count,
           current.path.starts(with: destination.path) {
            future.append(current)
            while let last = past.last, last.section == destination.section,
                  last.path.count >= destination.path.count, current.path.starts(with: last.path) {
                past.removeLast()
                if last.path == destination.path { break }
            }
        } else {
            past.append(current)
            if past.count > 100 { past.removeFirst() }
            future.removeAll()
        }
    }

    mutating func back(from current: LibraryPage) -> LibraryPage? {
        guard let page = past.popLast() else { return nil }
        future.append(current)
        return page
    }

    mutating func forward(from current: LibraryPage) -> LibraryPage? {
        guard let page = future.popLast() else { return nil }
        past.append(current)
        return page
    }
}
