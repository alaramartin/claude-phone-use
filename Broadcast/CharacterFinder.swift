import CoreVideo

/// Finds the character's orange body in a frame of the display.
struct CharacterFinder {
    /// Chroma of the body colour in a video-range frame, with tolerance.
    var cb: ClosedRange<UInt8> = 88...114
    var cr: ClosedRange<UInt8> = 160...192
    var luma: ClosedRange<UInt8> = 100...190

    /// Chroma samples skipped between probes on each axis.
    let step = 4

    private var grid: [Bool] = []
    private var visited: [Bool] = []
    private var stack: [Int] = []

    /// Bounding box in display pixels of the largest character-shaped orange
    /// region, or nil when there is none.
    mutating func find(in buffer: CVPixelBuffer) -> (x: Int, y: Int, width: Int, height: Int)? {
        guard CVPixelBufferGetPlaneCount(buffer) == 2 else { return nil }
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
        let columns = chromaWidth / step
        let rows = chromaHeight / step
        guard columns > 0, rows > 0 else { return nil }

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

        var best: (count: Int, minX: Int, minY: Int, maxX: Int, maxY: Int)?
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
            if best == nil || count > best!.count {
                best = (count, minX, minY, maxX, maxY)
            }
        }

        guard let best else { return nil }
        let scale = step * 2
        return (best.minX * scale, best.minY * scale, (best.maxX - best.minX + 1) * scale, (best.maxY - best.minY + 1) * scale)
    }

    private mutating func visit(_ cell: Int) {
        guard grid[cell], !visited[cell] else { return }
        visited[cell] = true
        stack.append(cell)
    }
}
