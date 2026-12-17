import Foundation

/// The words pin mode's drawing tools show and read out. English only for now.
enum DrawingStrings {
    static let colorButton = "Color"
    static let colorButtonHint = "Shows the colors."
    static let colorMenuTitle = "Color"
    static let customColor = "Custom color…"
    static let customColorHint = "Opens the color picker."
    static let undo = "Undo"
    static let undoHint = "Removes the last mark."
    static let done = "Done"
    static let doneHint = "Closes the drawing tools and goes back to your comment. The drawing stays."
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
        case .orange: return "Orange"
        case .yellow: return "Yellow"
        case .green: return "Green"
        case .blue: return "Blue"
        case .black: return "Black"
        case .white: return "White"
        default: return customColor
        }
    }
}
