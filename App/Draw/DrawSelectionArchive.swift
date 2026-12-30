import Foundation

/// Lossless one-channel attachment inside the drawing document. Travels with
/// copied layers and drafts without leaving an external mask to relink.
/// Each run is [count, value]. Noisy selections fall back to raw coverage.
struct DrawSelectionArchive: Codable, Equatable {
    let packed: Bool
    let data: Data

    init(_ mask: [UInt8]) {
        var runs: [UInt8] = []
        var i = 0
        while i < mask.count {
            guard runs.count + 2 < mask.count else {
                packed = false
                data = Data(mask)
                return
            }
            let value = mask[i], start = i
            let stop = min(i + 255, mask.count)
            repeat { i += 1 } while i < stop && mask[i] == value
            runs.append(UInt8(i - start))
            runs.append(value)
        }
        packed = true
        data = Data(runs)
    }

    static func validCanvas(width: Int, height: Int) -> Bool {
        (1...16384).contains(width) && (1...16384).contains(height) && width * height <= 4096 * 4096
    }

    func decode(width: Int, height: Int) -> [UInt8]? {
        guard Self.validCanvas(width: width, height: height) else { return nil }
        let count = width * height
        guard packed else { return data.count == count ? [UInt8](data) : nil }
        guard data.count <= count, data.count.isMultiple(of: 2) else { return nil }
        var mask: [UInt8] = []
        mask.reserveCapacity(count)
        var i = data.startIndex
        while i < data.endIndex {
            let run = Int(data[i])
            guard run > 0, run <= count - mask.count else { return nil }
            mask.append(contentsOf: repeatElement(data[i + 1], count: run))
            i += 2
        }
        return mask.count == count ? mask : nil
    }
}
