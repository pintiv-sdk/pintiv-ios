import Foundation

/// The words pin mode's drawing tools (frames 1a and 1b) show and read out. English only for now.
enum DrawingStrings {
    static let openTools = "Drawing tools"
    static let openToolsHint = "Shows the arrow, box, pen, highlight and hide tools."
    static let closeTools = "Close drawing tools"
    static let closeToolsHint = "Folds the tools back. Your drawings stay."
    static let undo = "Undo"
    static let undoHint = "Removes the last mark."
    static let next = "Next"
    static let nextHint = "Opens the comment sheet."
    static let colorsLabel = "Colors"
    static let toolbarLabel = "Drawing tools"
    static let canvasLabel = "Drawing area"
    static let canvasHint = "Drag with one finger to draw."
    static let undoneAnnouncement = "Mark removed"

    static func tool(_ tool: DrawTool) -> String {
        switch tool {
        case .arrow: return "Arrow"
        case .box: return "Box"
        case .pen: return "Pen"
        case .highlight: return "Highlight"
        case .hide: return "Hide"
        }
    }

    static func toolHint(_ tool: DrawTool) -> String {
        switch tool {
        case .arrow: return "Drag from the tail to the tip."
        case .box: return "Drag from one corner to the other."
        case .pen: return "Draw freely."
        case .highlight: return "Draw over what matters."
        case .hide: return "Drag over an area to black it out of the screenshot."
        }
    }

    static func color(_ color: DrawColor) -> String {
        switch color {
        case .red: return "Red"
        case .yellow: return "Yellow"
        case .blue: return "Blue"
        case .white: return "White"
        }
    }
}
