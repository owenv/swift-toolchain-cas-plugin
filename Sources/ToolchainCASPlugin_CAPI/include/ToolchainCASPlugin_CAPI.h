//===----------------------------------------------------------------------===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
// Adapted from llvm/include/llvm-c/CAS/PluginAPI_types.h.
//
//===----------------------------------------------------------------------===//

#ifndef TOOLCHAINCASPLUGIN_CAPI_H
#define TOOLCHAINCASPLUGIN_CAPI_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define LLCAS_VERSION_MAJOR 0
#define LLCAS_VERSION_MINOR 1

typedef void *llcas_cas_options_t;
typedef void *llcas_cas_t;

/**
 * Digest hash bytes.
 */
typedef struct {
  const uint8_t *_Nonnull data;
  size_t size;
} llcas_digest_t;

/**
 * Data buffer for stored CAS objects.
 */
typedef struct {
  const void *_Nullable data;
  size_t size;
} llcas_data_t;

/**
 * Identifier for a CAS object.
 */
typedef struct {
  uint64_t opaque;
} llcas_objectid_t;

/**
 * A loaded CAS object.
 */
typedef struct {
  uint64_t opaque;
} llcas_loaded_object_t;

/**
 * Object references for a CAS object.
 */
typedef struct {
  uint64_t opaque_b;
  uint64_t opaque_e;
} llcas_object_refs_t;

/**
 * Return values for a load operation.
 */
typedef enum {
  /**
   * The object was found.
   */
  LLCAS_LOOKUP_RESULT_SUCCESS = 0,

  /**
   * The object was not found.
   */
  LLCAS_LOOKUP_RESULT_NOTFOUND = 1,

  /**
   * An error occurred.
   */
  LLCAS_LOOKUP_RESULT_ERROR = 2,
} llcas_lookup_result_t;

/**
 * Return values for \c llcas_cas_validate_if_needed and
 * \c llcas_cas_recover_ondisk_data.
 */
typedef enum {
  /**
   * The data is valid.
   */
  LLCAS_VALIDATION_RESULT_VALID = 0,

  /**
   * The data was invalid, but was recovered.
   */
  LLCAS_VALIDATION_RESULT_RECOVERED = 1,

  /**
   * Validation or recovery was skipped, as it was not needed.
   */
  LLCAS_VALIDATION_RESULT_SKIPPED = 2,

  /**
   * An error occurred.
   */
  LLCAS_VALIDATION_RESULT_ERROR = 3,
} llcas_validation_result_t;

/**
 * Callback for \c llcas_cas_load_object_async.
 *
 * \param ctx pointer passed through from the \c llcas_cas_load_object_async
 * call.
 * \param error message if an error occurred. If set, the memory it points to
 * needs to be released via \c llcas_string_dispose.
 */
typedef void (*llcas_cas_load_object_cb)(void *_Nullable ctx, llcas_lookup_result_t,
                                         llcas_loaded_object_t, char *_Nullable error);

/**
 * Callback for \c llcas_actioncache_get_for_digest_async.
 *
 * \param ctx pointer passed through from the
 * \c llcas_actioncache_get_for_digest_async call.
 * \param error message if an error occurred. If set, the memory it points to
 * needs to be released via \c llcas_string_dispose.
 */
typedef void (*llcas_actioncache_get_cb)(void *_Nullable ctx, llcas_lookup_result_t,
                                         llcas_objectid_t, char *_Nullable error);

/**
 * Callback for \c llcas_actioncache_put_for_digest_async.
 *
 * \param ctx pointer passed through from the
 * \c llcas_actioncache_put_for_digest_async call.
 * \param error message if an error occurred. If set, the memory it points to
 * needs to be released via \c llcas_string_dispose.
 */
typedef void (*llcas_actioncache_put_cb)(void *_Nullable ctx, bool failed, char *_Nullable error);

#endif /* TOOLCHAINCASPLUGIN_CAPI_H */
