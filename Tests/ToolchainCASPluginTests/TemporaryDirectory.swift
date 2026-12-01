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

@discardableResult
func withTemporaryDirectory<Result>(
    prefix: String = "TemporaryDirectory",
    removeTreeOnDeinit: Bool = true,
    _ body: (String) throws -> Result
) throws -> Result {
    let tmpDir = NSTemporaryDirectory().appending("\(prefix)-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(atPath: tmpDir, withIntermediateDirectories: true, attributes: nil)

    defer {
        if removeTreeOnDeinit {
            _ = try? FileManager.default.removeItem(atPath: tmpDir)
        }
    }
    return try body(tmpDir)
}
