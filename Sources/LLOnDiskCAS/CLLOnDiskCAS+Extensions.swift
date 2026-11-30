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

internal import CLLOnDiskCAS
import Foundation

extension llondiskcas_digest_ref_t {
    init(_ buf: UnsafeBufferPointer<UInt8>) {
        self.init(data: buf.baseAddress!, size: buf.count)
    }

    var buffer: UnsafeBufferPointer<UInt8> {
        return UnsafeBufferPointer(start: self.data, count: self.size)
    }
}

extension llondiskcas_data_t {
    init(_ buf: UnsafeRawBufferPointer) {
        self.init(data: buf.baseAddress, size: buf.count)
    }

    var buffer: UnsafeRawBufferPointer {
        return UnsafeRawBufferPointer(start: self.data, count: self.size)
    }
}
