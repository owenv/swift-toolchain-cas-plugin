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

public struct LLOnDiskCASError: Equatable, Codable, CustomStringConvertible, Error {
    public let description: String

    public init(_ description: String) {
        self.description = description
    }

    init(consuming c_err_msg: UnsafeMutablePointer<CChar>) {
        self.description = String(cString: c_err_msg)
        llondiskcas_string_dispose(c_err_msg)
    }
}

public struct ObjectID: Hashable, Sendable {
    public let opaque: UInt64

    var c_id: llondiskcas_objectid_t {
        return llondiskcas_objectid_t(opaque: opaque)
    }

    public init(opaque: UInt64) {
        self.opaque = opaque
    }

    init(_ c_id: llondiskcas_objectid_t) {
        self.init(opaque: c_id.opaque)
    }

    func _getDigest(c_cas: llondiskcas_t) -> UnsafeBufferPointer<UInt8> {
        let c_digest = llondiskcas_objectid_get_digest(c_cas, c_id)
        return UnsafeBufferPointer(start: c_digest.data, count: c_digest.size)
    }

    public func getDigest(db: UnmanagedLLOnDiskCAS) -> UnsafeBufferPointer<UInt8> {
        return _getDigest(c_cas: db.c_cas)
    }

    public func getDigest(db: LLOnDiskCAS) -> UnsafeBufferPointer<UInt8> {
        return getDigest(db: db.unmanaged)
    }

    func _getFullyPrintedID(c_cas: llondiskcas_t) -> String {
        let c_str = llondiskcas_objectid_print_digest(c_cas, c_id);
        defer { llondiskcas_string_dispose(c_str) }
        return String(cString: c_str)
    }

    public func getFullyPrintedID(db: UnmanagedLLOnDiskCAS) -> String {
        return _getFullyPrintedID(c_cas: db.c_cas)
    }

    public func getFullyPrintedID(db: LLOnDiskCAS) -> String {
        return getFullyPrintedID(db: db.unmanaged)
    }

    public static func == (lhs: ObjectID, rhs: ObjectID) -> Bool {
        return lhs.c_id.opaque == rhs.c_id.opaque
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(c_id.opaque)
    }
}

/// A handle to an object loaded from the CAS. It is `Sendable` because it holds
/// only an opaque index and the CAS handle (`llondiskcas_t`), which is itself
/// annotated `Sendable` (its C implementation is thread-safe).
public struct LoadedObject: Equatable, Sendable {
    public let opaque: UInt64
    let c_cas: llondiskcas_t

    var c_obj: llondiskcas_loaded_object_t {
        return llondiskcas_loaded_object_t(opaque: opaque)
    }

    public init(opaque: UInt64, db: UnmanagedLLOnDiskCAS) {
        self.opaque = opaque
        self.c_cas = db.c_cas
    }

    init(_ c_obj: llondiskcas_loaded_object_t, c_cas: llondiskcas_t) {
        self.opaque = c_obj.opaque
        self.c_cas = c_cas
    }

    public var data: UnsafeRawBufferPointer {
        let c_data = llondiskcas_loaded_object_get_data(c_cas, c_obj)
        return c_data.buffer
    }

    public func copyData() -> [UInt8] {
        return Array(self.data)
    }

    public struct FileBackedData {
        public let data: UnsafeRawBufferPointer
        public let filePath: String?
        public let isFileNulTerminated: Bool
    }

    public var internalFileBackedData: FileBackedData {
        var c_filepath: UnsafeMutablePointer<CChar>?
        var c_file_is_nullterminated = false
        let c_data = llondiskcas_loaded_object_get_internal_filebacked_data(
            c_cas,
            c_obj,
            &c_filepath,
            &c_file_is_nullterminated
        )
        let filePath = c_filepath.map { c_filepath in
            defer { llondiskcas_string_dispose(c_filepath) }
            return String(cString: c_filepath)
        }
        return FileBackedData(
            data: c_data.buffer,
            filePath: filePath,
            isFileNulTerminated: c_file_is_nullterminated
        )
    }

    public var refs: References {
        let c_refs = llondiskcas_loaded_object_get_refs(c_cas, c_obj)
        return References(c_cas: c_cas, c_refs: c_refs)
    }

