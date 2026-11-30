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

#ifndef LLONDISKCAS_C_H
#define LLONDISKCAS_C_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
#define LLONDISKCAS_BEGIN_DECLS extern "C" {
#define LLONDISKCAS_END_DECLS }
#else
#define LLONDISKCAS_BEGIN_DECLS
#define LLONDISKCAS_END_DECLS
#endif

#ifndef LLONDISKCAS_PUBLIC
#ifdef _WIN32
#ifdef libLLOnDiskCAS_EXPORTS
#define LLONDISKCAS_PUBLIC __declspec(dllexport)
#else
#define LLONDISKCAS_PUBLIC __declspec(dllimport)
#endif
#else
#define LLONDISKCAS_PUBLIC
#endif
#endif

// Imports an opaque C handle as a distinct, `Sendable` Swift type. The on-disk
// CAS's C implementation is thread-safe, so its handle is safe to share across
// concurrency domains.
#if __has_attribute(swift_newtype) && __has_attribute(swift_attr)
#define LLONDISKCAS_SENDABLE __attribute__((swift_newtype(struct))) __attribute__((swift_attr("@Sendable")))
#else
#define LLONDISKCAS_SENDABLE
#endif

/**
 * The name of this CAS implementation. It is the hash name of the on-disk
 * database, and the plugin keeps the database in a sub-directory of this name
 * inside the client's on-disk path.
 */
#define LLONDISKCAS_NAME "swift-toolchain-cas"

LLONDISKCAS_BEGIN_DECLS

typedef struct llondiskcas_s *llondiskcas_t LLONDISKCAS_SENDABLE;

/**
 * Buffer pointer to digest hash bytes.
 */
typedef struct {
  const uint8_t *_Nonnull data;
  size_t size;
} llondiskcas_digest_ref_t;

/**
 * Array for digest hash bytes.
 */
typedef struct {
  uint8_t data[65];
} llondiskcas_digest_array_t;

/**
 * Data buffer for stored CAS objects.
 */
typedef struct {
  const void *_Nullable data;
  size_t size;
} llondiskcas_data_t;

/**
 * Identifier for a CAS object.
 */
typedef struct {
  uint64_t opaque;
} llondiskcas_objectid_t;

/**
 * A loaded CAS object.
 */
typedef struct {
  uint64_t opaque;
} llondiskcas_loaded_object_t;

/**
 * Object references for a CAS object.
 */
typedef struct {
  uint64_t opaque_b;
  uint64_t opaque_e;
} llondiskcas_object_refs_t;

/**
 * Return values for a load operation.
 */
typedef enum {
  /**
   * The object was found.
   */
  LLONDISKCAS_LOAD_RESULT_SUCCESS = 0,

  /**
   * The object was not found.
   */
  LLONDISKCAS_LOAD_RESULT_NOTFOUND = 1,

  /**
   * An error occurred.
   */
  LLONDISKCAS_LOAD_RESULT_ERROR = 2,
} llondiskcas_load_result_t;

/**
 * Return values for \c llondiskcas_validate_if_needed and
 * \c llondiskcas_recover_ondisk_data.
 */
typedef enum {
  /**
   * The data is valid.
   */
  LLONDISKCAS_VALIDATION_RESULT_VALID = 0,

  /**
   * The data was invalid, but was recovered.
   */
  LLONDISKCAS_VALIDATION_RESULT_RECOVERED = 1,

  /**
   * Validation or recovery was skipped, as it was not needed.
   */
  LLONDISKCAS_VALIDATION_RESULT_SKIPPED = 2,

  /**
   * An error occurred.
   */
  LLONDISKCAS_VALIDATION_RESULT_ERROR = 3,
} llondiskcas_validation_result_t;

/**
 * Releases memory of C string pointers provided by other functions.
 */
LLONDISKCAS_PUBLIC void llondiskcas_string_dispose(char *_Nonnull);

/**
 * Creates a new \c llondiskcas_t object. The objects returned from the other
 * functions are only valid to use while the \c llondiskcas_t object that they
 * came from is still valid.
 *
 * \param path to store the database resources.
 * \param size_limit optional size limit for the database. 0 means no limit.
 * \param error optional pointer to receive an error message if an error
 * occurred. If set, the memory it points to needs to be released via
 * \c llondiskcas_string_dispose.
 * \returns \c NULL if there was an error.
 */
LLONDISKCAS_PUBLIC llondiskcas_t _Nullable llondiskcas_create(
    const char *_Nonnull path, size_t size_limit,
    char *_Nullable *_Nullable error);

