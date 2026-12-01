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

#if GRPCSupport

import Foundation
import LLOnDiskCAS
import Testing

@testable import ToolchainCASPlugin

struct UnmaterializedServiceIDTests {
    private func roundTrip(_ id: UnmaterializedServiceID) -> UnmaterializedServiceID {
        var bytes = id.serializedData
        return bytes.withUnsafeMutableBytes { buf in
            UnmaterializedServiceID(onDiskID: id.onDiskID, serializedData: UnsafeRawBufferPointer(buf))
        }
    }

    @Test func roundTripsEveryFlagCombination() throws {
        let onDiskID = ObjectID(opaque: 0xABCD)
        let serviceID = Data([9, 8, 7, 6])

        for isPacked in [false, true] {
            for byFile in [false, true] {
                let original = UnmaterializedServiceID(
                    onDiskID: onDiskID,
                    serviceID: serviceID,
                    isPackedObject: isPacked,
                    transferByFile: byFile
                )
                let decoded = roundTrip(original)
                #expect(decoded.serviceID == serviceID, "isPacked=\(isPacked) byFile=\(byFile)")
                #expect(decoded.isPackedObject == isPacked, "isPacked=\(isPacked) byFile=\(byFile)")
                #expect(decoded.transferByFile == byFile, "isPacked=\(isPacked) byFile=\(byFile)")
                #expect(decoded.onDiskID == onDiskID)
            }
        }
    }

    @Test func encodingIsFlagByteThenServiceID() throws {
        let serviceID = Data([0xDE, 0xAD, 0xBE, 0xEF])

        func flagByte(isPacked: Bool, byFile: Bool) -> UInt8 {
            UnmaterializedServiceID(
                onDiskID: ObjectID(opaque: 1),
                serviceID: serviceID,
                isPackedObject: isPacked,
                transferByFile: byFile
            ).serializedData[0]
        }

        #expect(flagByte(isPacked: false, byFile: false) == 0)
        #expect(flagByte(isPacked: true, byFile: false) == 1)
        #expect(flagByte(isPacked: false, byFile: true) == 2)
        #expect(flagByte(isPacked: true, byFile: true) == 3)

        let encoded = UnmaterializedServiceID(
            onDiskID: ObjectID(opaque: 1),
            serviceID: serviceID,
            isPackedObject: false,
            transferByFile: false
        ).serializedData
        #expect(encoded.count == 1 + serviceID.count)
        #expect(Array(encoded.dropFirst()) == Array(serviceID))
    }

    @Test func roundTripsFullSizeDigest() throws {
        let serviceID = Data((0..<65).map { UInt8($0) })
        let decoded = roundTrip(
            UnmaterializedServiceID(
                onDiskID: ObjectID(opaque: 42),
                serviceID: serviceID,
                isPackedObject: true,
                transferByFile: true
            )
        )
        #expect(decoded.serviceID == serviceID)
        #expect(decoded.serviceID.count == 65)
    }

    @Test func roundTripsEmptyServiceID() throws {
        let decoded = roundTrip(
            UnmaterializedServiceID(
                onDiskID: ObjectID(opaque: 7),
                serviceID: Data(),
                isPackedObject: false,
                transferByFile: true
            )
        )
        #expect(decoded.serviceID == Data())
        #expect(!decoded.isPackedObject)
        #expect(decoded.transferByFile)
    }
}

#endif  // GRPCSupport
