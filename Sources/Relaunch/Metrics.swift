import CoreGraphics

/// Aurora Glass grid geometry. The standard 1440×900 layout is six columns by
/// three rows, while callers remain free to supply their saved column/row choices.
struct GridMetrics {
    let size: CGSize
    let cols: Int
    let rows: Int
    /// Height of the camera housing on notched displays (0 elsewhere).
    var topInset: CGFloat

    init(size: CGSize = CGSize(width: 1440, height: 900), cols: Int = 6, rows: Int = 3,
         topInset: CGFloat = 0) {
        self.size = size
        self.cols = max(1, cols)
        self.rows = max(1, rows)
        self.topInset = topInset
    }

    var W: CGFloat { size.width }
    var H: CGFloat { size.height }
    var capacity: Int { cols * rows }

    // MARK: Chrome

    var searchWidth: CGFloat { min(370, max(1, W - 64)) }
    var focusedSearchWidth: CGFloat { min(440, max(1, W - 64)) }
    var searchHeight: CGFloat { 44 }
    var searchCornerRadius: CGFloat { 15 }
    var searchY: CGFloat { max(44, topInset + 44) }
    var dotsY: CGFloat { H - 46 }

    // MARK: Grid tracks

    var gridWidth: CGFloat { min(1120, max(1, W - 96)) }
    var side: CGFloat { (W - gridWidth) / 2 }
    var columnSpacing: CGFloat {
        cols > 1 ? min(18, gridWidth / CGFloat(cols) * 0.12) : 0
    }
    var rowSpacing: CGFloat { rows > 1 ? (H < 760 ? 12 : 22) : 0 }

    private var gridFieldTop: CGFloat { searchY + searchHeight / 2 + 28 }
    private var gridFieldBottom: CGFloat { H - 92 }
    private var availableGridHeight: CGFloat { max(1, gridFieldBottom - gridFieldTop) }
    private var preferredCellH: CGFloat { H < 760 ? 96 : 112 }

    /// A cell is the content track; row/column spacing is added between tracks.
    var cellW: CGFloat {
        max(1, (gridWidth - columnSpacing * CGFloat(cols - 1)) / CGFloat(cols))
    }
    var cellH: CGFloat {
        let available = (availableGridHeight - rowSpacing * CGFloat(rows - 1)) / CGFloat(rows)
        return max(48, min(preferredCellH, available))
    }
    var gridHeight: CGFloat { cellH * CGFloat(rows) + rowSpacing * CGFloat(rows - 1) }
    var top: CGFloat { gridFieldTop + max(0, (availableGridHeight - gridHeight) / 2) }
    var bottom: CGFloat { top + gridHeight }

    var labelFont: CGFloat { H < 760 ? 11 : 12 }
    var labelH: CGFloat { ceil(labelFont * 1.35) }
    var spacing: CGFloat { H < 760 ? 6 : 10 }
    var iconSize: CGFloat {
        let ideal: CGFloat = H < 760 ? 56 : 68
        let available = cellH - labelH - spacing - 16
        let minimum: CGFloat = cellH >= 96 ? 56 : 40
        return floor(min(80, max(minimum, min(ideal, available))))
    }

    var edgeZone: CGFloat { max(36, min(80, side * 0.45)) }

    func cellCenter(_ slot: Int) -> CGPoint {
        let c = slot % cols, r = slot / cols
        return CGPoint(
            x: side + cellW / 2 + CGFloat(c) * (cellW + columnSpacing),
            y: top + cellH / 2 + CGFloat(r) * (cellH + rowSpacing)
        )
    }

    func iconCenter(_ slot: Int) -> CGPoint {
        var p = cellCenter(slot)
        p.y -= (labelH + spacing) / 2
        return p
    }

    func slot(at p: CGPoint) -> Int? {
        guard p.x >= side, p.x < side + gridWidth, p.y >= top, p.y < bottom else { return nil }
        let c = min(cols - 1, Int((p.x - side) / (cellW + columnSpacing)))
        let r = min(rows - 1, Int((p.y - top) / (cellH + rowSpacing)))
        return r * cols + c
    }
}

/// The open-folder panel: at most 560 pt wide, with four columns and three
/// visible rows before paging. All coordinates remain shared with drag/drop.
struct FolderMetrics {
    let grid: GridMetrics
    let count: Int

    var cols: Int { min(4, max(1, grid.cols)) }
    var maxRows: Int { 3 }
    var capacity: Int { cols * maxRows }
    var pages: Int { max(1, (count + capacity - 1) / capacity) }
    var rows: Int { pages > 1 ? maxRows : max(1, min(maxRows, (count + cols - 1) / cols)) }

    var panelWidth: CGFloat { min(560, max(1, grid.W - 40)) }
    var pad: CGFloat { min(30, panelWidth * 0.06) }
    var titleH: CGFloat { 72 }
    var dotsH: CGFloat { pages > 1 ? 40 : 20 }
    var columnSpacing: CGFloat { cols > 1 ? min(12, pageW * 0.04) : 0 }
    var rowSpacing: CGFloat { rows > 1 ? 12 : 0 }
    var pageW: CGFloat { max(1, panelWidth - 2 * pad) }
    var cellW: CGFloat {
        max(1, (pageW - columnSpacing * CGFloat(cols - 1)) / CGFloat(cols))
    }
    var cellH: CGFloat {
        let available = (grid.H - 40 - titleH - dotsH - rowSpacing * CGFloat(rows - 1)) / CGFloat(rows)
        return max(56, min(grid.cellH, 112, available))
    }
    var iconSize: CGFloat { min(58, grid.iconSize) }
    var gridH: CGFloat { cellH * CGFloat(rows) + rowSpacing * CGFloat(rows - 1) }

    var panelRect: CGRect {
        let h = titleH + gridH + dotsH
        return CGRect(x: (grid.W - panelWidth) / 2, y: (grid.H - h) / 2,
                      width: panelWidth, height: h)
    }

    var gridOrigin: CGPoint { CGPoint(x: panelRect.minX + pad, y: panelRect.minY + titleH) }

    /// Cell center relative to the folder grid's origin.
    func cellCenterLocal(_ slot: Int) -> CGPoint {
        let c = slot % cols, r = slot / cols
        return CGPoint(
            x: cellW / 2 + CGFloat(c) * (cellW + columnSpacing),
            y: cellH / 2 + CGFloat(r) * (cellH + rowSpacing)
        )
    }

    /// Icon center in window coordinates for a slot on the visible page.
    func iconCenter(_ slot: Int) -> CGPoint {
        let l = cellCenterLocal(slot)
        return CGPoint(x: gridOrigin.x + l.x,
                       y: gridOrigin.y + l.y - (grid.labelH + grid.spacing) / 2)
    }

    func slot(at p: CGPoint) -> Int? {
        let x = p.x - gridOrigin.x, y = p.y - gridOrigin.y
        guard x >= 0, x < pageW, y >= 0, y < gridH else { return nil }
        let c = min(cols - 1, Int(x / (cellW + columnSpacing)))
        let r = min(rows - 1, Int(y / (cellH + rowSpacing)))
        return r * cols + c
    }
}