/**
 * Releases memory of \c llondiskcas_t. After calling this it is invalid to keep
 * using objects that originated from this \c llondiskcas_t instance.
 */
LLONDISKCAS_PUBLIC void llondiskcas_dispose(llondiskcas_t _Nonnull);

/**
 * Get the local storage size of the CAS/cache data in bytes.
 */
LLONDISKCAS_PUBLIC
uint64_t llondiskcas_cas_get_ondisk_size(llondiskcas_t _Nonnull);

/**
 * Set the size for limiting disk storage growth.
 */
LLONDISKCAS_PUBLIC void
llondiskcas_cas_set_ondisk_size_limit(llondiskcas_t _Nonnull,
                                      uint64_t size_limit);

/**
 * Prune local storage to reduce its size according to the desired size limit.
 * Pruning can happen concurrently with other operations.
 *
 * \returns true if there was an error, false otherwise.
 */
LLONDISKCAS_PUBLIC bool
llondiskcas_cas_prune_ondisk_data(llondiskcas_t _Nonnull,
                                  char *_Nullable *_Nullable error);

/**
 * Validates the on-disk CAS contents.
 *
 * \param check_hash if true, the hash of each object is recomputed and compared
 * against the one it is stored under.
 * \param error optional pointer to receive an error message if an error
 * occurred. If set, the memory it points to needs to be released via
 * \c llondiskcas_string_dispose.
 * \returns true if there was an error or the data is invalid, false otherwise.
 */
LLONDISKCAS_PUBLIC bool llondiskcas_cas_validate(llondiskcas_t _Nonnull,
                                                 bool check_hash,
                                                 char *_Nullable *_Nullable error);

/**
 * Validates the on-disk action cache contents.
 *
 * \param error optional pointer to receive an error message if an error
 * occurred. If set, the memory it points to needs to be released via
 * \c llondiskcas_string_dispose.
 * \returns true if there was an error or the data is invalid, false otherwise.
 */
LLONDISKCAS_PUBLIC bool
llondiskcas_actioncache_validate(llondiskcas_t _Nonnull,
                                 char *_Nullable *_Nullable error);

/**
 * Validates the on-disk CAS and action cache contents at \p path in-process,
 * if they have not been validated since the last system boot. A failed or
 * crashed validation is recorded as pending for
 * \c llondiskcas_recover_ondisk_data.
 *
 * \param path the directory of the database; no \c llondiskcas_t needs to be
 * created for it.
 * \param check_hash if true, the hash of each object is recomputed and compared
 * against the one it is stored under.
 * \param force if true, validation is performed even if it is not needed.
 * \param error optional pointer to receive an error message if an error
 * occurred. If set, the memory it points to needs to be released via
 * \c llondiskcas_string_dispose.
 * \returns \c LLONDISKCAS_VALIDATION_RESULT_VALID or
 * \c LLONDISKCAS_VALIDATION_RESULT_SKIPPED, or
 * \c LLONDISKCAS_VALIDATION_RESULT_ERROR if validation could not be performed
 * or the data is invalid.
 */
LLONDISKCAS_PUBLIC llondiskcas_validation_result_t
llondiskcas_validate_if_needed(const char *_Nonnull path, bool check_hash,
                               bool force, char *_Nullable *_Nullable error);

/**
 * Recovers from invalid on-disk CAS and action cache contents at \p path after
 * \c llondiskcas_validate_if_needed failed or crashed, by discarding them.
 * Recovery is skipped if the contents have been recovered or successfully
 * validated in the meantime.
 *
 * \param path the directory of the database; no \c llondiskcas_t needs to be
 * created for it.
 * \param error optional pointer to receive an error message if an error
 * occurred. If set, the memory it points to needs to be released via
 * \c llondiskcas_string_dispose.
 * \returns \c LLONDISKCAS_VALIDATION_RESULT_RECOVERED or
 * \c LLONDISKCAS_VALIDATION_RESULT_SKIPPED, or
 * \c LLONDISKCAS_VALIDATION_RESULT_ERROR if recovery could not be performed.
 */
LLONDISKCAS_PUBLIC llondiskcas_validation_result_t
llondiskcas_recover_ondisk_data(const char *_Nonnull path,
                                char *_Nullable *_Nullable error);

/**
 * Parses the printed digest and returns the digest hash bytes.
 *
 * \param printed_digest a C string that was previously provided by
 * \c llondiskcas_digest_print.
 * \param out_p pointer to a buffer for writing the digest bytes.
 * \param error optional pointer to receive an error message if an error
 * occurred. If set, the memory it points to needs to be released via
 * \c llondiskcas_string_dispose.
 * \returns true if there was an error, false otherwise.
 */
