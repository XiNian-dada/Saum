import Foundation
import zlib

/// QQ's published lyric responses carry a hexadecimal QRC payload containing a zlib stream.
/// The format-specific substitution tables and key schedule follow WXRIW/QQMusicDecoder (MIT).
/// https://github.com/WXRIW/QQMusicDecoder/tree/0e1494194523dd885405812a91ee9b9702bfb30c
/*
MIT License

Copyright (c) 2023 WXRIW

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
*/
package enum QQLyricPayload {
    private static let substitutions: [[UInt8]] = [
        [
            14, 4, 13, 1, 2, 15, 11, 8, 3, 10, 6, 12, 5, 9, 0, 7,
            0, 15, 7, 4, 14, 2, 13, 1, 10, 6, 12, 11, 9, 5, 3, 8,
            4, 1, 14, 8, 13, 6, 2, 11, 15, 12, 9, 7, 3, 10, 5, 0,
            15, 12, 8, 2, 4, 9, 1, 7, 5, 11, 3, 14, 10, 0, 6, 13,
        ],
        [
            15, 1, 8, 14, 6, 11, 3, 4, 9, 7, 2, 13, 12, 0, 5, 10,
            3, 13, 4, 7, 15, 2, 8, 15, 12, 0, 1, 10, 6, 9, 11, 5,
            0, 14, 7, 11, 10, 4, 13, 1, 5, 8, 12, 6, 9, 3, 2, 15,
            13, 8, 10, 1, 3, 15, 4, 2, 11, 6, 7, 12, 0, 5, 14, 9,
        ],
        [
            10, 0, 9, 14, 6, 3, 15, 5, 1, 13, 12, 7, 11, 4, 2, 8,
            13, 7, 0, 9, 3, 4, 6, 10, 2, 8, 5, 14, 12, 11, 15, 1,
            13, 6, 4, 9, 8, 15, 3, 0, 11, 1, 2, 12, 5, 10, 14, 7,
            1, 10, 13, 0, 6, 9, 8, 7, 4, 15, 14, 3, 11, 5, 2, 12,
        ],
        [
            7, 13, 14, 3, 0, 6, 9, 10, 1, 2, 8, 5, 11, 12, 4, 15,
            13, 8, 11, 5, 6, 15, 0, 3, 4, 7, 2, 12, 1, 10, 14, 9,
            10, 6, 9, 0, 12, 11, 7, 13, 15, 1, 3, 14, 5, 2, 8, 4,
            3, 15, 0, 6, 10, 10, 13, 8, 9, 4, 5, 11, 12, 7, 2, 14,
        ],
        [
            2, 12, 4, 1, 7, 10, 11, 6, 8, 5, 3, 15, 13, 0, 14, 9,
            14, 11, 2, 12, 4, 7, 13, 1, 5, 0, 15, 10, 3, 9, 8, 6,
            4, 2, 1, 11, 10, 13, 7, 8, 15, 9, 12, 5, 6, 3, 0, 14,
            11, 8, 12, 7, 1, 14, 2, 13, 6, 15, 0, 9, 10, 4, 5, 3,
        ],
        [
            12, 1, 10, 15, 9, 2, 6, 8, 0, 13, 3, 4, 14, 7, 5, 11,
            10, 15, 4, 2, 7, 12, 9, 5, 6, 1, 13, 14, 0, 11, 3, 8,
            9, 14, 15, 5, 2, 8, 12, 3, 7, 0, 4, 10, 1, 13, 11, 6,
            4, 3, 2, 12, 9, 5, 15, 10, 11, 14, 1, 7, 6, 0, 8, 13,
        ],
        [
            4, 11, 2, 14, 15, 0, 8, 13, 3, 12, 9, 7, 5, 10, 6, 1,
            13, 0, 11, 7, 4, 9, 1, 10, 14, 3, 5, 12, 2, 15, 8, 6,
            1, 4, 11, 13, 12, 3, 7, 14, 10, 15, 6, 8, 0, 5, 9, 2,
            6, 11, 13, 8, 1, 4, 10, 7, 9, 5, 0, 15, 14, 2, 3, 12,
        ],
        [
            13, 2, 8, 4, 6, 15, 11, 1, 10, 9, 3, 14, 5, 0, 12, 7,
            1, 15, 13, 8, 10, 3, 7, 4, 12, 5, 6, 11, 0, 14, 9, 2,
            7, 11, 4, 1, 9, 12, 14, 2, 0, 6, 10, 13, 15, 3, 5, 8,
            2, 1, 14, 7, 4, 10, 8, 13, 15, 12, 9, 0, 3, 5, 6, 11,
        ],
    ]

    // Standard DES bit numbering (MSB first), with QQ's little-endian 32-bit storage and S-box values.
    private static let initial = (0..<64).map { bit in [58, 60, 62, 64, 57, 59, 61, 63][bit / 8] - 8 * (bit % 8) }
    private static let final = (1...64).map { initial.firstIndex(of: $0)! + 1 }
    private static let expansion = (0..<48).map { (($0 / 6 * 4 + $0 % 6 + 31) % 32) + 1 }
    private static let permutation = [16, 7, 20, 21, 29, 12, 28, 17, 1, 15, 23, 26, 5, 18, 31, 10,
                                      2, 8, 24, 14, 32, 27, 3, 9, 19, 13, 30, 6, 22, 11, 4, 25]

    private static func permute(_ bits: UInt64, width: Int, order: [Int]) -> UInt64 {
        order.reduce(0) { ($0 << 1) | ((bits >> (width - $1)) & 1) }
    }

    private static func block(_ bytes: ArraySlice<UInt8>) -> UInt64 {
        var value: UInt64 = 0
        for half in [bytes.prefix(4), bytes.suffix(4)] {
            for byte in half.reversed() { value = (value << 8) | UInt64(byte) }
        }
        return value
    }

    private static func subkeys(_ bytes: [UInt8]) -> [UInt64] {
        let selection = [57,49,41,33,25,17,9,1,58,50,42,34,26,18,10,2,59,51,43,35,27,19,11,3,60,52,44,36,
                         63,55,47,39,31,23,15,7,62,54,46,38,30,22,14,6,61,53,45,37,29,21,13,5,28,20,12,4]
        let compression = [14,17,11,24,1,5,3,28,15,6,21,10,23,19,12,4,26,8,16,7,27,20,13,2,
                           42,53,32,38,48,56,31,41,52,46,34,49,45,50,40,57,35,54,47,43,51,37,30,33]
        // QQ indexes the second 28-bit half relative to bit 27 in its padded 32-bit representation.
        let selected = permute(block(bytes[...]), width: 64, order: selection)
        let mask: UInt64 = 0x0fff_ffff
        var left = selected >> 28, right = selected & mask
        return [1,1,2,2,2,2,2,2,1,2,2,2,2,2,2,1].map { shift in
            left = ((left << shift) | (left >> (28 - shift))) & mask
            right = ((right << shift) | (right >> (28 - shift))) & mask
            // Bit 28 (zero-based) of the padded low half is zero.
            return compression.reduce(0) { partial, pos in
                (partial << 1) | (pos <= 28 ? (left >> (28 - pos)) & 1 : ((right << 4) >> (60 - pos)) & 1)
            }
        }
    }

    private static let rounds: [[UInt64]] = {
        // Fixed byte sequences are part of the QRC file format.
        [Array(subkeys(Array("!@#)(NHL".utf8)).reversed()), subkeys(Array("123ZXC!@".utf8)),
         Array(subkeys(Array("!@#)(*$%".utf8)).reversed())]
    }()

    private static let roundBoxes: [[UInt64]] = (0..<8).map { box in
        (0..<64).map { input in
            let index = (input & 32) | ((input & 1) << 4) | ((input >> 1) & 15)
            return permute(UInt64(substitutions[box][index]) << (28 - box * 4), width: 32, order: permutation)
        }
    }

    package static func decode(_ hex: String) -> String? {
        let count = hex.utf8.count
        guard count > 0, count <= 256 * 1024, count.isMultiple(of: 16) else { return nil }
        func nibble(_ b: UInt8) -> UInt8? {
            switch b {
            case 48...57: return b - 48
            case 65...70: return b - 55
            case 97...102: return b - 87
            default: return nil
            }
        }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(count / 2)
        var input = hex.utf8.makeIterator()
        while let high = input.next(), let low = input.next() {
            guard let h = nibble(high), let l = nibble(low) else { return nil }
            bytes.append((h << 4) | l)
        }
        for i in stride(from: 0, to: bytes.count, by: 8) {
            if i.isMultiple(of: 2048), Task.isCancelled { return nil }
            var state = permute(block(bytes[i..<i + 8]), width: 64, order: initial)
            for keys in rounds {
                var left = state >> 32, right = state & 0xffff_ffff
                for key in keys {
                    let expanded = permute(right, width: 32, order: expansion) ^ key
                    var mixed: UInt64 = 0
                    for box in 0..<8 { mixed |= roundBoxes[box][Int((expanded >> (42 - 6 * box)) & 63)] }
                    (left, right) = (right, left ^ mixed)
                }
                state = (right << 32) | left
            }
            let value = permute(state, width: 64, order: final)
            for offset in 0..<8 {
                let shift = (offset < 4 ? 32 : 0) + 8 * (offset % 4)
                bytes[i + offset] = UInt8(truncatingIfNeeded: value >> shift)
            }
        }
        var size = uLongf(512 * 1024)
        var decoded = [UInt8](repeating: 0, count: Int(size))
        guard uncompress(&decoded, &size, bytes, uLong(bytes.count)) == Z_OK else { return nil }
        return String(bytes: decoded.prefix(Int(size)), encoding: .utf8)
    }
}
