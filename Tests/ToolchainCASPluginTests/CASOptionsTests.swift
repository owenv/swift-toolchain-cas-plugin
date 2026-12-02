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
import Testing
import ToolchainCASPlugin_CAPI

@testable import ToolchainCASPlugin

struct CASOptionsTests {
    @Test func servicePathOptionIsRecorded() throws {
        let options = CASOptions()
        #expect(options.servicePath == nil)
        #expect(options.dbPath == nil)

        try options.setOption(name: "service-path", value: "/tmp/service.sock")
        #expect(options.servicePath == "/tmp/service.sock")
    }

    @Test func legacyRemoteServicePathOptionIsRecorded() throws {
        let options = CASOptions()
        try options.setOption(name: "remote-service-path", value: "/tmp/service.sock")
        #expect(options.servicePath == "/tmp/service.sock")
    }

    @Test func relativeOnDiskPathIsMadeAbsolute() {
        let c_opts = llcas_cas_options_create()
        defer { llcas_cas_options_dispose(c_opts) }
        let options = Unmanaged<CASOptions>.fromOpaque(c_opts).takeUnretainedValue()

        llcas_cas_options_set_ondisk_path(c_opts, "cas")
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        #expect(options.dbPath == cwd.appendingPathComponent("cas", isDirectory: true).path)

        let absolutePath = FileManager.default.temporaryDirectory
            .appendingPathComponent("cas", isDirectory: true).path
        llcas_cas_options_set_ondisk_path(c_opts, absolutePath)
        #expect(options.dbPath == absolutePath)
    }

    @Test func validationRequiresOnDiskPath() {
        let c_opts = llcas_cas_options_create()
        defer { llcas_cas_options_dispose(c_opts) }

        var c_err: UnsafeMutablePointer<CChar>?
        #expect(
            llcas_cas_validate_if_needed(c_opts, /*check_hash=*/ true, /*force=*/ false, &c_err)
                == LLCAS_VALIDATION_RESULT_ERROR
        )
        #expect(c_err.map { String(cString: $0) } == "on-disk path option was not set")
        c_err.map(llcas_string_dispose)

