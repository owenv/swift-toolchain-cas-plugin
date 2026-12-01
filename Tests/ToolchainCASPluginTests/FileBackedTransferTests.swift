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

struct FileBackedTransferTests {
    private static let fileBackedSize = 64 * 1024
    private static let inlineSize = 1024

    // MARK: Which objects are file-backed

    @Test func smallObjectsAreStoredInline() throws {
        try withTemporaryDirectory(prefix: "FileBackedTransferTests-" + #function) { tmpDir in
            let db = try LLOnDiskCAS(path: tmpDir)
            let payload = [UInt8](repeating: 0x11, count: Self.inlineSize)
            let obj = try #require(db.loadObject(try db.store(payload)))

            let backing = obj.internalFileBackedData
            #expect(backing.filePath == nil, "small objects should not need a file")
            #expect(!backing.isFileNulTerminated)
            #expect(Array(backing.data) == payload)
        }
    }

    @Test func largeObjectsAreFileBackedWithATrailingNul() throws {
        try withTemporaryDirectory(prefix: "FileBackedTransferTests-" + #function) { tmpDir in
            let db = try LLOnDiskCAS(path: tmpDir)
            let payload = [UInt8](repeating: 0x22, count: Self.fileBackedSize)
            let obj = try #require(db.loadObject(try db.store(payload)))

            let backing = obj.internalFileBackedData
            let filePath = try #require(backing.filePath, "large objects should be file-backed")
            #expect(Array(backing.data) == payload)

            let onDisk = Array(try Data(contentsOf: URL(fileURLWithPath: filePath)))
            #expect(backing.isFileNulTerminated)
            #expect(onDisk.count == payload.count + 1, "expected exactly one extra byte")
            #expect(onDisk.last == 0, "the extra byte should be a NUL")
            #expect(Array(onDisk.dropLast()) == payload)
        }
    }

    // MARK: copyAndRemoveNulTermination