    public struct References: RandomAccessCollection {
        public static func getCount(
            opaqueRefs: (UInt64, UInt64),
            db: UnmanagedLLOnDiskCAS
        ) -> Int {
            let c_refs = llondiskcas_object_refs_t(opaque_b: opaqueRefs.0, opaque_e: opaqueRefs.1)
            return llondiskcas_object_refs_get_count(db.c_cas, c_refs)
        }

        public static func getObject(
            at index: Int,
            opaqueRefs: (UInt64, UInt64),
            db: UnmanagedLLOnDiskCAS
        ) -> ObjectID {
            let c_refs = llondiskcas_object_refs_t(opaque_b: opaqueRefs.0, opaque_e: opaqueRefs.1)
            let c_id = llondiskcas_object_refs_get_id(db.c_cas, c_refs, index)
            return ObjectID(c_id)
        }

        public typealias Element = ObjectID
        public typealias Index = Int

        let c_cas: llondiskcas_t

        public let opaque_b: UInt64
        public let opaque_e: UInt64

        var c_refs: llondiskcas_object_refs_t {
            return llondiskcas_object_refs_t(opaque_b: opaque_b, opaque_e: opaque_e)
        }

        public let startIndex: Index
        public let endIndex: Index

        init(c_cas: llondiskcas_t, c_refs: llondiskcas_object_refs_t) {
            self.c_cas = c_cas
            self.opaque_b = c_refs.opaque_b
            self.opaque_e = c_refs.opaque_e
            self.startIndex = 0
            self.endIndex = llondiskcas_object_refs_get_count(c_cas, c_refs)
        }

        public subscript(position: Index) -> ObjectID {
            let c_id = llondiskcas_object_refs_get_id(c_cas, c_refs, position)
            return ObjectID(c_id)
        }
    }

    public func exportDataToFile(filePath: String) throws {
        var c_err_msg: UnsafeMutablePointer<CChar>?
        guard
            !llondiskcas_cas_export_data_to_filepath(
                c_cas,
                c_obj,
                filePath,
                &c_err_msg
            )
        else {
            throw LLOnDiskCASError(consuming: c_err_msg!)
        }
    }

    public static func == (lhs: LoadedObject, rhs: LoadedObject) -> Bool {
        return lhs.c_obj.opaque == rhs.c_obj.opaque
    }
}

/// The result of validating the on-disk CAS contents, or of recovering from a
/// failed validation. Invalid contents are reported by throwing.
public enum ValidationResult: Equatable, Sendable {
    /// The data is valid.
    case valid
    /// The data was invalid, but was recovered.
    case recovered
    /// Validation or recovery was skipped, as it was not needed.
    case skipped

    init(consuming c_result: llondiskcas_validation_result_t, c_err_msg: UnsafeMutablePointer<CChar>?) throws {
        switch c_result {
        case LLONDISKCAS_VALIDATION_RESULT_VALID:
            self = .valid
        case LLONDISKCAS_VALIDATION_RESULT_RECOVERED:
            self = .recovered
        case LLONDISKCAS_VALIDATION_RESULT_SKIPPED:
            self = .skipped
        default:
            throw LLOnDiskCASError(consuming: c_err_msg!)
        }
    }
}

/// An unmanaged handle to an on-disk CAS. Ownership is not managed; callers are
/// responsible for `dispose()`. It is `Sendable` because it holds only the CAS
/// handle (`llondiskcas_t`), which is annotated `Sendable` (its C
/// implementation is designed for concurrent access and pruning).
public struct UnmanagedLLOnDiskCAS: Sendable {
    let c_cas: llondiskcas_t

    public static func create(path: String, sizeLimit: Int? = nil) throws -> UnmanagedLLOnDiskCAS {
        var c_err_msg: UnsafeMutablePointer<CChar>?
        let c_cas = llondiskcas_create(path, sizeLimit ?? 0, &c_err_msg)
        guard let c_cas else {
            throw LLOnDiskCASError(consuming: c_err_msg!)
        }
        return UnmanagedLLOnDiskCAS(c_cas: c_cas)
    }

    public func dispose() {
        llondiskcas_dispose(c_cas)
    }

    /// Get the local storage size of the CAS/cache data in bytes.
    public var onDiskSize: UInt64 {
        return llondiskcas_cas_get_ondisk_size(c_cas)
    }

    /// Set the size for limiting disk storage growth.
    /// - Parameter limit: the maximum size limit in bytes. 0 means no limit.
    public func setOnDiskSizeLimit(_ limit: UInt64) {
        llondiskcas_cas_set_ondisk_size_limit(c_cas, limit)
    }

