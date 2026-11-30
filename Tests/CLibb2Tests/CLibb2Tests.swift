//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2026 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
// SPDX-License-Identifier: Apache-2.0
//
//===----------------------------------------------------------------------===//

import CLibb2
import Foundation
import Testing

struct CLibb2Tests {
    private func blake2b512(_ input: [UInt8]) -> [UInt8] {
        var state = blake2b_state()
        #expect(blake2b_init(&state, 64) == 0)
        if !input.isEmpty {
            #expect(blake2b_update(&state, input, input.count) == 0)
        }
        var hash = [UInt8](repeating: 0, count: 64)
        #expect(blake2b_final(&state, &hash, 64) == 0)
        return hash
    }

    private func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    @Test func basics() {
        var state = blake2b_state()
        blake2b_init(&state, 64)
        blake2b_update(&state, [UInt8]([1, 2, 3]), 3)

        var hash = [UInt8](repeating: 0, count: 64)
        blake2b_final(&state, &hash, 64)

        #expect(
            hash == [
                207, 148, 246, 214, 5, 101, 126, 144, 197, 67, 176, 201, 25, 7, 12, 218, 175,
                114, 9, 197, 225, 234, 88, 172, 184, 243, 86, 143, 162, 17, 66, 104, 220, 154,
                195, 186, 254, 18, 175, 39, 125, 40, 111, 206, 125, 197, 155, 124, 12, 52, 137,
                115, 196, 233, 218, 203, 231, 148, 133, 229, 106, 194, 167, 2,
            ]
        )
    }

    @Test func knownVectors() {
        #expect(
            hex(blake2b512([]))
                == "786a02f742015903c6c6fd852552d272912f4740e15847618a86e217f71f5419"
                + "d25e1031afee585313896444934eb04b903a685b1448b755d56f701afe9be2ce"
        )
        #expect(
            hex(blake2b512(Array("abc".utf8)))
                == "ba80a53f981c4d0d6a2797b69f12f6e94c212f14685ac4b74b12bb6fdbffa2d1"
                + "7d87c5392aab792dc252d5de4533cc9518d38aa8dbf1925ab92386edd4009923"
        )
    }

    @Test func blockBoundaryVectors() {
        #expect(
            hex(blake2b512((0..<127).map { UInt8($0) }))
                == "b6292669ccd38d5f01caae96ba272c76a879a45743afa0725d83b9ebb26665b7"
                + "31f1848c52f11972b6644f554c064fa90780dbbbf3a89d4fc31f67df3e5857ef"
        )
        #expect(
            hex(blake2b512((0..<128).map { UInt8($0) }))
                == "2319e3789c47e2daa5fe807f61bec2a1a6537fa03f19ff32e87eecbfd64b7e0e"
                + "8ccff439ac333b040f19b0c4ddd11a61e24ac1fe0f10a039806c5dcc0da3d115"
        )
        #expect(
            hex(blake2b512((0..<129).map { UInt8($0 % 256) }))
                == "f59711d44a031d5f97a9413c065d1e614c417ede998590325f49bad2fd444d3e"
                + "4418be19aec4e11449ac1a57207898bc57d76a1bcf3566292c20c683a5c4648f"
        )
        #expect(
            hex(blake2b512([UInt8](repeating: 0xAB, count: 1000)))
                == "0d2cc7e9dc03dd33106f2d5d4bc442e56ebd33ff87a7eeba37bfe9ccc1ed8fc6"
                + "3997c8a418a7698609df80e3c2020cb66effe082210fde0ce11430b659798fb9"
        )
    }

    @Test func incrementalUpdatesMatchSingleUpdate() {
        let input = (0..<5000).map { UInt8($0 % 251) }
        let expected = blake2b512(input)

        for chunkSize in [1, 7, 64, 127, 128, 129, 1024, 4999] {
            var state = blake2b_state()
            #expect(blake2b_init(&state, 64) == 0)
            var offset = 0
            while offset < input.count {
                let end = min(offset + chunkSize, input.count)
                let chunk = Array(input[offset..<end])
                #expect(blake2b_update(&state, chunk, chunk.count) == 0)
                offset = end
            }
            var hash = [UInt8](repeating: 0, count: 64)
            #expect(blake2b_final(&state, &hash, 64) == 0)
            #expect(hash == expected, "chunked by \(chunkSize)")
        }
    }

    /// The CAS hashes objects whose data is empty.
    @Test func emptyUpdatesAreNoOps() {
        let payload = Array("payload".utf8)
        let expected = blake2b512(payload)
        let empty = [UInt8]()

        var state = blake2b_state()
        #expect(blake2b_init(&state, 64) == 0)
        #expect(blake2b_update(&state, empty, 0) == 0)
        #expect(blake2b_update(&state, payload, payload.count) == 0)
        #expect(blake2b_update(&state, empty, 0) == 0)
        var hash = [UInt8](repeating: 0, count: 64)
        #expect(blake2b_final(&state, &hash, 64) == 0)
        #expect(hash == expected)
    }

    @Test func statesAreIndependent() {
        var a = blake2b_state()
        var b = blake2b_state()
        #expect(blake2b_init(&a, 64) == 0)
        #expect(blake2b_init(&b, 64) == 0)

        let first = Array("first".utf8)
        let second = Array("second".utf8)
        #expect(blake2b_update(&a, first, first.count) == 0)
        #expect(blake2b_update(&b, second, second.count) == 0)

        var hashA = [UInt8](repeating: 0, count: 64)
        var hashB = [UInt8](repeating: 0, count: 64)
        #expect(blake2b_final(&a, &hashA, 64) == 0)
        #expect(blake2b_final(&b, &hashB, 64) == 0)

        #expect(hashA == blake2b512(first))
        #expect(hashB == blake2b512(second))
    }
}