        c_err = nil
        #expect(llcas_cas_recover_ondisk_data(c_opts, &c_err) == LLCAS_VALIDATION_RESULT_ERROR)
        #expect(c_err.map { String(cString: $0) } == "on-disk path option was not set")
        c_err.map(llcas_string_dispose)
    }

    @Test func validateIfNeededAndRecover() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CASOptionsTests-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: tmpDir) }

        let c_opts = llcas_cas_options_create()
        defer { llcas_cas_options_dispose(c_opts) }
        llcas_cas_options_set_ondisk_path(c_opts, tmpDir)

        var c_err: UnsafeMutablePointer<CChar>?
        let c_cas = try #require(llcas_cas_create(c_opts, &c_err))
        #expect(!llcas_cas_validate(c_cas, /*check_hash=*/ true, &c_err))
        #expect(!llcas_actioncache_validate(c_cas, &c_err))
        llcas_cas_dispose(c_cas)
        #expect(c_err == nil)

        #expect(
            llcas_cas_validate_if_needed(c_opts, /*check_hash=*/ true, /*force=*/ true, &c_err)
                == LLCAS_VALIDATION_RESULT_VALID
        )
        #expect(
            llcas_cas_validate_if_needed(c_opts, /*check_hash=*/ true, /*force=*/ false, &c_err)
                == LLCAS_VALIDATION_RESULT_SKIPPED
        )
        #expect(llcas_cas_recover_ondisk_data(c_opts, &c_err) == LLCAS_VALIDATION_RESULT_SKIPPED)
        #expect(c_err == nil)
    }

    @Test func onDiskCASIsInSubdirectory() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CASOptionsTests-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: tmpDir) }

        // Stands in for a CAS that a different implementation created in the
        // on-disk path itself.
        let otherDBDir = tmpDir + "/v1.1"
        try FileManager.default.createDirectory(atPath: otherDBDir, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: otherDBDir + "/index.v1", contents: Data("other".utf8))

        let c_opts = llcas_cas_options_create()
        defer { llcas_cas_options_dispose(c_opts) }
        llcas_cas_options_set_ondisk_path(c_opts, tmpDir)

        var c_err: UnsafeMutablePointer<CChar>?
        let c_cas = try #require(llcas_cas_create(c_opts, &c_err))
        llcas_cas_dispose(c_cas)
        #expect(
            llcas_cas_validate_if_needed(c_opts, /*check_hash=*/ true, /*force=*/ true, &c_err)
                == LLCAS_VALIDATION_RESULT_VALID
        )
        #expect(c_err == nil)

        #expect(
            Set(try FileManager.default.contentsOfDirectory(atPath: tmpDir)) == ["swift-toolchain-cas", "v1.1"]
        )
        #expect(try FileManager.default.contentsOfDirectory(atPath: otherDBDir) == ["index.v1"])
        #expect(FileManager.default.contents(atPath: otherDBDir + "/index.v1") == Data("other".utf8))
        let casPath = tmpDir + "/swift-toolchain-cas"
        #expect(FileManager.default.fileExists(atPath: casPath + "/lock"))
        #expect(FileManager.default.fileExists(atPath: casPath + "/v1.validation"))
    }

    @Test func lastValueWins() throws {
        let options = CASOptions()
        try options.setOption(name: "remote-service-path", value: "/tmp/first.sock")
        try options.setOption(name: "service-path", value: "/tmp/second.sock")
        #expect(options.servicePath == "/tmp/second.sock")
    }

    /// Pins current behaviour rather than endorsing it: a misspelled
    /// `-fcas-plugin-option` silently disables the cache service, even though
    /// `llcas_cas_options_set_option` has an error channel for it.
    @Test func unknownOptionsAreSilentlyIgnored() throws {
        let options = CASOptions()
        try options.setOption(name: "service-pth", value: "/typo")
        try options.setOption(name: "", value: "")
        #expect(
            options.servicePath == nil,
            "a misspelled option leaves the cache service unconfigured, with no diagnostic"
        )
    }

    @Test func createRequiresAnOnDiskPath() throws {
        let options = CASOptions()
        try options.setOption(name: "service-path", value: "/tmp/service.sock")
        #expect(throws: CompilationCacheError("on-disk path option was not set")) {
            try UnmanagedCompilationCache.create(opts: options)
        }
    }

    @Test func createWithoutAServicePathHasNoService() throws {
        try withTemporaryDirectory(prefix: "CASOptionsTests-" + #function) { tmpDir in
            let options = CASOptions()
            options.dbPath = tmpDir
            let cache = try UnmanagedCompilationCache.create(opts: options)
            defer { cache.dispose() }
            #expect(!cache.hasService)
        }
    }

    #if GRPCSupport
    /// Connecting is lazy, so a cache can be created before the service is up.
    @Test func servicePathIsNotContactedAtCreation() throws {
        try withTemporaryDirectory(prefix: "CASOptionsTests-" + #function) { tmpDir in
            let options = CASOptions()
            options.dbPath = tmpDir
            try options.setOption(
                name: "service-path",
                value: tmpDir + "/nonexistent.sock"
            )

            let cache = try UnmanagedCompilationCache.create(opts: options)
            defer { cache.dispose() }
            #expect(cache.hasService)
        }
    }
    #else
    @Test func servicePathIsRejectedWithoutRemoteServiceSupport() throws {
        try withTemporaryDirectory(prefix: "CASOptionsTests-" + #function) { tmpDir in
            let options = CASOptions()
            options.dbPath = tmpDir
            try options.setOption(name: "service-path", value: tmpDir + "/service.sock")

            #expect(
                throws: CompilationCacheError(
                    "a cache service path was set, but this plugin was built without the 'GRPCSupport' trait"
                )
            ) {
                try UnmanagedCompilationCache.create(opts: options)
            }
        }
    }
    #endif
}