    /// Prune local storage to reduce its size according to the desired size limit.
    /// Pruning can happen concurrently with other operations.
    public func pruneOnDiskData() throws {
        var c_err_msg: UnsafeMutablePointer<CChar>?
        guard !llondiskcas_cas_prune_ondisk_data(c_cas, &c_err_msg) else {
            throw LLOnDiskCASError(consuming: c_err_msg!)
        }
    }

    /// Validate the CAS contents.
    /// - Parameter checkHash: whether to recompute the hash of each object and
    ///   compare it against the one it is stored under.
    public func validate(checkHash: Bool) throws {
        var c_err_msg: UnsafeMutablePointer<CChar>?
        guard !llondiskcas_cas_validate(c_cas, checkHash, &c_err_msg) else {
            throw LLOnDiskCASError(consuming: c_err_msg!)
        }
    }

    /// Validate the action cache contents.
    public func validateActionCache() throws {
        var c_err_msg: UnsafeMutablePointer<CChar>?
        guard !llondiskcas_actioncache_validate(c_cas, &c_err_msg) else {
            throw LLOnDiskCASError(consuming: c_err_msg!)
        }
    }

    /// Validate the CAS and action cache contents at `path` in-process, if
    /// they have not been validated since the last system boot. A failed or
    /// crashed validation is recorded so that `recoverOnDiskData(path:)` can
    /// recover from it.
    /// - Parameters:
    ///   - checkHash: whether to recompute the hash of each object and compare
    ///     it against the one it is stored under.
    ///   - force: whether to validate even if it is not needed.
    /// - Returns: `.valid` or `.skipped`; invalid data is thrown as an error.
    public static func validateIfNeeded(path: String, checkHash: Bool, force: Bool) throws -> ValidationResult {
        var c_err_msg: UnsafeMutablePointer<CChar>?
        let c_result = llondiskcas_validate_if_needed(path, checkHash, force, &c_err_msg)
        return try ValidationResult(consuming: c_result, c_err_msg: c_err_msg)
    }

    /// Recover from invalid contents at `path` after `validateIfNeeded` failed
    /// or crashed, by discarding them. Requires exclusive access to the CAS.
    /// - Returns: `.recovered`, or `.skipped` if the contents have been
    ///   recovered or successfully validated in the meantime.
    public static func recoverOnDiskData(path: String) throws -> ValidationResult {
        var c_err_msg: UnsafeMutablePointer<CChar>?
        let c_result = llondiskcas_recover_ondisk_data(path, &c_err_msg)
        return try ValidationResult(consuming: c_result, c_err_msg: c_err_msg)
    }

    /// The name of this CAS implementation; see `LLONDISKCAS_NAME`.
    public static var name: String {
        return LLONDISKCAS_NAME
    }

    public static var digestSize: Int {
        return MemoryLayout<llondiskcas_digest_array_t>.size
    }

    public func parseDigest(
        _ printDigest: UnsafePointer<CChar>,
        into buffer: UnsafeMutableBufferPointer<UInt8>
    ) throws -> Int {
        guard buffer.count >= Self.digestSize else {
            throw LLOnDiskCASError("buffer size too small for 'parseDigest' function")
        }
        try buffer.baseAddress!.withMemoryRebound(to: llondiskcas_digest_array_t.self, capacity: 1) { ptr in
            var c_err_msg: UnsafeMutablePointer<CChar>?
            guard
                !llondiskcas_digest_parse(
                    c_cas,
                    printDigest,
                    ptr,
                    &c_err_msg
                )
            else {
                throw LLOnDiskCASError(consuming: c_err_msg!)
            }
        }
        return Self.digestSize
    }

    public func parseDigest(_ printDigest: String) throws -> [UInt8] {
        return try [UInt8](unsafeUninitializedCapacity: Self.digestSize) { buffer, initializedCount in
            initializedCount = try parseDigest(printDigest, into: buffer)
        }
    }

    public func printDigestAsCString(_ buf: UnsafeBufferPointer<UInt8>) throws -> UnsafeMutablePointer<CChar> {
        var c_err_msg: UnsafeMutablePointer<CChar>?
        let c_digest = llondiskcas_digest_ref_t(data: buf.baseAddress!, size: buf.count)
        var c_printed_digest: UnsafeMutablePointer<CChar>?
        guard
            !llondiskcas_digest_print(
                c_cas,
                c_digest,
                &c_printed_digest,
                &c_err_msg
            )
        else {
            throw LLOnDiskCASError(consuming: c_err_msg!)
        }
        return c_printed_digest!
    }