    @Test func copyAndRemoveNulTerminationStripsTheTerminator() throws {
        try withTemporaryDirectory(prefix: "FileBackedTransferTests-" + #function) { tmpDir in
            let payload = [UInt8](repeating: 0x33, count: 4096)
            let source = tmpDir + "/source.bin"
            try Data(payload + [0]).write(to: URL(fileURLWithPath: source))

            let copyPath = try copyAndRemoveNulTermination(
                source,
                dirPath: tmpDir,
                newFileSize: payload.count
            )
            defer { try? FileManager.default.removeItem(atPath: copyPath) }

            #expect(copyPath != source)
            #expect(
                Array(try Data(contentsOf: URL(fileURLWithPath: copyPath))) == payload
            )
            // The CAS still owns the original, so it must be untouched.
            #expect(
                Array(try Data(contentsOf: URL(fileURLWithPath: source))) == payload + [0]
            )
        }
    }

    @Test func copyOfFileBackedObjectMatchesItsData() throws {
        try withTemporaryDirectory(prefix: "FileBackedTransferTests-" + #function) { tmpDir in
            let db = try LLOnDiskCAS(path: tmpDir + "/cas")
            let payload = (0..<Self.fileBackedSize).map { UInt8($0 % 256) }
            let obj = try #require(db.loadObject(try db.store(payload)))

            let backing = obj.internalFileBackedData
            let filePath = try #require(backing.filePath)
            #expect(backing.isFileNulTerminated)

            let copyPath = try copyAndRemoveNulTermination(
                filePath,
                dirPath: tmpDir,
                newFileSize: backing.data.count
            )
            defer { try? FileManager.default.removeItem(atPath: copyPath) }
            #expect(
                Array(try Data(contentsOf: URL(fileURLWithPath: copyPath))) == Array(backing.data)
            )
        }
    }

    @Test func copyAndRemoveNulTerminationRejectsAMissingSource() throws {
        try withTemporaryDirectory(prefix: "FileBackedTransferTests-" + #function) { tmpDir in
            #expect(throws: (any Error).self) {
                try copyAndRemoveNulTermination(
                    tmpDir + "/absent.bin",
                    dirPath: tmpDir,
                    newFileSize: 0
                )
            }
        }
    }

    // MARK: copyWithHardLink

    #if !os(Windows)
    @Test func copyWithHardLinkSharesTheInode() throws {
        try withTemporaryDirectory(prefix: "FileBackedTransferTests-" + #function) { tmpDir in
            let payload = [UInt8](repeating: 0x44, count: 2048)
            let source = tmpDir + "/source.bin"
            try Data(payload).write(to: URL(fileURLWithPath: source))

            let linkPath = try copyWithHardLink(source, dirPath: tmpDir)
            defer { try? FileManager.default.removeItem(atPath: linkPath) }

            #expect(linkPath != source)
            #expect(
                Array(try Data(contentsOf: URL(fileURLWithPath: linkPath))) == payload
            )

            let fm = FileManager.default
            let sourceInode = try #require(
                fm.attributesOfItem(atPath: source)[.systemFileNumber] as? Int
            )
            let linkInode = try #require(
                fm.attributesOfItem(atPath: linkPath)[.systemFileNumber] as? Int
            )
            #expect(linkInode == sourceInode, "expected a hard link, not a copy")
        }
    }
    #endif

    @Test func hardLinkSurvivesTheOriginalBeingReplaced() throws {
        try withTemporaryDirectory(prefix: "FileBackedTransferTests-" + #function) { tmpDir in
            let payload = [UInt8](repeating: 0x55, count: 512)
            let source = tmpDir + "/source.bin"
            try Data(payload).write(to: URL(fileURLWithPath: source))

            let linkPath = try copyWithHardLink(source, dirPath: tmpDir)
            defer { try? FileManager.default.removeItem(atPath: linkPath) }

            // Replace the original with different content, as a racing compile would.
            try FileManager.default.removeItem(atPath: source)
            try Data([UInt8](repeating: 0x66, count: 512)).write(
                to: URL(fileURLWithPath: source)
            )

            #expect(
                Array(try Data(contentsOf: URL(fileURLWithPath: linkPath))) == payload,
                "the link should still see the content that was uploaded"
            )
        }
    }

    @Test func copyWithHardLinkKeepsTheFilenameForDiagnostics() throws {
        try withTemporaryDirectory(prefix: "FileBackedTransferTests-" + #function) { tmpDir in
            let source = tmpDir + "/recognizable-name.bin"
            try Data([1, 2, 3]).write(to: URL(fileURLWithPath: source))

            let linkPath = try copyWithHardLink(source, dirPath: tmpDir)
            defer { try? FileManager.default.removeItem(atPath: linkPath) }
            #expect(
                linkPath.hasSuffix("-recognizable-name.bin.lnk"),
                "got \(linkPath)"
            )
        }
    }

    @Test func copyWithHardLinkRejectsAMissingSource() throws {
        try withTemporaryDirectory(prefix: "FileBackedTransferTests-" + #function) { tmpDir in
            // Both `link` and the fallback copy fail with ENOENT.
            #expect(throws: (any Error).self) { try copyWithHardLink(tmpDir + "/absent.bin", dirPath: tmpDir) }
        }
    }

    @Test func temporaryPathsAreUnique() throws {
        try withTemporaryDirectory(prefix: "FileBackedTransferTests-" + #function) { tmpDir in
            let source = tmpDir + "/source.bin"
            try Data([7, 7, 7]).write(to: URL(fileURLWithPath: source))

            var paths: Set<String> = []
            for _ in 0..<16 {
                let link = try copyWithHardLink(source, dirPath: tmpDir)
                let copy = try copyAndRemoveNulTermination(
                    source,
                    dirPath: tmpDir,
                    newFileSize: 2
                )
                let linkIsNew = paths.insert(link).inserted
                let copyIsNew = paths.insert(copy).inserted
                #expect(linkIsNew, "duplicate path \(link)")
                #expect(copyIsNew, "duplicate path \(copy)")
            }
            for path in paths {
                try? FileManager.default.removeItem(atPath: path)
            }
        }
    }
}

#endif  // GRPCSupport
