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

struct LLOnDiskCASTests {
    @Test func creationError() throws {
        try withTemporaryDirectory(prefix: "LLOnDiskCASTests-" + #function) { tmpDir in
            // A path under a regular file can't be created even when running as
            // root (e.g. in a Linux container).
            let file = tmpDir + "/file"
            try Data().write(to: URL(fileURLWithPath: file))
            #expect(throws: (any Error).self) { try LLOnDiskCAS(path: file + "/cas") }
        }
    }

    @Test func store() throws {
        try withTemporaryDirectory(prefix: "LLOnDiskCASTests-" + #function, removeTreeOnDeinit: true) { tmpDir in
            let db = try LLOnDiskCAS(path: tmpDir)

            let ref1 = try db.store([1, 2, 3])
            let obj1 = try #require(try db.loadObject(ref1))
            let printId1 = "0~z5T21gVlfpDFQ7DJGQcM2q9yCcXh6lisuPNWj6IRQmjcmsO6_hKvJ30ob859xZt8DDSJc8Tp2svnlIXlasKnAg=="
            let digest1 = try db.parseDigest(printId1)
            #expect(Array(ref1.getDigest(db: db)) == digest1)
            #expect(try db.objectID(forDigest: digest1) == ref1)
            #expect(ref1.getFullyPrintedID(db: db) == printId1)
            #expect(obj1.data.count == 3)
            #expect(obj1.refs.count == 0)
            #expect(obj1.copyData() == [1, 2, 3])
            #expect(db.contains(id: ref1))

            let printId2 = "0~W_WasrLrqY2YnfjNDPBSGjGBvXQXISct7uIClGJ0SPW2kRQFoV8SQ6GR_kIHez_Etdu5xmsWFYyHeXhtsZpzlA=="
            let digest2 = try db.parseDigest(printId2)
            let id2 = try db.objectID(forDigest: digest2)
            #expect(!db.contains(id: id2))

            let ref2 = try db.store(refs: [ref1], data: [4, 5, 6])
            let obj2 = try #require(try db.loadObject(ref2))
            #expect(ref2 == id2)
            #expect(Array(ref2.getDigest(db: db)) == digest2)
            #expect(ref2.getFullyPrintedID(db: db) == printId2)
            #expect(obj2.data.count == 3)
            #expect(Array(obj2.refs) == [ref1])
            #expect(obj2.copyData() == [4, 5, 6])
            #expect(db.contains(id: ref2))

            #expect(try db.cacheGet(key: ref1) == nil)
            try db.cachePut(key: ref1, value: ref2)
            #expect(try db.cacheGet(key: ref1) == ref2)
            #expect(try db.cacheLoad(key: ref1) == obj2)
        }
    }

    @Test func storeFile() throws {
        try withTemporaryDirectory(prefix: "LLOnDiskCASTests-" + #function, removeTreeOnDeinit: true) { tmpDir in
            let filePath = tmpDir + "/somefile.txt"
            var chunk: String = ""
            for i in 1...200 {
                chunk += String(UnicodeScalar(i)!)
            }
            var buffer: String = ""
            for _ in 0..<1000 {
                buffer += chunk
            }
            try buffer.write(toFile: filePath, atomically: true, encoding: .utf8)

            let db = try LLOnDiskCAS(path: tmpDir + "/cas")
            let id1 = try db.storeFile(filePath: filePath)
            let id2 = try db.store(buffer.utf8)
            #expect(id1 == id2)
        }
    }

    // MARK: Content addressing