    public func printDigest(_ bytes: some Sequence<UInt8>) throws -> String {
        if let id = try bytes.withContiguousStorageIfAvailable({ buf in
            return try _printDigest(buf)
        }) {
            return id
        } else {
            return try printDigest(Array(bytes))
        }
    }

    func _printDigest(_ buf: UnsafeBufferPointer<UInt8>) throws -> String {
        let c_str = try printDigestAsCString(buf)
        defer { llondiskcas_string_dispose(c_str) }
        return String(cString: c_str)
    }

    public func objectID(forDigest bytes: some Sequence<UInt8>) throws -> ObjectID {
        if let id = try bytes.withContiguousStorageIfAvailable({ buf in
            return try objectID(forDigest: buf)
        }) {
            return id
        } else {
            return try objectID(forDigest: Array(bytes))
        }
    }

    public func objectID(forDigest buf: UnsafeBufferPointer<UInt8>) throws -> ObjectID {
        var c_err_msg: UnsafeMutablePointer<CChar>?
        let c_digest = llondiskcas_digest_ref_t(data: buf.baseAddress!, size: buf.count)
        var c_id = llondiskcas_objectid_t()
        guard !llondiskcas_cas_get_objectid(c_cas, c_digest, &c_id, &c_err_msg) else {
            throw LLOnDiskCASError(consuming: c_err_msg!)
        }
        return ObjectID(c_id)
    }

    public func contains(id: ObjectID) -> Bool {
        return llondiskcas_cas_contains_object(c_cas, id.c_id)
    }

    public func withDigestForObject<R>(
        refs: [ObjectID],
        data: some Sequence<UInt8>,
        body: (UnsafeBufferPointer<UInt8>) throws -> R
    ) rethrows -> R {
        if let result = try data.withContiguousStorageIfAvailable({ buf in
            return try _withDigestForObject(refs: refs, data: buf, body: body)
        }) {
            return result
        } else {
            return try withDigestForObject(refs: refs, data: Array(data), body: body)
        }
    }

    func _withDigestForObject<R>(
        refs: [ObjectID],
        data: UnsafeBufferPointer<UInt8>,
        body: (UnsafeBufferPointer<UInt8>) throws -> R
    ) rethrows -> R {
        let c_refs = refs.map { $0.c_id }
        return try c_refs.withUnsafeBufferPointer { refsBuf in
            let c_digest = llondiskcas_digest_object(
                c_cas,
                llondiskcas_data_t(data: data.baseAddress, size: data.count),
                refsBuf.baseAddress,
                refsBuf.count
            )
            return try withUnsafeBytes(of: c_digest) { buf in
                let keyDigest = buf.bindMemory(to: UInt8.self)
                return try body(keyDigest)
            }
        }
    }

    public func store(
        opaqueRefs: UnsafeBufferPointer<UInt64>,
        data: UnsafeRawBufferPointer
    ) throws -> ObjectID {
        let c_stored_id = try opaqueRefs.withMemoryRebound(to: llondiskcas_objectid_t.self) { refsBuf in
            var c_err_msg: UnsafeMutablePointer<CChar>?
            var c_stored_id = llondiskcas_objectid_t()
            guard
                !llondiskcas_cas_store_object(
                    c_cas,
                    llondiskcas_data_t(data: data.baseAddress, size: data.count),
                    refsBuf.baseAddress,
                    refsBuf.count,
                    &c_stored_id,
                    &c_err_msg
                )
            else {
                throw LLOnDiskCASError(consuming: c_err_msg!)
            }
            return c_stored_id
        }
        return ObjectID(c_stored_id)
    }

    public func store(_ data: UnsafeRawBufferPointer) throws -> ObjectID {
        return try store(opaqueRefs: UnsafeBufferPointer<UInt64>(start: nil, count: 0), data: data)
    }

    public func store(_ data: [UInt8]) throws -> ObjectID {
        return try data.withUnsafeBytes { buf in
            return try store(buf)
        }
    }

    public func store(_ data: some Sequence<UInt8>) throws -> ObjectID {
        if let id = try data.withContiguousStorageIfAvailable({ buf in
            return try _store(buf)
        }) {
            return id
        } else {
            return try store(Array(data))
        }
    }

