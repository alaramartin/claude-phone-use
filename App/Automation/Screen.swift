import CoreGraphics
import Foundation

/// One element of an app's accessibility tree, as the phone's UI testing daemon reports it.
struct ScreenElement: Equatable {
    var depth: Int
    var type: Int
    var frame: CGRect
    var label: String?
    var value: String?
    var identifier: String?
    var placeholder: String?
    var enabled: Bool
    var focused: Bool
    var selected: Bool

    init(_ node: [String: Any]) {
        depth = (node["depth"] as? NSNumber)?.intValue ?? 0
        type = (node["type"] as? NSNumber)?.intValue ?? 0
        frame = CGRect(x: (node["x"] as? NSNumber)?.doubleValue ?? 0, y: (node["y"] as? NSNumber)?.doubleValue ?? 0,
                       width: (node["w"] as? NSNumber)?.doubleValue ?? 0, height: (node["h"] as? NSNumber)?.doubleValue ?? 0)
        label = node["label"] as? String
        value = node["value"] as? String
        identifier = node["identifier"] as? String
        placeholder = node["placeholder"] as? String
        enabled = (node["enabled"] as? NSNumber)?.boolValue ?? true
        focused = (node["focus"] as? NSNumber)?.boolValue ?? false
        selected = (node["selected"] as? NSNumber)?.boolValue ?? false
    }

    /// XCUIElementType names, by raw value.
    static let typeNames: [Int: String] = [
        1: "other", 2: "application", 3: "group", 4: "window", 5: "sheet", 7: "alert", 8: "dialog", 9: "button",
        10: "radio", 12: "checkbox", 14: "popup", 18: "popover", 19: "keyboard", 20: "key", 21: "navbar", 22: "tabbar",
        23: "tabgroup", 24: "toolbar", 25: "statusbar", 26: "table", 27: "row", 32: "collection", 33: "slider",
        34: "pageindicator", 35: "progress", 36: "activity", 37: "segmented", 38: "picker", 39: "pickerwheel",
        40: "switch", 41: "toggle", 42: "link", 43: "image", 44: "icon", 45: "searchfield", 46: "scrollview",
        47: "scrollbar", 48: "text", 49: "textfield", 50: "securefield", 51: "datepicker", 52: "textview",
        53: "menu", 54: "menuitem", 57: "map", 58: "webview", 75: "cell", 79: "stepper", 80: "tab",
    ]

    var typeName: String { Self.typeNames[type] ?? "type\(type)" }

    var center: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }

    /// Elements a person can act on: they take a tap or text.
    var isActionable: Bool {
        [9, 10, 12, 14, 20, 33, 37, 39, 40, 41, 42, 44, 45, 49, 50, 52, 54, 75, 79, 80].contains(type)
    }

    /// The words a person would use for this element.
    var text: String {
        [label, value, placeholder].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
    }
}

/// An app's screen as a list of elements.
struct Screen {
    var bundleID: String
    var elements: [ScreenElement]
    var size: CGSize
    /// When it was read.
    var read = Date()

    /// Only what is on screen and has something to say or do.
    var visible: [ScreenElement] {
        let bounds = CGRect(origin: .zero, size: size)
        let keyboardTop = keyboardTop
        return elements.filter { element in
            element.frame.width > 0 && element.frame.height > 0 && element.frame.intersects(bounds)
                && (element.isActionable || !element.text.isEmpty)
                && (element.typeName == "key" || element.center.y < keyboardTop)
                // Under the status bar a tap scrolls to the top; rows scrolled up there are
                // listed but out of reach.
                && element.center.y >= Self.statusBarHeight
        }
    }

    /// The status bar on the iPhone 16 Pro, in points.
    static let statusBarHeight: CGFloat = 50

    /// Where the on-screen keyboard starts, with its suggestion bar, or the bottom of the screen
    /// when no keyboard is up. Apps list what the keyboard covers as if it were showing.
    var keyboardTop: CGFloat {
        let keys = elements.filter { $0.typeName == "key" && $0.frame.height > 0 }
        guard let top = keys.map(\.frame.minY).min() else { return .greatestFiniteMagnitude }
        return top - 50
    }

    var keyboardUp: Bool { keyboardTop < size.height }

    /// One line per visible element: an index, its kind, its words and where it is.
    var description: String {
        visible.enumerated().map { index, element in
            var line = "[\(index)] \(element.typeName)"
            if !element.text.isEmpty { line += " \"\(element.text)\"" }
            if let identifier = element.identifier, !identifier.isEmpty, identifier != element.label { line += " id=\(identifier)" }
            if element.focused { line += " focused" }
            if element.selected { line += " selected" }
            if !element.enabled { line += " disabled" }
            line += " at \(Int(element.frame.minX)),\(Int(element.frame.minY)) \(Int(element.frame.width))x\(Int(element.frame.height))"
            return line
        }.joined(separator: "\n")
    }

    /// The innermost element under a point, preferring ones a person can act on.
    func element(at point: CGPoint) -> ScreenElement? {
        let hits = elements.filter { $0.frame.contains(point) && $0.frame.width > 0 && $0.frame.height > 0 }
        let smallest: ([ScreenElement]) -> ScreenElement? = { list in
            list.min { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
        }
        return smallest(hits.filter(\.isActionable)) ?? smallest(hits.filter { !$0.text.isEmpty }) ?? smallest(hits)
    }

    /// Visible elements whose words contain `query`, closest matches first.
    func find(_ query: String) -> [ScreenElement] {
        let wanted = query.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty else { return [] }
        let matches = visible.filter { element in
            [element.label, element.value, element.placeholder, element.identifier].compactMap { $0?.lowercased() }.contains { $0.contains(wanted) }
        }
        return matches.sorted { lhs, rhs in
            let left = lhs.text.lowercased() == wanted, right = rhs.text.lowercased() == wanted
            if left != right { return left }
            if lhs.isActionable != rhs.isActionable { return lhs.isActionable }
            return lhs.text.count < rhs.text.count
        }
    }
}
