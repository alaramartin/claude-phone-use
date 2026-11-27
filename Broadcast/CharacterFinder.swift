import CoreVideo

/// Finds the character's orange body in a frame of the display.
struct CharacterFinder {
    /// Chroma of the body colour in a video-range frame, with tolerance.
    var cb: ClosedRange<UInt8> = 88...114
    var cr: ClosedRange<UInt8> = 160...192
    var luma: ClosedRange<UInt8> = 100...190

    /// A finder for the character as it looks when the system dims the
    /// floating window.
    static var dimmed: CharacterFinder {
        var finder = CharacterFinder()
        finder.cb = 100...122
        finder.cr = 146...166
        finder.luma = 55...100
        return finder
    }

    /// Chroma samples skipped between probes on each axis.
    let step = 4

    private var grid: [Bool] = []
    private var visited: [Bool] = []
    private var stack: [Int] = []

    /// Bounding box in display pixels of the largest character-shaped orange
    /// region, or nil when there is none.
    mutating func find(in buffer: CVPixelBuffer) -> (x: Int, y: Int, width: Int, height: Int)? {
        findAll(in: buffer).first
    }

    /// Bounding boxes in display pixels of every character-shaped orange
    /// region, largest first.
    mutating func findAll(in buffer: CVPixelBuffer) -> [(x: Int, y: Int, width: Int, height: Int)] {
        guard CVPixelBufferGetPlaneCount(buffer) == 2 else { return [] }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard
            let lumaBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 0),
            let chromaBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)
        else { return [] }

        let lumaRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let chromaRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
        let chromaWidth = CVPixelBufferGetWidthOfPlane(buffer, 1)
        let chromaHeight = CVPixelBufferGetHeightOfPlane(buffer, 1)
        let columns = chromaWidth / step
        let rows = chromaHeight / step
        guard columns > 0, rows > 0 else { return [] }

        if grid.count != columns * rows {
            grid = [Bool](repeating: false, count: columns * rows)
            visited = [Bool](repeating: false, count: columns * rows)
        }
        let lumaPointer = lumaBase.assumingMemoryBound(to: UInt8.self)
        let chromaPointer = chromaBase.assumingMemoryBound(to: UInt8.self)

        for row in 0..<rows {
            let chromaLine = chromaPointer + row * step * chromaRow
            let lumaLine = lumaPointer + row * step * 2 * lumaRow
            for column in 0..<columns {
                let offset = column * step * 2
                let match =
                    cb.contains(chromaLine[offset]) && cr.contains(chromaLine[offset + 1])
                    && luma.contains(lumaLine[offset])
                grid[row * columns + column] = match
                visited[row * columns + column] = false
            }
        }

        var found: [(count: Int, minX: Int, minY: Int, maxX: Int, maxY: Int)] = []
        for start in 0..<grid.count where grid[start] && !visited[start] {
            var count = 0
            var minX = Int.max, minY = Int.max, maxX = 0, maxY = 0
            stack.removeAll(keepingCapacity: true)
            stack.append(start)
            visited[start] = true
            while let cell = stack.popLast() {
                let x = cell % columns
                let y = cell / columns
                count += 1
                minX = min(minX, x)
                maxX = max(maxX, x)
                minY = min(minY, y)
                maxY = max(maxY, y)
                if x > 0 { visit(cell - 1) }
                if x < columns - 1 { visit(cell + 1) }
                if y > 0 { visit(cell - columns) }
                if y < rows - 1 { visit(cell + columns) }
            }
            let width = maxX - minX + 1
            let height = maxY - minY + 1
            let aspect = Double(width) / Double(height)
            let filled = Double(count) / Double(width * height)
            guard width >= 6, height >= 4, aspect > 1.1, aspect < 2.4, filled > 0.45 else { continue }
            found.append((count, minX, minY, maxX, maxY))
        }

        let scale = step * 2
        return found.sorted { $0.count > $1.count }.prefix(6).map {
            ($0.minX * scale, $0.minY * scale, ($0.maxX - $0.minX + 1) * scale, ($0.maxY - $0.minY + 1) * scale)
        }
    }

    /// The character's body located to two pixels: its left, right and top
    /// edges. The row through its arms and the column through its middle are
    /// solid body colour, so each edge is where that colour stops.
    func edges(of coarse: (x: Int, y: Int, width: Int, height: Int), in buffer: CVPixelBuffer) -> (left: Int, right: Int, top: Int)? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard
            let lumaBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 0),
            let chromaBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)
        else { return nil }
        let lumaRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let chromaRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
        let chromaWidth = CVPixelBufferGetWidthOfPlane(buffer, 1)
        let chromaHeight = CVPixelBufferGetHeightOfPlane(buffer, 1)
        let lumaPointer = lumaBase.assumingMemoryBound(to: UInt8.self)
        let chromaPointer = chromaBase.assumingMemoryBound(to: UInt8.self)

        func isBody(_ column: Int, _ row: Int) -> Bool {
            guard column >= 0, row >= 0, column < chromaWidth, row < chromaHeight else { return false }
            let sample = chromaPointer + row * chromaRow + column * 2
            return cb.contains(sample[0]) && cr.contains(sample[1]) && luma.contains(lumaPointer[row * 2 * lumaRow + column * 2])
        }

        let middle = (coarse.x + coarse.width / 2) / 2
        let armRow = (coarse.y + coarse.height * 4 / 9) / 2
        guard isBody(middle, armRow) else { return nil }
        var left = middle
        while isBody(left - 1, armRow) { left -= 1 }
        var right = middle
        while isBody(right + 1, armRow) { right += 1 }
        let bodyMiddle = (left + right + 1) / 2
        var top = armRow
        while isBody(bodyMiddle, top - 1) { top -= 1 }
        return (left * 2, (right + 1) * 2, top * 2)
    }

        /// Whether the body with these edges sits on the character's cream tile:
    /// above its head, beside each arm and between its legs. Other orange
    /// things on the screen don't.
    func isOnTile(_ edges: (left: Int, right: Int, top: Int), in buffer: CVPixelBuffer) -> Bool {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard
            let lumaBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 0),
            let chromaBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)
        else { return false }
        let lumaRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let chromaRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let lumaPointer = lumaBase.assumingMemoryBound(to: UInt8.self)
        let chromaPointer = chromaBase.assumingMemoryBound(to: UInt8.self)

        func isCream(_ x: Int, _ y: Int) -> Bool {
            guard x >= 0, y >= 0, x < width, y < height else { return false }
            let sample = chromaPointer + (y / 2) * chromaRow + (x / 2) * 2
            return lumaPointer[y * lumaRow + x] >= 225 && abs(Int(sample[0]) - 126) <= 7 && abs(Int(sample[1]) - 129) <= 7
        }

        let cell = Double(edges.right - edges.left) / 14
        let middle = (edges.left + edges.right) / 2
        let armRow = edges.top + Int(4 * cell)
        let points = [
            (middle, edges.top - Int(1.5 * cell)),
            (edges.left - Int(1.5 * cell), armRow),
            (edges.right + Int(1.5 * cell), armRow),
            (middle, edges.top + Int(8 * cell)),
        ]
        return points.filter { isCream($0.0, $0.1) }.count >= 3
    }

    /// Share of an area of the display that has this finder's colour.
    func coverage(of area: (x: Int, y: Int, width: Int, height: Int), in buffer: CVPixelBuffer) -> Double {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard
            let lumaBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 0),
            let chromaBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)
        else { return 0 }
        let lumaRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let chromaRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
        let chromaWidth = CVPixelBufferGetWidthOfPlane(buffer, 1)
        let chromaHeight = CVPixelBufferGetHeightOfPlane(buffer, 1)
        let lumaPointer = lumaBase.assumingMemoryBound(to: UInt8.self)
        let chromaPointer = chromaBase.assumingMemoryBound(to: UInt8.self)
        var probes = 0, matches = 0
        var row = max(0, area.y / 2)
        while row < min(chromaHeight, (area.y + area.height) / 2) {
            var column = max(0, area.x / 2)
            while column < min(chromaWidth, (area.x + area.width) / 2) {
                let sample = chromaPointer + row * chromaRow + column * 2
                probes += 1
                if cb.contains(sample[0]), cr.contains(sample[1]), luma.contains(lumaPointer[row * 2 * lumaRow + column * 2]) {
                    matches += 1
                }
                column += 2
            }
            row += 2
        }
        return probes == 0 ? 0 : Double(matches) / Double(probes)
    }

    private mutating func visit(_ cell: Int) {
        guard grid[cell], !visited[cell] else { return }
        visited[cell] = true
        stack.append(cell)
    }
}
