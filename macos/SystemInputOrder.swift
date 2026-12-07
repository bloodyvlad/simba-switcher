import AppKit

enum SystemInputOrder {
    // A detached text client exposes the keyboard sources available for ordinary
    // text input without taking focus or selecting a source. Used on the main thread.
    private static let textClient = NSTextView(frame: .zero)

    static func read(installed: [InputLayout]) -> [String] {
        guard let ids = textClient.inputContext?.keyboardInputSources, !ids.isEmpty else { return [] }
        let unique = Set(ids)
        guard unique.count == ids.count, !unique.contains(""),
              installed.contains(where: { unique.contains($0.id) }) else { return [] }
        // Keep every native position, including input methods and layouts outside
        // the app's selection. A missing candidate has no rank in this snapshot.
        return ids
    }
}
