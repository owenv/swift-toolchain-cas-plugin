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

public struct CompilationCacheError: Equatable, Codable, CustomStringConvertible, Error {
    public let description: String

    public init(_ description: String) {
        self.description = description
    }
}

public class CASOptions {
    public var dbPath: String?
    public var servicePath: String?

    public func setOption(name: String, value: String) throws {
        // `remote-service-path` is the original spelling, still accepted for
        // existing callers.
        if name == "service-path" || name == "remote-service-path" {
            servicePath = value
        }
    }

    /// The root directory of the on-disk CAS. It is a sub-directory of
    /// `dbPath`, so that it does not share a directory with a CAS that a
    /// different implementation created in `dbPath` itself.
    func onDiskCASPath() throws -> String {
        guard let dbPath else {
            throw CompilationCacheError("on-disk path option was not set")
        }
        return URL(fileURLWithPath: dbPath, isDirectory: true)
            .appendingPathComponent(UnmanagedLLOnDiskCAS.name, isDirectory: true).path
    }
}

enum GlobalResult<T: Sendable> {
    case onDisk(T?)
    case service(ServiceOperation<T?>)
}

typealias GlobalLoadedObject = GlobalResult<LoadedObject>
typealias GlobalObjectID = GlobalResult<ObjectID>

struct UnmanagedCompilationCache {
    let ondiskDB: UnmanagedLLOnDiskCAS
    #if GRPCSupport
    let serviceClient: CacheServiceClient?
    #endif

    static func create(opts: CASOptions) throws -> UnmanagedCompilationCache {
        let casPath = try opts.onDiskCASPath()
        #if GRPCSupport
        let ondiskDB = try UnmanagedLLOnDiskCAS.create(path: casPath)
        let serviceClient = try opts.servicePath.map {
            try CacheServiceClient(ondiskDB: ondiskDB, ondiskPath: casPath, servicePath: $0)
        }
        return UnmanagedCompilationCache(ondiskDB: ondiskDB, serviceClient: serviceClient)
        #else
        guard opts.servicePath == nil else {
            throw CompilationCacheError(
                "a cache service path was set, but this plugin was built without the 'GRPCSupport' trait"
            )
        }
        return UnmanagedCompilationCache(ondiskDB: try UnmanagedLLOnDiskCAS.create(path: casPath))
        #endif
    }

    /// Waits for this cache's outstanding service work before releasing the
    /// on-disk CAS, which that work holds an unmanaged handle to. Blocks.
    func dispose() {
        #if GRPCSupport
        serviceClient?.drain()
        #endif
        ondiskDB.dispose()
    }

    var hasService: Bool {
        #if GRPCSupport
        return serviceClient != nil
        #else
        return false
        #endif
    }

    func containsGlobally(_ id: ObjectID, globally: Bool) throws -> Bool {
        if ondiskDB.contains(id: id) {
            return true
        }
        #if GRPCSupport
        guard globally && hasService else {
            return false
        }
        return try ondiskDB.hasUnmaterializedServiceID(id)
        #else
        return false
        #endif
    }

    func loadObjectGlobally(_ id: ObjectID) throws -> GlobalLoadedObject {
        let ondiskObj = try ondiskDB.loadObject(id)
        if ondiskObj != nil {
            return .onDisk(ondiskObj)
        }
        #if GRPCSupport
        guard hasService else {
            return .onDisk(nil)
        }
        // Check whether the object can be downloaded from the service.
        guard let unmaterialServiceID = try ondiskDB.getUnmaterializedServiceID(id) else {
            return .onDisk(nil)
        }
        let db = ondiskDB
        // The operation captures the session rather than `self`, so that a
        // download still in flight does not keep this cache alive past
        // `dispose()`, which waits for it instead.
        return .service(
            try serviceClient!.startOperation { session in
                guard let loadedID = try await session.materialize(unmaterialServiceID) else {
                    return nil
                }
                guard id == loadedID else {
                    throw CompilationCacheError(
                        "mismatched ID (\(loadedID.getFullyPrintedID(db: db)) loaded from the service, expected \(id.getFullyPrintedID(db: db))"
                    )
                }
                assert(db.contains(id: loadedID))
                return try db.loadObject(loadedID)
            }
        )
        #else
        return .onDisk(nil)
        #endif
    }

    func cacheGetGlobally(
        key: UnsafeBufferPointer<UInt8>,
        globally: Bool
    ) throws -> GlobalObjectID {
        let onDiskID = try ondiskDB.cacheGet(key: key)
        #if GRPCSupport
        guard globally && hasService else {
            return .onDisk(onDiskID)
        }
        if let onDiskID {
            return .onDisk(onDiskID)
        }
        // Check the service.
        assert(onDiskID == nil)
        // Copy the key so that it outlives the caller's buffer.
        let key = Data(key)
        return .service(
            try serviceClient!.startOperation { session in
                try await session.cacheGet(key: key)
            }
        )
        #else
        return .onDisk(onDiskID)
        #endif
    }

    func cachePutGlobally(
        key: UnsafeBufferPointer<UInt8>,
        value: ObjectID,
        globally: Bool
    ) throws -> ServiceOperation<Void>? {
        try ondiskDB.cachePut(key: key, value: value)
        #if GRPCSupport
        guard globally && hasService else {
            return nil
        }
        // Upload to the service.
        // Copy the key so that it outlives the caller's buffer.
        let key = Data(key)
        return try serviceClient!.startOperation { session in
            try await session.cachePut(key: key, value: value)
        }
        #else
        return nil
        #endif
    }
}
