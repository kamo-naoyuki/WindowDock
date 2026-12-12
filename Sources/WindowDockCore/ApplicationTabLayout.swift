import CoreGraphics

/// Full-size choices in centered rows, with each page sized to its contents rather than the available screen.
public enum ApplicationTabLayout {
    public struct Page {
        public let indices: Range<Int>
        public let frames: [CGRect]
        public let size: CGSize
    }

    public static func pages(
        sizes: [CGSize], limit: CGSize, inset: CGFloat = 8, spacing: CGFloat = 4
    ) -> [Page] {
        var rows: [[CGRect]] = []
        var row: [CGRect] = []
        var x = inset
        for size in sizes {
            if !row.isEmpty, x + size.width > limit.width - inset {
                rows.append(row)
                row = []
                x = inset
            }
            row.append(CGRect(origin: CGPoint(x: x, y: 0), size: size))
            x += size.width + spacing
        }
        if !row.isEmpty { rows.append(row) }

        var pages: [Page] = []
        var pageRows: [[CGRect]] = []
        var firstIndex = 0
        var y = inset
        for row in rows {
            let height = row.map(\.height).max() ?? 0
            if !pageRows.isEmpty, y + height + inset > limit.height {
                let page = makePage(rows: pageRows, firstIndex: firstIndex, inset: inset)
                pages.append(page)
                firstIndex += page.frames.count
                pageRows = []
                y = inset
            }
            pageRows.append(row.map { $0.offsetBy(dx: 0, dy: y + (height - $0.height) / 2) })
            y += height + spacing
        }
        if !pageRows.isEmpty {
            pages.append(makePage(rows: pageRows, firstIndex: firstIndex, inset: inset))
        }
        return pages
    }

    private static func makePage(rows: [[CGRect]], firstIndex: Int, inset: CGFloat) -> Page {
        let width = (rows.compactMap { $0.last?.maxX }.max() ?? 0) + inset
        let frames = rows.flatMap { row in
            let offset = (width - inset - (row.last?.maxX ?? 0)) / 2
            return row.map { $0.offsetBy(dx: offset, dy: 0) }
        }
        return Page(indices: firstIndex ..< firstIndex + frames.count, frames: frames,
                    size: CGSize(width: width, height: (frames.map(\.maxY).max() ?? 0) + inset))
    }
}