    func _store(_ data: UnsafeBufferPointer<UInt8>) throws -> ObjectID {
        return try store(UnsafeRawBufferPointer(data))
    }

    public func store(
        refs: [ObjectID],
        data: some Sequence<UInt8>
    ) throws -> ObjectID {
        if let id = try data.withContiguousStorageIfAvailable({ buf in
            return try _store(refs: refs, data: buf)
        }) {
            return id
        } else {
            return try store(refs: refs, data: Array(data))
        }
    }

    func _store(
        refs: [ObjectID],
        data: UnsafeBufferPointer<UInt8>
    ) throws -> ObjectID {
        let c_refs = refs.map { $0.c_id.opaque }
        return try c_refs.withUnsafeBufferPointer { refsBuf in
            return try store(opaqueRefs: refsBuf, data: UnsafeRawBufferPointer(data))
        }
    }

    public func store(
        knownID id: ObjectID,
        refs: [ObjectID],
        data: some Sequence<UInt8>
    ) throws {
        if try data.withContiguousStorageIfAvailable({ buf in
            try _store(knownID: id, refs: refs, data: buf)
        }) != nil {
            return
        } else {
            try store(knownID: id, refs: refs, data: Array(data))
        }
    }

    func _store(
        knownID id: ObjectID,
        refs: [ObjectID],
        data: UnsafeBufferPointer<UInt8>
    ) throws {
        let c_refs = refs.map { $0.c_id }
        try c_refs.withUnsafeBufferPointer { refsBuf in
            var c_err_msg: UnsafeMutablePointer<CChar>?
            guard
                !llondiskcas_cas_store_object_for_id(
                    c_cas,
                    id.c_id,
                    llondiskcas_data_t(data: data.baseAddress, size: data.count),
                    refsBuf.baseAddress,
                    refsBuf.count,
                    &c_err_msg
                )
            else {
                throw LLOnDiskCASError(consuming: c_err_msg!)
            }
        }
    }

    public func storeFile(
        knownID id: ObjectID,
        filePath: String
    ) throws {
        var c_err_msg: UnsafeMutablePointer<CChar>?
        guard
            !llondiskcas_cas_store_file_for_id(
                c_cas,
                id.c_id,
                filePath,
                &c_err_msg
            )
        else {
            throw LLOnDiskCASError(consuming: c_err_msg!)
        }
    }

    public func storeFile(filePath: String) throws -> ObjectID {
        var c_stored_id = llondiskcas_objectid_t()
        var c_err_msg: UnsafeMutablePointer<CChar>?
        guard
            !llondiskcas_cas_store_file(
                c_cas,
                filePath,
                &c_stored_id,
                &c_err_msg
            )
        else {
            throw LLOnDiskCASError(consuming: c_err_msg!)
        }
        return ObjectID(c_stored_id)
    }

    public func loadObject(_ id: ObjectID) throws -> LoadedObject? {
        var c_obj = llondiskcas_loaded_object_t()
        var c_err: UnsafeMutablePointer<CChar>? = nil
        let result = llondiskcas_cas_load_object(c_cas, id.c_id, &c_obj, &c_err)
        guard result != LLONDISKCAS_LOAD_RESULT_ERROR else {
            throw LLOnDiskCASError(consuming: c_err!)
        }
        if result == LLONDISKCAS_LOAD_RESULT_NOTFOUND {
            return nil
        }
        return LoadedObject(c_obj, c_cas: c_cas)
    }

    public func cachePut(key: ObjectID, value: ObjectID) throws {
        let keyDigest = llondiskcas_objectid_get_digest(c_cas, key.c_id)
        return try cachePut(key: keyDigest.buffer, value: value)
    }

    public func cachePut(key: UnsafeBufferPointer<UInt8>, value: ObjectID) throws {
        var c_err: UnsafeMutablePointer<CChar>? = nil
        guard !llondiskcas_actioncache_put_for_digest(c_cas, llondiskcas_digest_ref_t(key), value.c_id, &c_err) else {
            throw LLOnDiskCASError(consuming: c_err!)
        }
    }

    public func cachePut(key: UnsafeBufferPointer<UInt8>, value: [UInt8]) throws {
        let dataID = try self.store(value)
        return try cachePut(key: key, value: dataID)
    }