LLONDISKCAS_PUBLIC bool
llondiskcas_digest_parse(llondiskcas_t _Nonnull,
                         const char *_Nonnull printed_digest,
                         llondiskcas_digest_array_t *_Nonnull out_p,
                         char *_Nullable *_Nullable error);

/**
 * Returns a string for the given digest bytes that can be passed to
 * \c llondiskcas_digest_parse.
 *
 * \param printed_id pointer to receive the printed digest string. The memory it
 * points to needs to be released via \c llondiskcas_string_dispose.
 * \param error optional pointer to receive an error message if an error
 * occurred. If set, the memory it points to needs to be released via
 * \c llondiskcas_string_dispose.
 * \returns true if there was an error, false otherwise.
 */
LLONDISKCAS_PUBLIC bool
llondiskcas_digest_print(llondiskcas_t _Nonnull, llondiskcas_digest_ref_t,
                         char *_Nullable *_Nonnull printed_id,
                         char *_Nullable *_Nullable error);

LLONDISKCAS_PUBLIC llondiskcas_digest_array_t llondiskcas_digest_object(
    llondiskcas_t _Nonnull, llondiskcas_data_t,
    const llondiskcas_objectid_t *_Nullable refs, size_t refs_count);

/**
 * Provides the \c llondiskcas_objectid_t value for the given
 * \c llondiskcas_digest_ref_t.
 *
 * \param error optional pointer to receive an error message if an error
 * occurred. If set, the memory it points to needs to be released via
 * \c llondiskcas_string_dispose.
 * \returns true if there was an error, false otherwise.
 */
LLONDISKCAS_PUBLIC bool
llondiskcas_cas_get_objectid(llondiskcas_t _Nonnull, llondiskcas_digest_ref_t,
                             llondiskcas_objectid_t *_Nonnull,
                             char *_Nullable *_Nullable error);

/**
 * \returns the \c llondiskcas_digest_ref_t value for the given
 * \c llondiskcas_objectid_t.
 */
LLONDISKCAS_PUBLIC llondiskcas_digest_ref_t llondiskcas_objectid_get_digest(
    llondiskcas_t _Nonnull, llondiskcas_objectid_t);

/**
 * \returns string for the given digest bytes that can be passed to
 * \c llondiskcas_digest_parse. The memory it points to needs to be released via
 * \c llondiskcas_string_dispose.
 */
LLONDISKCAS_PUBLIC char *_Nonnull llondiskcas_objectid_print_digest(
    llondiskcas_t _Nonnull, llondiskcas_objectid_t);

/**
 * Checks whether a \c llondiskcas_objectid_t points to an existing object.
 *
 * \param error optional pointer to receive an error message if an error
 * occurred. If set, the memory it points to needs to be released via
 * \c llondiskcas_string_dispose.
 * \returns one of \c llondiskcas_load_result_t.
 */
LLONDISKCAS_PUBLIC bool llondiskcas_cas_contains_object(llondiskcas_t _Nonnull,
                                                        llondiskcas_objectid_t);

/**
 * Loads the object that \c llondiskcas_objectid_t points to.
 *
 * \param error optional pointer to receive an error message if an error
 * occurred. If set, the memory it points to needs to be released via
 * \c llondiskcas_string_dispose.
 * \returns one of \c llondiskcas_load_result_t.
 */
LLONDISKCAS_PUBLIC llondiskcas_load_result_t llondiskcas_cas_load_object(
    llondiskcas_t _Nonnull, llondiskcas_objectid_t,
    llondiskcas_loaded_object_t *_Nonnull, char *_Nullable *_Nullable error);

/**
 * Stores the object with the provided data buffer and \c llondiskcas_objectid_t
 * references, and provides its associated \c llondiskcas_objectid_t.
 *
 * \param refs pointer to array of \c llondiskcas_objectid_t. Can be \c NULL if
 * \p refs_count is 0.
 * \param refs_count number of \c llondiskcas_objectid_t objects in the array.
 * \param error optional pointer to receive an error message if an error
 * occurred. If set, the memory it points to needs to be released via
 * \c llondiskcas_string_dispose.
 * \returns true if there was an error, false otherwise.
 */
LLONDISKCAS_PUBLIC bool llondiskcas_cas_store_object(
    llondiskcas_t _Nonnull, llondiskcas_data_t,
    const llondiskcas_objectid_t *_Nullable refs, size_t refs_count,
    llondiskcas_objectid_t *_Nullable, char *_Nullable *_Nullable error);

