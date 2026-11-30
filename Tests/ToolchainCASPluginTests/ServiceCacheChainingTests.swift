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
import LLOnDiskCAS
import Testing

@testable import ToolchainCASPlugin

struct ServiceCacheChainingTests {
    private struct Node: Equatable {
        let data: [UInt8]
        let refs: [String]
    }

    /// Every object reachable from `id`, keyed by printed CAS ID.
    private func snapshot(_ id: ObjectID, in db: LLOnDiskCAS) throws -> [String: Node] {
        var out: [String: Node] = [:]
        var stack = [id]
        while let current = stack.popLast() {
            let printed = current.getFullyPrintedID(db: db)
            if out[printed] != nil { continue }
            let obj = try #require(try db.loadObject(current), "missing object \(printed)")
            let refs = Array(obj.refs)
            out[printed] = Node(
                data: obj.copyData(),
                refs: refs.map { $0.getFullyPrintedID(db: db) }
            )
            stack += refs
        }
        return out
    }

    private func assertRoundTrips(
        root: ObjectID,
        in source: LLOnDiskCAS,
        destinationPath: String,
        expectedNodeCount: Int? = nil
    ) throws {
        let loadedRoot = try #require(try source.loadObject(root))
        let packed = try source.unmanaged.makePackedCASObject(from: loadedRoot)

        if let expectedNodeCount {
            let decoded = try ToolchainCasPlugin_PackedCASObject(serializedBytes: packed)
            #expect(
                decoded.nodes.count == expectedNodeCount,
                "shared objects should be packed once, not once per path"
            )
        }

        let fresh = try LLOnDiskCAS(path: destinationPath)
        #expect(!fresh.contains(id: root), "destination should start empty")

        let imported = try fresh.unmanaged.importPackedObject(packed)
        #expect(
            imported.getFullyPrintedID(db: fresh) == root.getFullyPrintedID(db: source),
            "reconstructed root should be the same content address"
        )
        #expect(try snapshot(root, in: source) == snapshot(imported, in: fresh))
    }

    @Test func roundTripsTree() throws {
        try withTemporaryDirectory(prefix: "ServiceCacheChainingTests-" + #function) { tmpDir in
            let db = try LLOnDiskCAS(path: tmpDir + "/a")
            let leaf = try db.store("world".utf8)
            let mid1 = try db.store(refs: [leaf], data: "hello".utf8)
            let mid2 = try db.store(refs: [leaf], data: "something".utf8)
            let root = try db.store(refs: [mid1, mid2], data: [1, 2, 3])

            // leaf is reachable by two paths but is one object.
            try assertRoundTrips(
                root: root,
                in: db,
                destinationPath: tmpDir + "/b",
                expectedNodeCount: 4
            )
        }
    }

    @Test func roundTripsDiamondWithSharedSubtree() throws {
        try withTemporaryDirectory(prefix: "ServiceCacheChainingTests-" + #function) { tmpDir in
            let db = try LLOnDiskCAS(path: tmpDir + "/a")
            let shared = try db.store("shared".utf8)
            let sharedParent = try db.store(refs: [shared], data: "parent".utf8)
            let left = try db.store(refs: [sharedParent], data: "left".utf8)
            let right = try db.store(refs: [sharedParent], data: "right".utf8)
            let root = try db.store(refs: [left, right], data: "root".utf8)

            // root, left, right, sharedParent, shared.
            try assertRoundTrips(
                root: root,
                in: db,
                destinationPath: tmpDir + "/b",
                expectedNodeCount: 5
            )
        }
    }

    /// Both walks are iterative, so depth is not limited by the call stack.
    @Test func roundTripsDeepChain() throws {
        try withTemporaryDirectory(prefix: "ServiceCacheChainingTests-" + #function) { tmpDir in
            let db = try LLOnDiskCAS(path: tmpDir + "/a")
            var current = try db.store("bottom".utf8)
            for level in 0..<500 {
                current = try db.store(refs: [current], data: "level-\(level)".utf8)
            }

            try assertRoundTrips(
                root: current,
                in: db,
                destinationPath: tmpDir + "/b",
                expectedNodeCount: 501
            )
        }
    }

    @Test func roundTripsWideFanOut() throws {
        try withTemporaryDirectory(prefix: "ServiceCacheChainingTests-" + #function) { tmpDir in
            let db = try LLOnDiskCAS(path: tmpDir + "/a")
            let leaves = try (0..<200).map { try db.store("leaf-\($0)".utf8) }
            let root = try db.store(refs: leaves, data: "root".utf8)

            try assertRoundTrips(
                root: root,
                in: db,
                destinationPath: tmpDir + "/b",
                expectedNodeCount: 201
            )
        }
    }

    @Test func roundTripsSingleNode() throws {
        try withTemporaryDirectory(prefix: "ServiceCacheChainingTests-" + #function) { tmpDir in
            let db = try LLOnDiskCAS(path: tmpDir + "/a")
            let root = try db.store("alone".utf8)

            try assertRoundTrips(
                root: root,
                in: db,
                destinationPath: tmpDir + "/b",
                expectedNodeCount: 1
            )
        }
    }

    @Test func roundTripsEmptyData() throws {
        try withTemporaryDirectory(prefix: "ServiceCacheChainingTests-" + #function) { tmpDir in
            let db = try LLOnDiskCAS(path: tmpDir + "/a")
            let emptyLeaf = try db.store([UInt8]())
            let root = try db.store(refs: [emptyLeaf], data: [UInt8]())

            try assertRoundTrips(
                root: root,
                in: db,
                destinationPath: tmpDir + "/b",
                expectedNodeCount: 2
            )
            let fresh = try LLOnDiskCAS(path: tmpDir + "/b")
            #expect(try #require(try fresh.loadObject(root)).copyData() == [])
        }
    }

    @Test func roundTripsLargeData() throws {
        try withTemporaryDirectory(prefix: "ServiceCacheChainingTests-" + #function) { tmpDir in
            let db = try LLOnDiskCAS(path: tmpDir + "/a")
            let big = [UInt8](repeating: 0xAB, count: 1 << 20)
            let leaf = try db.store(big)
            let root = try db.store(refs: [leaf], data: "root".utf8)

            try assertRoundTrips(
                root: root,
                in: db,
                destinationPath: tmpDir + "/b",
                expectedNodeCount: 2
            )
        }
    }

    @Test func importRejectsMalformedPackedObject() throws {
        try withTemporaryDirectory(prefix: "ServiceCacheChainingTests-" + #function) { tmpDir in
            let db = try LLOnDiskCAS(path: tmpDir + "/a")
            // Not a valid serialized `PackedCASObject`.
            let garbage = Data([0xFF, 0xFF, 0xFF, 0xFF, 0x7F])
            #expect(throws: (any Error).self) { try db.unmanaged.importPackedObject(garbage) }
        }
    }
}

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
