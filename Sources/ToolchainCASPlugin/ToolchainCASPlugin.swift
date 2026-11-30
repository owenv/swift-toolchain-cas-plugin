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
import ToolchainCASPlugin_CAPI

private func reportError<R>(
    _ err: Error,
    _ c_err: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?,
    result: R
) -> R {
    guard let c_err else {
        return result
    }
    c_err.pointee = allocateCString("\(err)")
    return result
}

@_cdecl("llcas_get_plugin_version")
public func llcas_get_plugin_version(
    _ major: UnsafeMutablePointer<CUnsignedInt>,
    _ minor: UnsafeMutablePointer<CUnsignedInt>
) {
    major.pointee = CUnsignedInt(LLCAS_VERSION_MAJOR)
    minor.pointee = CUnsignedInt(LLCAS_VERSION_MINOR)
}

@_cdecl("llcas_string_dispose")
public func llcas_string_dispose(_ c_str: UnsafeMutablePointer<CChar>) {
    freeCString(c_str)
}

public typealias llcas_cancellable_t = UnsafeMutableRawPointer?

private final class CancellableWrap {
    let cancellable: Cancellable

    init(_ cancellable: Cancellable) {
        self.cancellable = cancellable
    }

    func cancel() {
        self.cancellable.cancel()
    }
}

@_cdecl("llcas_cancellable_cancel")
public func llcas_cancellable_cancel(_ cancel_token: llcas_cancellable_t) {
    guard let cancel_token else { return }
    Unmanaged<CancellableWrap>.fromOpaque(cancel_token).takeUnretainedValue().cancel()
}

@_cdecl("llcas_cancellable_dispose")
public func llcas_cancellable_dispose(_ cancel_token: llcas_cancellable_t) {
    guard let cancel_token else { return }
    _ = Unmanaged<CancellableWrap>.fromOpaque(cancel_token).takeRetainedValue()
}

@_cdecl("llcas_cas_options_create")
public func llcas_cas_options_create() -> llcas_cas_options_t {
    let opts = CASOptions()
    return Unmanaged.passRetained(opts).toOpaque()
}

@_cdecl("llcas_cas_options_dispose")
public func llcas_cas_options_dispose(_ c_opts: llcas_cas_options_t) {
    _ = Unmanaged<CASOptions>.fromOpaque(c_opts).takeRetainedValue()
}

@_cdecl("llcas_cas_options_set_client_version")
public func llcas_cas_options_set_client_version(
    _ c_opts: llcas_cas_options_t,
    _ major: CUnsignedInt,
    _ minor: CUnsignedInt
) {
}

@_cdecl("llcas_cas_options_set_ondisk_path")
public func llcas_cas_options_set_ondisk_path(
    _ c_opts: llcas_cas_options_t,
    _ path: UnsafePointer<CChar>
) {
    let casOpts = Unmanaged<CASOptions>.fromOpaque(c_opts).takeUnretainedValue()
    casOpts.dbPath = URL(fileURLWithPath: String(cString: path), isDirectory: true).path
}

