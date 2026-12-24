//
//  MacLibrarySearchField.swift
//  MediaPlayer
//

#if os(macOS)
import AppKit
import SwiftUI

struct MacLibrarySearchField: NSViewRepresentable {
    @EnvironmentObject private var artworkAccentTheme: ArtworkAccentTheme
    @Binding var text: String
    var prompt = "Search library"
    var accessibilityLabel = "Search music library"
    var commands: Commands?

    struct Commands {
        let move: (Int) -> Void
        let submit: () -> Void
        let cancel: () -> Void
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, accentColor: artworkAccentTheme.color)
    }

    func makeNSView(context: Context) -> NSSearchField {
        let searchField = NSSearchField()
        searchField.placeholderString = prompt
        searchField.setAccessibilityLabel(accessibilityLabel)
        searchField.sendsSearchStringImmediately = true
        searchField.delegate = context.coordinator
        return searchField
    }

    func updateNSView(_ searchField: NSSearchField, context: Context) {
        context.coordinator.text = $text
        context.coordinator.commands = commands
        context.coordinator.accentColor = artworkAccentTheme.color
        if searchField.stringValue != text {
            searchField.stringValue = text
        }
        MacTextInsertionPoint.update(in: searchField, accentColor: artworkAccentTheme.color)
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var text: Binding<String>
        var accentColor: Color?
        var commands: Commands?

        func control(
            _ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector
        ) -> Bool {
            guard let commands, !textView.hasMarkedText() else { return false }
            switch commandSelector {
            case #selector(NSResponder.moveUp(_:)): commands.move(-1)
            case #selector(NSResponder.moveDown(_:)): commands.move(1)
            case #selector(NSResponder.insertNewline(_:)): commands.submit()
            case #selector(NSResponder.cancelOperation(_:)): commands.cancel()
            default: return false
            }
            return true
        }

        init(text: Binding<String>, accentColor: Color?) {
            self.text = text
            self.accentColor = accentColor
        }

        func controlTextDidBeginEditing(_ notification: Notification) {
            guard let searchField = notification.object as? NSSearchField else {
                return
            }
            MacTextInsertionPoint.update(in: searchField, accentColor: accentColor)
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let searchField = notification.object as? NSSearchField else { return }
            text.wrappedValue = searchField.stringValue
        }
    }
}
#endif