    public func cacheGet(key: ObjectID) throws -> ObjectID? {
        let keyDigest = llondiskcas_objectid_get_digest(c_cas, key.c_id)
        return try cacheGet(key: keyDigest.buffer)
    }

    public func cacheGet(key: UnsafeBufferPointer<UInt8>) throws -> ObjectID? {
        var c_id = llondiskcas_objectid_t()
        var c_err: UnsafeMutablePointer<CChar>? = nil
        let result = llondiskcas_actioncache_get_for_digest(c_cas, llondiskcas_digest_ref_t(key), &c_id, &c_err)
        guard result != LLONDISKCAS_LOAD_RESULT_ERROR else {
            throw LLOnDiskCASError(consuming: c_err!)
        }
        if result == LLONDISKCAS_LOAD_RESULT_NOTFOUND {
            return nil
        }
        return ObjectID(c_id)
    }

    public func cacheLoad(key: ObjectID) throws -> LoadedObject? {
        let keyDigest = llondiskcas_objectid_get_digest(c_cas, key.c_id)
        return try cacheLoad(key: keyDigest.buffer)
    }

    public func cacheLoad(key: UnsafeBufferPointer<UInt8>) throws -> LoadedObject? {
        guard let id = try cacheGet(key: key) else {
            return nil
        }
        return try self.loadObject(id)
    }
}

public class LLOnDiskCAS {
    public let unmanaged: UnmanagedLLOnDiskCAS

    public init(path: String, sizeLimit: Int? = nil) throws {
        self.unmanaged = try UnmanagedLLOnDiskCAS.create(path: path, sizeLimit: sizeLimit)
    }

    deinit {
        self.unmanaged.dispose()
    }

    public func parseDigest(_ printDigest: String) throws -> [UInt8] {
        return try unmanaged.parseDigest(printDigest)
    }

    public func printDigest(_ bytes: some Sequence<UInt8>) throws -> String {
        return try unmanaged.printDigest(bytes)
    }

    public func objectID(forDigest bytes: some Sequence<UInt8>) throws -> ObjectID {
        return try unmanaged.objectID(forDigest: bytes)
    }

    public func contains(id: ObjectID) -> Bool {
        return unmanaged.contains(id: id)
    }

    public func loadObject(_ id: ObjectID) throws -> LoadedObject? {
        return try unmanaged.loadObject(id)
    }

    public func store(
        refs: [ObjectID],
        data: some Sequence<UInt8>
    ) throws -> ObjectID {
        return try unmanaged.store(refs: refs, data: data)
    }

    public func store(
        knownID id: ObjectID,
        refs: [ObjectID],
        data: some Sequence<UInt8>
    ) throws {
        return try unmanaged.store(knownID: id, refs: refs, data: data)
    }

    public func store(_ data: UnsafeRawBufferPointer) throws -> ObjectID {
        return try unmanaged.store(data)
    }

    public func store(_ data: [UInt8]) throws -> ObjectID {
        return try unmanaged.store(data)
    }

    public func store(_ data: some Sequence<UInt8>) throws -> ObjectID {
        return try unmanaged.store(data)
    }

    public func storeFile(
        knownID id: ObjectID,
        filePath: String
    ) throws {
        return try unmanaged.storeFile(knownID: id, filePath: filePath)
    }

    public func storeFile(filePath: String) throws -> ObjectID {
        return try unmanaged.storeFile(filePath: filePath)
    }

    public func cachePut(key: ObjectID, value: ObjectID) throws {
        return try unmanaged.cachePut(key: key, value: value)
    }

    public func cachePut(key: UnsafeBufferPointer<UInt8>, value: ObjectID) throws {
        return try unmanaged.cachePut(key: key, value: value)
    }

    public func cachePut(key: UnsafeBufferPointer<UInt8>, value: [UInt8]) throws {
        return try unmanaged.cachePut(key: key, value: value)
    }

    public func cacheGet(key: ObjectID) throws -> ObjectID? {
        return try unmanaged.cacheGet(key: key)
    }

    public func cacheGet(key: UnsafeBufferPointer<UInt8>) throws -> ObjectID? {
        return try unmanaged.cacheGet(key: key)
    }

    public func cacheLoad(key: ObjectID) throws -> LoadedObject? {
        return try unmanaged.cacheLoad(key: key)
    }

    public func cacheLoad(key: UnsafeBufferPointer<UInt8>) throws -> LoadedObject? {
        return try unmanaged.cacheLoad(key: key)
    }
}