@_cdecl("llcas_cas_options_set_option")
public func llcas_cas_options_set_option(
    _ c_opts: llcas_cas_options_t,
    _ name: UnsafePointer<CChar>,
    _ value: UnsafePointer<CChar>,
    _ c_err: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> CBool {
    let casOpts = Unmanaged<CASOptions>.fromOpaque(c_opts).takeUnretainedValue()
    do {
        try casOpts.setOption(name: String(cString: name), value: String(cString: value))
        return false
    } catch {
        return reportError(error, c_err, result: true)
    }
}

@_cdecl("llcas_cas_create")
public func llcas_cas_create(
    _ c_opts: llcas_cas_options_t,
    _ c_err: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> llcas_cas_t? {
    let casOpts = Unmanaged<CASOptions>.fromOpaque(c_opts).takeUnretainedValue()
    do {
        let cas = try UnmanagedCompilationCache.create(opts: casOpts)
        let c_cas = UnsafeMutablePointer<UnmanagedCompilationCache>.allocate(capacity: 1)
        c_cas.initialize(to: cas)
        return UnsafeMutableRawPointer(c_cas)
    } catch {
        return reportError(error, c_err, result: nil)
    }
}

/// Disposes a CAS, waiting for its outstanding service work first. Blocking.
@_cdecl("llcas_cas_dispose")
public func llcas_cas_dispose(_ c_cas: llcas_cas_t) {
    let cas = c_cas.assumingMemoryBound(to: UnmanagedCompilationCache.self)
    cas.pointee.dispose()
    cas.deinitialize(count: 1)
    cas.deallocate()
}

/// \returns the local storage size of the CAS/cache data, or -1 if the
/// implementation does not support reporting such size, or -2 if an error
/// occurred.
@_cdecl("llcas_cas_get_ondisk_size")
public func llcas_cas_get_ondisk_size(
    _ c_cas: llcas_cas_t,
    _ c_err: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> Int64 {
    let cas = c_cas.assumingMemoryBound(to: UnmanagedCompilationCache.self)
    let db = cas.pointee.ondiskDB
    let size = Int64(bitPattern: db.onDiskSize)
    guard size >= 0 else {
        return reportError(
            CompilationCacheError("reported CAS size is too big for a Int64"),
            c_err,
            result: -2
        )
    }
    return size
}

@_cdecl("llcas_cas_set_ondisk_size_limit")
public func llcas_cas_set_ondisk_size_limit(
    _ c_cas: llcas_cas_t,
    _ size_limit: Int64,
    _ c_err: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> CBool {
    let cas = c_cas.assumingMemoryBound(to: UnmanagedCompilationCache.self)
    let db = cas.pointee.ondiskDB
    guard size_limit >= 0 else {
        return reportError(
            CompilationCacheError("invalid negative size limit passed to llcas_cas_set_ondisk_size_limit"),
            c_err,
            result: true
        )
    }
    db.setOnDiskSizeLimit(UInt64(bitPattern: size_limit))
    return false
}

@_cdecl("llcas_cas_prune_ondisk_data")
public func llcas_cas_prune_ondisk_data(
    _ c_cas: llcas_cas_t,
    _ c_err: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> CBool {
    let cas = c_cas.assumingMemoryBound(to: UnmanagedCompilationCache.self)
    let db = cas.pointee.ondiskDB
    do {
        try db.pruneOnDiskData()
        return false
    } catch {
        return reportError(error, c_err, result: true)
    }
}

@_cdecl("llcas_cas_validate")
public func llcas_cas_validate(
    _ c_cas: llcas_cas_t,
    _ check_hash: CBool,
    _ c_err: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> CBool {
    let cas = c_cas.assumingMemoryBound(to: UnmanagedCompilationCache.self)
    let db = cas.pointee.ondiskDB
    do {
        try db.validate(checkHash: check_hash)
        return false
    } catch {
        return reportError(error, c_err, result: true)
    }
}

private func onDiskCASPath(_ c_opts: llcas_cas_options_t) throws -> String {
    let casOpts = Unmanaged<CASOptions>.fromOpaque(c_opts).takeUnretainedValue()
    return try casOpts.onDiskCASPath()
}

@_cdecl("llcas_cas_validate_if_needed")
public func llcas_cas_validate_if_needed(
    _ c_opts: llcas_cas_options_t,
    _ check_hash: CBool,
    _ force: CBool,
    _ c_err: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> llcas_validation_result_t {
    do {
        let result = try UnmanagedLLOnDiskCAS.validateIfNeeded(
            path: onDiskCASPath(c_opts),
            checkHash: check_hash,
            force: force
        )
        return llcas_validation_result_t(result)
    } catch {
        return reportError(error, c_err, result: LLCAS_VALIDATION_RESULT_ERROR)
    }
}

@_cdecl("llcas_cas_recover_ondisk_data")
public func llcas_cas_recover_ondisk_data(
    _ c_opts: llcas_cas_options_t,
    _ c_err: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> llcas_validation_result_t {
    do {
        let result = try UnmanagedLLOnDiskCAS.recoverOnDiskData(path: onDiskCASPath(c_opts))
        return llcas_validation_result_t(result)
    } catch {
        return reportError(error, c_err, result: LLCAS_VALIDATION_RESULT_ERROR)
    }
}

@_cdecl("llcas_cas_get_hash_schema_name")
public func llcas_cas_get_hash_schema_name(
    _ c_cas: llcas_cas_t
) -> UnsafeMutablePointer<CChar> {
    return allocateCString("llondiskcas.blake2b")
}

@_cdecl("llcas_digest_parse")
public func llcas_digest_parse(
    _ c_cas: llcas_cas_t,
    _ printed_digest: UnsafePointer<CChar>,
    _ bytes: UnsafeMutablePointer<UInt8>,
    _ bytes_size: Int,
    _ c_err: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> CUnsignedInt {
    let cas = c_cas.assumingMemoryBound(to: UnmanagedCompilationCache.self)
    let db = cas.pointee.ondiskDB
    let expectedDigestSize = UnmanagedLLOnDiskCAS.digestSize
    guard bytes_size >= expectedDigestSize else {
        return CUnsignedInt(expectedDigestSize)
    }
    do {
        let digestSize = try db.parseDigest(
            printed_digest,
            into: UnsafeMutableBufferPointer(start: bytes, count: bytes_size)
        )
        return CUnsignedInt(digestSize)
    } catch {
        return reportError(error, c_err, result: 0)
    }
}

@_cdecl("llcas_digest_print")
public func llcas_digest_print(
    _ c_cas: llcas_cas_t,
    _ c_digest: llcas_digest_t,
    _ c_printed_id: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>,
    _ c_err: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> CBool {
    let cas = c_cas.assumingMemoryBound(to: UnmanagedCompilationCache.self)
    let db = cas.pointee.ondiskDB
    do {
        c_printed_id.pointee = try db.printDigestAsCString(c_digest.buffer)
        return false
    } catch {
        return reportError(error, c_err, result: true)
    }
}

@_cdecl("llcas_cas_get_objectid")
public func llcas_cas_get_objectid(
    _ c_cas: llcas_cas_t,
    _ c_digest: llcas_digest_t,
    _ c_id_p: UnsafeMutablePointer<llcas_objectid_t>,
    _ c_err: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> CBool {
    let cas = c_cas.assumingMemoryBound(to: UnmanagedCompilationCache.self)
    let db = cas.pointee.ondiskDB
    do {
        let id = try db.objectID(forDigest: c_digest.buffer)
        c_id_p.pointee = llcas_objectid_t(id)
        return false
    } catch {
        return reportError(error, c_err, result: true)
    }
}

@_cdecl("llcas_objectid_get_digest")
public func llcas_objectid_get_digest(
    _ c_cas: llcas_cas_t,
    _ c_id: llcas_objectid_t
) -> llcas_digest_t {
    let cas = c_cas.assumingMemoryBound(to: UnmanagedCompilationCache.self)
    let db = cas.pointee.ondiskDB
    let buf = ObjectID(c_id).getDigest(db: db)
    return llcas_digest_t(buf)
}

@_cdecl("llcas_cas_contains_object")
public func llcas_cas_contains_object(
    _ c_cas: llcas_cas_t,
    _ c_id: llcas_objectid_t,
    _ globally: CBool,
    _ c_err: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> llcas_lookup_result_t {
    let cas = c_cas.assumingMemoryBound(to: UnmanagedCompilationCache.self)
    do {
        if try cas.pointee.containsGlobally(ObjectID(c_id), globally: globally) {
            return LLCAS_LOOKUP_RESULT_SUCCESS
        }
        return LLCAS_LOOKUP_RESULT_NOTFOUND
    } catch {
        return reportError(error, c_err, result: LLCAS_LOOKUP_RESULT_ERROR)
    }
}

@_cdecl("llcas_cas_load_object")
public func llcas_cas_load_object(
    _ c_cas: llcas_cas_t,
    _ c_id: llcas_objectid_t,
    _ c_obj_p: UnsafeMutablePointer<llcas_loaded_object_t>,
    _ c_err: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> llcas_lookup_result_t {
    func passObject(_ obj: LoadedObject?) -> llcas_lookup_result_t {
        guard let obj else {
            return LLCAS_LOOKUP_RESULT_NOTFOUND
        }
        c_obj_p.pointee = llcas_loaded_object_t(obj)
        return LLCAS_LOOKUP_RESULT_SUCCESS
    }

    let cas = c_cas.assumingMemoryBound(to: UnmanagedCompilationCache.self)
    do {
        switch try cas.pointee.loadObjectGlobally(ObjectID(c_id)) {
        case .onDisk(let obj):
            return passObject(obj)
        case .service(let operation):
            return passObject(try operation.wait())
        }
    } catch {
        return reportError(error, c_err, result: LLCAS_LOOKUP_RESULT_ERROR)
    }
}

@_cdecl("llcas_cas_load_object_async")
public func llcas_cas_load_object_async(
    _ c_cas: llcas_cas_t,
    _ c_id: llcas_objectid_t,
    _ ctx_cb: UnsafeMutableRawPointer?,
    _ c_callback: llcas_cas_load_object_cb,
    _ cancel_tok: UnsafeMutablePointer<llcas_cancellable_t>?
) {
    if let cancel_tok {
        cancel_tok.pointee = nil
    }

    // The opaque C context pointer is handed back to the caller from the
    // completion callback, which runs on a Swift concurrency thread.
    nonisolated(unsafe) let ctx_cb = ctx_cb

    @Sendable func passObject(_ result: Result<LoadedObject?, Error>) {
        switch result {
        case .success(let obj):
            guard let obj else {
                return c_callback(ctx_cb, LLCAS_LOOKUP_RESULT_NOTFOUND, llcas_loaded_object_t(), nil)
            }
            return c_callback(ctx_cb, LLCAS_LOOKUP_RESULT_SUCCESS, llcas_loaded_object_t(obj), nil)
        case .failure(let error):
            return c_callback(ctx_cb, LLCAS_LOOKUP_RESULT_ERROR, llcas_loaded_object_t(), allocateCString("\(error)"))
        }
    }

    let cas = c_cas.assumingMemoryBound(to: UnmanagedCompilationCache.self)
    do {
        switch try cas.pointee.loadObjectGlobally(ObjectID(c_id)) {
        case .onDisk(let obj):
            return passObject(.success(obj))
        case .service(let operation):
            if let cancel_tok {
                cancel_tok.pointee = Unmanaged.passRetained(CancellableWrap(operation)).toOpaque()
            }
            operation.onComplete(passObject)
        }
    } catch {
        return passObject(.failure(error))
    }
}

@_cdecl("llcas_cas_store_object")
public func llcas_cas_store_object(
    _ c_cas: llcas_cas_t,
    _ c_data: llcas_data_t,
    _ c_refs: UnsafePointer<UInt64>,
    _ c_refs_count: Int,
    _ c_id_p: UnsafeMutablePointer<llcas_objectid_t>,
    _ c_err: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> CBool {
    let cas = c_cas.assumingMemoryBound(to: UnmanagedCompilationCache.self)
    let db = cas.pointee.ondiskDB
    let opaqueRefs = UnsafeBufferPointer(start: c_refs, count: c_refs_count)
    do {
        let id = try db.store(opaqueRefs: opaqueRefs, data: c_data.buffer)
        c_id_p.pointee = llcas_objectid_t(id)
        return false
    } catch {
        return reportError(error, c_err, result: true)
    }
}

@_cdecl("llcas_cas_store_from_filepath")
public func llcas_cas_store_from_filepath(
    _ c_cas: llcas_cas_t,
    _ filepath: UnsafePointer<CChar>,
    _ c_id_p: UnsafeMutablePointer<llcas_objectid_t>,
    _ c_err: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> CBool {
    let cas = c_cas.assumingMemoryBound(to: UnmanagedCompilationCache.self)
    let db = cas.pointee.ondiskDB
    do {
        let id = try db.storeFile(filePath: String(cString: filepath))
        c_id_p.pointee = llcas_objectid_t(id)
        return false
    } catch {
        return reportError(error, c_err, result: true)
    }
}

@_cdecl("llcas_loaded_object_get_data")
public func llcas_loaded_object_get_data(
    _ c_cas: llcas_cas_t,
    _ c_obj: llcas_loaded_object_t
) -> llcas_data_t {
    let cas = c_cas.assumingMemoryBound(to: UnmanagedCompilationCache.self)
    let db = cas.pointee.ondiskDB
    let obj = LoadedObject(opaque: c_obj.opaque, db: db)
    return llcas_data_t(obj.data)
}

@_cdecl("llcas_loaded_object_get_refs")
public func llcas_loaded_object_get_refs(
    _ c_cas: llcas_cas_t,
    _ c_obj: llcas_loaded_object_t
) -> llcas_object_refs_t {
    let cas = c_cas.assumingMemoryBound(to: UnmanagedCompilationCache.self)
    let db = cas.pointee.ondiskDB
    let refs = LoadedObject(opaque: c_obj.opaque, db: db).refs
    return llcas_object_refs_t(opaque_b: refs.opaque_b, opaque_e: refs.opaque_e)
}

@_cdecl("llcas_object_refs_get_count")
public func llcas_object_refs_get_count(
    _ c_cas: llcas_cas_t,
    _ c_refs: llcas_object_refs_t
) -> Int {
    let cas = c_cas.assumingMemoryBound(to: UnmanagedCompilationCache.self)
    let db = cas.pointee.ondiskDB
    return LoadedObject.References.getCount(opaqueRefs: (c_refs.opaque_b, c_refs.opaque_e), db: db)
}

@_cdecl("llcas_object_refs_get_id")
public func llcas_object_refs_get_id(
    _ c_cas: llcas_cas_t,
    _ c_refs: llcas_object_refs_t,
    _ index: Int
) -> llcas_objectid_t {
    let cas = c_cas.assumingMemoryBound(to: UnmanagedCompilationCache.self)
    let db = cas.pointee.ondiskDB
    let id = LoadedObject.References.getObject(at: index, opaqueRefs: (c_refs.opaque_b, c_refs.opaque_e), db: db)
    return llcas_objectid_t(id)
}

@_cdecl("llcas_loaded_object_export_data_to_filepath")
public func llcas_loaded_object_export_data_to_filepath(
    _ c_cas: llcas_cas_t,
    _ c_obj: llcas_loaded_object_t,
    _ filepath: UnsafePointer<CChar>,
    _ c_err: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> CBool {
    let cas = c_cas.assumingMemoryBound(to: UnmanagedCompilationCache.self)
    let db = cas.pointee.ondiskDB
    let obj = LoadedObject(opaque: c_obj.opaque, db: db)
    do {
        try obj.exportDataToFile(filePath: String(cString: filepath))
        return false
    } catch {
        return reportError(error, c_err, result: true)
    }
}

@_cdecl("llcas_actioncache_get_for_digest")
public func llcas_actioncache_get_for_digest(
    _ c_cas: llcas_cas_t,
    _ c_key: llcas_digest_t,
    _ c_value_p: UnsafeMutablePointer<llcas_objectid_t>,
    _ globally: CBool,
    _ c_err: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> llcas_lookup_result_t {
    func passValue(_ valueID: ObjectID?) -> llcas_lookup_result_t {
        guard let valueID else {
            return LLCAS_LOOKUP_RESULT_NOTFOUND
        }
        c_value_p.pointee = llcas_objectid_t(valueID)
        return LLCAS_LOOKUP_RESULT_SUCCESS
    }

    let cas = c_cas.assumingMemoryBound(to: UnmanagedCompilationCache.self)
    do {
        switch try cas.pointee.cacheGetGlobally(key: c_key.buffer, globally: globally) {
        case .onDisk(let id):
            return passValue(id)
        case .service(let operation):
            return passValue(try operation.wait())
        }
    } catch {
        return reportError(error, c_err, result: LLCAS_LOOKUP_RESULT_ERROR)
    }
}

@_cdecl("llcas_actioncache_get_for_digest_async")
public func llcas_actioncache_get_for_digest_async(
    _ c_cas: llcas_cas_t,
    _ c_key: llcas_digest_t,
    _ globally: CBool,
    _ ctx_cb: UnsafeMutableRawPointer?,
    _ c_callback: llcas_actioncache_get_cb,
    _ cancel_tok: UnsafeMutablePointer<llcas_cancellable_t>?
) {
    if let cancel_tok {
        cancel_tok.pointee = nil
    }

    // The opaque C context pointer is handed back to the caller from the
    // completion callback, which runs on a Swift concurrency thread.
    nonisolated(unsafe) let ctx_cb = ctx_cb

    @Sendable func passValue(_ result: Result<ObjectID?, Error>) {
        switch result {
        case .success(let valueID):
            guard let valueID else {
                return c_callback(ctx_cb, LLCAS_LOOKUP_RESULT_NOTFOUND, llcas_objectid_t(), nil)
            }
            return c_callback(ctx_cb, LLCAS_LOOKUP_RESULT_SUCCESS, llcas_objectid_t(valueID), nil)
        case .failure(let error):
            return c_callback(ctx_cb, LLCAS_LOOKUP_RESULT_ERROR, llcas_objectid_t(), allocateCString("\(error)"))
        }
    }

    let cas = c_cas.assumingMemoryBound(to: UnmanagedCompilationCache.self)
    do {
        switch try cas.pointee.cacheGetGlobally(key: c_key.buffer, globally: globally) {
        case .onDisk(let id):
            return passValue(.success(id))
        case .service(let operation):
            if let cancel_tok {
                cancel_tok.pointee = Unmanaged.passRetained(CancellableWrap(operation)).toOpaque()
            }
            operation.onComplete(passValue)
        }
    } catch {
        return passValue(.failure(error))
    }
}

@_cdecl("llcas_actioncache_put_for_digest")
public func llcas_actioncache_put_for_digest(
    _ c_cas: llcas_cas_t,
    _ c_key: llcas_digest_t,
    _ c_value: llcas_objectid_t,
    _ globally: CBool,
    _ c_err: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> CBool {
    let cas = c_cas.assumingMemoryBound(to: UnmanagedCompilationCache.self)
    do {
        if let upload = try cas.pointee.cachePutGlobally(
            key: c_key.buffer,
            value: ObjectID(c_value),
            globally: globally
        ) {
            try upload.wait()
        }
        return false
    } catch {
        return reportError(error, c_err, result: true)
    }
}

@_cdecl("llcas_actioncache_put_for_digest_async")
public func llcas_actioncache_put_for_digest_async(
    _ c_cas: llcas_cas_t,
    _ c_key: llcas_digest_t,
    _ c_value: llcas_objectid_t,
    _ globally: CBool,
    _ ctx_cb: UnsafeMutableRawPointer?,
    _ c_callback: llcas_actioncache_put_cb,
    _ cancel_tok: UnsafeMutablePointer<llcas_cancellable_t>?
) {
    if let cancel_tok {
        cancel_tok.pointee = nil
    }

    // The opaque C context pointer is handed back to the caller from the
    // completion callback, which runs on a Swift concurrency thread.
    nonisolated(unsafe) let ctx_cb = ctx_cb

    @Sendable func passResult(_ result: Result<Void, Error>) {
        switch result {
        case .success(_):
            return c_callback(ctx_cb, /*failed=*/ false, nil)
        case .failure(let error):
            return c_callback(ctx_cb, /*failed=*/ true, allocateCString("\(error)"))
        }
    }

    let cas = c_cas.assumingMemoryBound(to: UnmanagedCompilationCache.self)
    do {
        if let upload = try cas.pointee.cachePutGlobally(
            key: c_key.buffer,
            value: ObjectID(c_value),
            globally: globally
        ) {
            if let cancel_tok {
                cancel_tok.pointee = Unmanaged.passRetained(CancellableWrap(upload)).toOpaque()
            }
            upload.onComplete(passResult)
        } else {
            passResult(.success(()))
        }
    } catch {
        passResult(.failure(error))
    }
}

@_cdecl("llcas_actioncache_validate")
public func llcas_actioncache_validate(
    _ c_cas: llcas_cas_t,
    _ c_err: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
) -> CBool {
    let cas = c_cas.assumingMemoryBound(to: UnmanagedCompilationCache.self)
    let db = cas.pointee.ondiskDB
    do {
        try db.validateActionCache()
        return false
    } catch {
        return reportError(error, c_err, result: true)
    }
}