/**
 * Like \c llondiskcas_cas_store_object but the associated
 * \c llondiskcas_objectid_t that refers to the stored CAS object is already
 * known and provided.
 */
LLONDISKCAS_PUBLIC bool llondiskcas_cas_store_object_for_id(
    llondiskcas_t _Nonnull, llondiskcas_objectid_t, llondiskcas_data_t,
    const llondiskcas_objectid_t *_Nullable refs, size_t refs_count,
    char *_Nullable *_Nullable error);

/**
 * Stores the file as a leaf object (no references) and associates it with the
 * provided \c llondiskcas_objectid_t.
 * references, and provides its associated \c llondiskcas_objectid_t.

 * \param file_path path to the file.
 * \param accept_ownership if true the caller transfers ownership of the file
 * to the \c llondiskcas_t instance; after a successful call the original file
 * is removed.
 */
LLONDISKCAS_PUBLIC bool llondiskcas_cas_store_file_for_id(
    llondiskcas_t _Nonnull, llondiskcas_objectid_t,
    const char *_Nonnull file_path, char *_Nullable *_Nullable error);

LLONDISKCAS_PUBLIC bool llondiskcas_cas_store_file(
    llondiskcas_t _Nonnull, const char *_Nonnull file_path,
    llondiskcas_objectid_t *_Nullable, char *_Nullable *_Nullable error);

LLONDISKCAS_PUBLIC bool llondiskcas_cas_export_data_to_filepath(
    llondiskcas_t _Nonnull, llondiskcas_loaded_object_t,
    const char *_Nonnull file_path, char *_Nullable *_Nullable error);

/**
 * \returns the data buffer of the provided \c llondiskcas_loaded_object_t. The
 * buffer pointer is 8-byte aligned and \c NULL terminated. The memory that the
 * buffer points to is valid for the lifetime of the \c llondiskcas_t object.
 */
LLONDISKCAS_PUBLIC llondiskcas_data_t llondiskcas_loaded_object_get_data(
    llondiskcas_t _Nonnull, llondiskcas_loaded_object_t);

/**
 * \returns the references of the provided \c llondiskcas_loaded_object_t.
 */
LLONDISKCAS_PUBLIC llondiskcas_object_refs_t llondiskcas_loaded_object_get_refs(
    llondiskcas_t _Nonnull, llondiskcas_loaded_object_t);

LLONDISKCAS_PUBLIC llondiskcas_data_t
llondiskcas_loaded_object_get_internal_filebacked_data(
    llondiskcas_t _Nonnull, llondiskcas_loaded_object_t,
    char *_Nullable *_Nonnull out_filepath,
    bool *_Nonnull out_file_is_nulterminated);

/**
 * \returns the number of references in the provided
 * \c llondiskcas_object_refs_t.
 */
LLONDISKCAS_PUBLIC
size_t llondiskcas_object_refs_get_count(llondiskcas_t _Nonnull,
                                         llondiskcas_object_refs_t);

/**
 * \returns the \c llondiskcas_objectid_t of the reference at \p index. It is
 * invalid to pass an index that is out of the range of references.
 */
LLONDISKCAS_PUBLIC llondiskcas_objectid_t llondiskcas_object_refs_get_id(
    llondiskcas_t _Nonnull, llondiskcas_object_refs_t, size_t index);

/**
 * Retrieves the \c llondiskcas_objectid_t value associated with a \p key.
 *
 * \param error optional pointer to receive an error message if an error
 * occurred. If set, the memory it points to needs to be released via
 * \c llondiskcas_string_dispose.
 * \returns one of \c llondiskcas_load_result_t.
 */
LLONDISKCAS_PUBLIC llondiskcas_load_result_t
llondiskcas_actioncache_get_for_digest(llondiskcas_t _Nonnull,
                                       llondiskcas_digest_ref_t key,
                                       llondiskcas_objectid_t *_Nonnull p_value,
                                       char *_Nullable *_Nullable error);

/**
 * Associates a \c llondiskcas_objectid_t \p value with a \p key. It is invalid
 * to set a different \p value to the same \p key.
 *
 * \param error optional pointer to receive an error message if an error
 * occurred. If set, the memory it points to needs to be released via
 * \c llondiskcas_string_dispose.
 * \returns true if there was an error, false otherwise.
 */
LLONDISKCAS_PUBLIC bool llondiskcas_actioncache_put_for_digest(
    llondiskcas_t _Nonnull, llondiskcas_digest_ref_t key,
    llondiskcas_objectid_t value, char *_Nullable *_Nullable error);

LLONDISKCAS_END_DECLS

#endif /* LLONDISKCAS_C_H */
