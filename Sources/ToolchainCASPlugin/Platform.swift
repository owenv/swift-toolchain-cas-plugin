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

import Foundation

import func Foundation.free
import func Foundation.strdup

#if canImport(Darwin)
import Darwin
#endif

/// Platform-specific API

/// Copies `str` into a C string for the caller to take ownership of.
///
/// `strdup` allocates with `malloc`, which matters because
/// `llcas_string_dispose` also has to free printed digests, and those come from
/// the C++ side's `malloc`. One allocator has to serve both.
func allocateCString(_ str: String) -> UnsafeMutablePointer<CChar> {
    guard let cString = strdup(str) else {
        fatalError("out of memory copying a string for the CAS plugin API")
    }
    return cString
}

/// Releases a string from ``allocateCString`` or from the C++ side.
func freeCString(_ cString: UnsafeMutablePointer<CChar>) {
    free(cString)
}

/// Copies `source` to `destination`, using a copy-on-write clone where the
/// platform offers one through libc.
func cloneOrCopyFile(from source: String, to destination: String) throws {
    #if canImport(Darwin)
    if clonefile(source, destination, 0) == 0 {
        return
    }
    #endif
    try FileManager.default.copyItem(atPath: source, toPath: destination)
}

/// Hard-links `source` to `destination`, falling back to a copy.
///
/// The link exists so the uploaded file keeps stable `stat` info while the CAS
/// is free to replace the original. A private copy has that property too, so
/// any failure — no hard link support, a different volume, or the source having
/// been replaced already — is served just as well by copying.
func linkOrCopyFile(from source: String, to destination: String) throws {
    do {
        try FileManager.default.linkItem(atPath: source, toPath: destination)
    } catch {
        try FileManager.default.copyItem(atPath: source, toPath: destination)
    }
}