    @Test func storeIsContentAddressed() throws {
        try withTemporaryDirectory(prefix: "LLOnDiskCASTests-" + #function) { tmpDir in
            let db = try LLOnDiskCAS(path: tmpDir)

            #expect(try db.store("same".utf8) == db.store("same".utf8))
            #expect(try db.store("a".utf8) != db.store("b".utf8))

            // Refs are part of the identity, not just the data.
            let ref = try db.store("ref".utf8)
            let other = try db.store("other".utf8)
            #expect(
                try db.store(refs: [ref], data: "d".utf8) != db.store("d".utf8)
            )
            #expect(
                try db.store(refs: [ref], data: "d".utf8) != db.store(refs: [other], data: "d".utf8)
            )
            // Ref order is part of the identity too.
            #expect(
                try db.store(refs: [ref, other], data: "d".utf8) != db.store(refs: [other, ref], data: "d".utf8)
            )
        }
    }

    @Test func emptyObject() throws {
        try withTemporaryDirectory(prefix: "LLOnDiskCASTests-" + #function) { tmpDir in
            let db = try LLOnDiskCAS(path: tmpDir)
            let id = try db.store([UInt8]())
            let obj = try #require(try db.loadObject(id))
            #expect(obj.data.count == 0)
            #expect(obj.refs.count == 0)
            #expect(obj.copyData() == [])
            #expect(db.contains(id: id))
        }
    }

    /// The digest an object *would* have, used to derive association keys.
    @Test func digestForObjectMatchesStoreWithoutStoring() throws {
        try withTemporaryDirectory(prefix: "LLOnDiskCASTests-" + #function) { tmpDir in
            let db = try LLOnDiskCAS(path: tmpDir)
            let ref = try db.store("ref".utf8)

            let predicted = db.unmanaged.withDigestForObject(refs: [ref], data: "body".utf8) {
                Array($0)
            }
            let predictedID = try db.objectID(forDigest: predicted)
            #expect(!db.contains(id: predictedID), "computing a digest must not store")

            let stored = try db.store(refs: [ref], data: "body".utf8)
            #expect(stored == predictedID)
            #expect(Array(stored.getDigest(db: db)) == predicted)
            #expect(db.contains(id: stored))
        }
    }

    // MARK: Digest printing and parsing

    @Test func digestRoundTrips() throws {
        try withTemporaryDirectory(prefix: "LLOnDiskCASTests-" + #function) { tmpDir in
            let db = try LLOnDiskCAS(path: tmpDir)
            let id = try db.store("round trip".utf8)

            let printed = id.getFullyPrintedID(db: db)
            #expect(printed.hasPrefix("0~"), "unexpected printed form \(printed)")

            let digest = try db.parseDigest(printed)
            #expect(digest.count == UnmanagedLLOnDiskCAS.digestSize)
            #expect(digest.count == 65)
            #expect(digest[0] == 0, "leading byte is the kind tag")
            #expect(try db.printDigest(digest) == printed)
            #expect(try db.objectID(forDigest: digest) == id)
        }
    }

    @Test func printedDigestIsURLSafe() throws {
        try withTemporaryDirectory(prefix: "LLOnDiskCASTests-" + #function) { tmpDir in
            let db = try LLOnDiskCAS(path: tmpDir)
            for i in 0..<64 {
                let printed = try db.store("payload-\(i)".utf8).getFullyPrintedID(db: db)
                #expect(!printed.dropFirst(2).contains("+"), Comment(rawValue: printed))
                #expect(!printed.dropFirst(2).contains("/"), Comment(rawValue: printed))
            }
        }
    }

    @Test func parseDigestRejectsMalformedInput() throws {
        try withTemporaryDirectory(prefix: "LLOnDiskCASTests-" + #function) { tmpDir in
            let db = try LLOnDiskCAS(path: tmpDir)
            let valid = try db.store("valid".utf8).getFullyPrintedID(db: db)
            let body = String(valid.dropFirst(2))

            // Wrong kind tag.
            #expect(throws: (any Error).self) { try db.parseDigest("1~" + body) }
            // Missing the '~' separator.
            #expect(throws: (any Error).self) { try db.parseDigest("0" + body) }
            // Empty, and tag-only.
            #expect(throws: (any Error).self) { try db.parseDigest("") }
            #expect(throws: (any Error).self) { try db.parseDigest("0~") }
            // Decodes, but not to a 64-byte hash.
            #expect(throws: (any Error).self) { try db.parseDigest("0~AAAA") }
            // Truncated payload.
            #expect(throws: (any Error).self) { try db.parseDigest("0~" + String(body.dropLast(4))) }
            // Not base64 at all.
            #expect(throws: (any Error).self) { try db.parseDigest("0~" + String(repeating: "!", count: 88)) }

            // The valid one still parses, so the failures above are about the input.
            _ = try db.parseDigest(valid)
        }
    }

    // MARK: Action cache

    @Test func actionCacheRoundTripsWithDigestKeys() throws {
        try withTemporaryDirectory(prefix: "LLOnDiskCASTests-" + #function) { tmpDir in
            let db = try LLOnDiskCAS(path: tmpDir)
            let keyObj = try db.store("key".utf8)
            let value = try db.store("value".utf8)

            #expect(try db.cacheGet(key: keyObj) == nil)
            #expect(try db.cacheLoad(key: keyObj) == nil)

            try db.cachePut(key: keyObj, value: value)
            #expect(try db.cacheGet(key: keyObj) == value)
            #expect(try #require(try db.cacheLoad(key: keyObj)).copyData() == Array("value".utf8))

            // A different key is unaffected.
            let otherKey = try db.store("other-key".utf8)
            #expect(try db.cacheGet(key: otherKey) == nil)
        }
    }

    /// How the plugin records on-disk-to-service ID associations.
    @Test func actionCacheStoresRawByteValues() throws {
        try withTemporaryDirectory(prefix: "LLOnDiskCASTests-" + #function) { tmpDir in
            let db = try LLOnDiskCAS(path: tmpDir)
            let payload: [UInt8] = [1, 0, 255, 128, 7]

            let stored: ObjectID = try db.unmanaged.withDigestForObject(
                refs: [],
                data: "association".utf8
            ) { key in
                #expect(try db.unmanaged.cacheGet(key: key) == nil)
                try db.unmanaged.cachePut(key: key, value: payload)
                return try #require(try db.unmanaged.cacheGet(key: key))
            }
            #expect(try #require(try db.loadObject(stored)).copyData() == payload)
        }
    }

    /// Concurrent compiles race to cache the same result.
    @Test func actionCachePutIsIdempotent() throws {
        try withTemporaryDirectory(prefix: "LLOnDiskCASTests-" + #function) { tmpDir in
            let db = try LLOnDiskCAS(path: tmpDir)
            let key = try db.store("key".utf8)
            let value = try db.store("value".utf8)

            try db.cachePut(key: key, value: value)
            try db.cachePut(key: key, value: value)
            #expect(try db.cacheGet(key: key) == value)
        }
    }

    // MARK: Persistence

    @Test func dataSurvivesReopen() throws {
        try withTemporaryDirectory(prefix: "LLOnDiskCASTests-" + #function) { tmpDir in
            let path = tmpDir + "/cas"
            let printedID: String
            let printedKey: String
            do {
                let db = try LLOnDiskCAS(path: path)
                let ref = try db.store("leaf".utf8)
                let root = try db.store(refs: [ref], data: "root".utf8)
                try db.cachePut(key: ref, value: root)
                printedID = root.getFullyPrintedID(db: db)
                printedKey = ref.getFullyPrintedID(db: db)
            }

            let reopened = try LLOnDiskCAS(path: path)
            let root = try reopened.objectID(forDigest: reopened.parseDigest(printedID))
            let ref = try reopened.objectID(forDigest: reopened.parseDigest(printedKey))
            #expect(reopened.contains(id: root))
            let obj = try #require(try reopened.loadObject(root))
            #expect(obj.copyData() == Array("root".utf8))
            #expect(Array(obj.refs) == [ref])
            #expect(try reopened.cacheGet(key: ref) == root)
        }
    }

    // MARK: Size accounting

    @Test func onDiskSizeAndPrune() throws {
        try withTemporaryDirectory(prefix: "LLOnDiskCASTests-" + #function) { tmpDir in
            let db = try LLOnDiskCAS(path: tmpDir)
            #expect(db.unmanaged.onDiskSize > 0, "an open database occupies space")

            for i in 0..<64 {
                _ = try db.store([UInt8](repeating: UInt8(i % 256), count: 4096))
            }
            let populated = db.unmanaged.onDiskSize
            #expect(populated > 0)

            // Both are advisory; only that they succeed is checked.
            db.unmanaged.setOnDiskSizeLimit(1 << 30)
            try db.unmanaged.pruneOnDiskData()
            _ = try db.store("still works".utf8)
        }
    }

    // MARK: Validation

    @Test func validate() throws {
        try withTemporaryDirectory(prefix: "LLOnDiskCASTests-" + #function) { tmpDir in
            let db = try LLOnDiskCAS(path: tmpDir + "/cas")
            let ref = try db.store("leaf".utf8)
            let root = try db.store(refs: [ref], data: "root".utf8)
            _ = try db.store([UInt8](repeating: 0x5A, count: 100_000))
            try db.cachePut(key: ref, value: root)

            try db.unmanaged.validate(checkHash: false)
            try db.unmanaged.validate(checkHash: true)
            try db.unmanaged.validateActionCache()
        }
    }

    @Test func validateIfNeededAndRecover() throws {
        try withTemporaryDirectory(prefix: "LLOnDiskCASTests-" + #function) { tmpDir in
            let path = tmpDir + "/cas"
            let printedID: String
            do {
                let db = try LLOnDiskCAS(path: path)
                printedID = try db.store("data".utf8).getFullyPrintedID(db: db)
            }

            func validate(force: Bool) throws -> ValidationResult {
                return try UnmanagedLLOnDiskCAS.validateIfNeeded(path: path, checkHash: true, force: force)
            }

            #expect(try validate(force: false) == .valid)
            #expect(try validate(force: false) == .skipped, "already validated during this boot")
            #expect(try validate(force: true) == .valid)
            #expect(
                try UnmanagedLLOnDiskCAS.recoverOnDiskData(path: path) == .skipped,
                "the last validation succeeded"
            )

            // Corrupt the data so that validation fails and recovery is needed.
            let dataFile = try #require(
                FileManager.default.subpathsOfDirectory(atPath: path).first { $0.hasSuffix("/data.v1") }
            )
            try FileManager.default.removeItem(atPath: path + "/" + dataFile)
            #expect(throws: (any Error).self) { try validate(force: true) }
            #expect(try UnmanagedLLOnDiskCAS.recoverOnDiskData(path: path) == .recovered)
            #expect(try UnmanagedLLOnDiskCAS.recoverOnDiskData(path: path) == .skipped)
            #expect(try validate(force: false) == .skipped, "recovery counts as validation for this boot")

            // The recovered CAS is usable, and the invalid data is gone.
            let db = try LLOnDiskCAS(path: path)
            let id = try db.objectID(forDigest: db.parseDigest(printedID))
            #expect(!db.contains(id: id))
            _ = try db.store("data".utf8)
        }
    }

    // MARK: Exporting

    @Test func exportDataToFile() throws {
        try withTemporaryDirectory(prefix: "LLOnDiskCASTests-" + #function) { tmpDir in
            let db = try LLOnDiskCAS(path: tmpDir + "/cas")
            let payload = [UInt8](repeating: 0x5A, count: 100_000)
            let obj = try #require(db.loadObject(try db.store(payload)))

            let exported = tmpDir + "/exported.bin"
            try obj.exportDataToFile(filePath: exported)
            #expect(Array(try Data(contentsOf: URL(fileURLWithPath: exported))) == payload)
        }
    }

    @Test func exportToUnwritablePathThrows() throws {
        try withTemporaryDirectory(prefix: "LLOnDiskCASTests-" + #function) { tmpDir in
            let db = try LLOnDiskCAS(path: tmpDir + "/cas")
            let obj = try #require(db.loadObject(try db.store("data".utf8)))
            #expect(throws: (any Error).self) { try obj.exportDataToFile(filePath: "/^nope/out.bin") }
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
