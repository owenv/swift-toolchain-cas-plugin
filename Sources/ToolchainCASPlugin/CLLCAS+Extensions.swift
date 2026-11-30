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

import LLOnDiskCAS
import ToolchainCASPlugin_CAPI

extension llcas_digest_t {
    public init(_ buf: UnsafeBufferPointer<UInt8>) {
        self.init(data: buf.baseAddress!, size: buf.count)
    }

    public var buffer: UnsafeBufferPointer<UInt8> {
        return UnsafeBufferPointer(start: self.data, count: self.size)
    }
}

extension llcas_data_t {
    public init(_ buf: UnsafeRawBufferPointer) {
        self.init(data: buf.baseAddress!, size: buf.count)
    }

    public init(_ buf: UnsafeBufferPointer<UInt8>) {
        self.init(UnsafeRawBufferPointer(buf))
    }

    public var buffer: UnsafeRawBufferPointer {
        return UnsafeRawBufferPointer(start: self.data, count: self.size)
    }
}

extension ObjectID {
    init(_ c_id: llcas_objectid_t) {
        self.init(opaque: c_id.opaque)
    }
}

extension llcas_objectid_t {
    init(_ id: ObjectID) {
        self.init(opaque: id.opaque)
    }
}

extension llcas_loaded_object_t {
    init(_ obj: LoadedObject) {
        self.init(opaque: obj.opaque)
    }
}

extension llcas_validation_result_t {
    init(_ result: ValidationResult) {
        switch result {
        case .valid:
            self = LLCAS_VALIDATION_RESULT_VALID
        case .recovered:
            self = LLCAS_VALIDATION_RESULT_RECOVERED
        case .skipped:
            self = LLCAS_VALIDATION_RESULT_SKIPPED
        }
    }
}
