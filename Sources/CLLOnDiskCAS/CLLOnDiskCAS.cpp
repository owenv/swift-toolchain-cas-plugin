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

#include "CLLOnDiskCAS.h"
#include "LLOnDiskCASContext.h"
#include "OnDiskCommon.h"
#include "llvm/ADT/ScopeExit.h"
#include "llvm/ADT/SmallString.h"
#include "llvm/CAS/OnDiskKeyValueDB.h"
#include "llvm/CAS/UnifiedOnDiskCache.h"
#include "llvm/Support/CBindingWrapping.h"
#include "llvm/Support/Errc.h"
#include "llvm/Support/FileSystem.h"
#include "llvm/Support/Path.h"

using namespace llvm;
using namespace llvm::cas;
using namespace llvm::cas::ondisk;
using namespace llondiskcas;

static Expected<ObjectID> cachePut(OnDiskKeyValueDB &DB, ArrayRef<uint8_t> Key,
                                   ObjectID ID) {
  auto Value = UnifiedOnDiskCache::getValueFromObjectID(ID);
  auto Result = DB.put(Key, Value);
  if (!Result)
    return Result.takeError();
  return UnifiedOnDiskCache::getObjectIDFromValue(*Result);
}

static Expected<std::optional<ObjectID>> cacheGet(OnDiskKeyValueDB &DB,
                                                  ArrayRef<uint8_t> Key) {
  auto Result = DB.get(Key);
  if (!Result)
    return Result.takeError();
  if (!*Result)
    return std::nullopt;
  return UnifiedOnDiskCache::getObjectIDFromValue(**Result);
}

static char *copyNewMallocString(StringRef Str) {
  char *c_str = (char *)malloc(Str.size() + 1);
  std::uninitialized_copy(Str.begin(), Str.end(), c_str);
  c_str[Str.size()] = '\0';
  return c_str;
}

template <typename ResT>
static ResT reportError(Error &&E, char **error, ResT Result = ResT()) {
  if (error)
    *error = copyNewMallocString(toString(std::move(E)));
  return Result;
}

void llondiskcas_string_dispose(char *str) { free(str); }

namespace {

DEFINE_SIMPLE_CONVERSION_FUNCTIONS(UnifiedOnDiskCache, llondiskcas_t)

} // namespace

llondiskcas_t llondiskcas_create(const char *path, size_t size_limit,
                                 char **error) {
  Expected<std::unique_ptr<UnifiedOnDiskCache>> DB = UnifiedOnDiskCache::open(
      path, size_limit ? std::optional(size_limit) : std::nullopt,
      LLOnDiskCASContext::getHashName(), sizeof(DigestTy));
  if (!DB)
    return reportError<llondiskcas_t>(DB.takeError(), error);
  return wrap(DB->release());
}

void llondiskcas_dispose(llondiskcas_t c_cas) { delete unwrap(c_cas); }

uint64_t llondiskcas_cas_get_ondisk_size(llondiskcas_t c_cas) {
  return unwrap(c_cas)->getStorageSize();
}

void llondiskcas_cas_set_ondisk_size_limit(llondiskcas_t c_cas,
                                           uint64_t size_limit) {
  std::optional<uint64_t> SizeLimit;
  if (size_limit > 0) {
    SizeLimit = size_limit;
  }
  unwrap(c_cas)->setSizeLimit(SizeLimit);
}

bool llondiskcas_cas_prune_ondisk_data(llondiskcas_t c_cas, char **error) {
  if (Error E = unwrap(c_cas)->collectGarbage())
    return reportError(std::move(E), error, true);
  return false;
}

static void hashObject(ArrayRef<ArrayRef<uint8_t>> Refs, ArrayRef<char> Data,
                       SmallVectorImpl<uint8_t> &Result) {
  DigestTy Digest = LLOnDiskCASContext::hashObject(Data, Refs);
  Result.assign(Digest.begin(), Digest.end());
}

bool llondiskcas_cas_validate(llondiskcas_t c_cas, bool check_hash,
                              char **error) {
  if (Error E = unwrap(c_cas)->getGraphDB().validate(check_hash, hashObject))
    return reportError(std::move(E), error, true);
  return false;
}

bool llondiskcas_actioncache_validate(llondiskcas_t c_cas, char **error) {
  if (Error E = unwrap(c_cas)->validateActionCache())
    return reportError(std::move(E), error, true);
  return false;
}

static llondiskcas_validation_result_t
toValidationResult(Expected<ValidationResult> Result, char **error) {
  if (!Result)
    return reportError(Result.takeError(), error,
                       LLONDISKCAS_VALIDATION_RESULT_ERROR);
  switch (*Result) {
  case ValidationResult::Valid:
    return LLONDISKCAS_VALIDATION_RESULT_VALID;
  case ValidationResult::Recovered:
    return LLONDISKCAS_VALIDATION_RESULT_RECOVERED;
  case ValidationResult::Skipped:
    return LLONDISKCAS_VALIDATION_RESULT_SKIPPED;
  }
  llvm_unreachable("unknown ValidationResult value");
}

llondiskcas_validation_result_t
llondiskcas_validate_if_needed(const char *path, bool check_hash, bool force,
                               char **error) {
  return toValidationResult(
      UnifiedOnDiskCache::validateIfNeeded(
          path, LLOnDiskCASContext::getHashName(), sizeof(DigestTy), check_hash,
          hashObject, force),
      error);
}

llondiskcas_validation_result_t
llondiskcas_recover_ondisk_data(const char *path, char **error) {
  return toValidationResult(UnifiedOnDiskCache::recover(path), error);
}

bool llondiskcas_digest_parse(llondiskcas_t c_cas, const char *printed_digest,
                              llondiskcas_digest_array_t *out_p, char **error) {
  Expected<DigestTy> Digest = LLOnDiskCASContext::parseDigest(printed_digest);
  if (!Digest)
    return reportError(Digest.takeError(), error, true);
  static_assert(sizeof(DigestTy) == sizeof(llondiskcas_digest_array_t),
                "mismatched hash sizes!");
  std::uninitialized_copy(Digest->begin(), Digest->end(), out_p->data);
  return false;
}

static char *copyPrintedDigest(ArrayRef<uint8_t> Digest) {
  SmallString<91> PrintDigest;
  raw_svector_ostream OS(PrintDigest);
  LLOnDiskCASContext::printDigest(Digest, OS);
  return copyNewMallocString(PrintDigest);
}

bool llondiskcas_digest_print(llondiskcas_t c_cas,
                              llondiskcas_digest_ref_t c_digest,
                              char **printed_id, char **error) {
  *printed_id = copyPrintedDigest(ArrayRef(c_digest.data, c_digest.size));
  return false;
}

llondiskcas_digest_array_t
llondiskcas_digest_object(llondiskcas_t c_cas, llondiskcas_data_t c_data,
                          const llondiskcas_objectid_t *c_refs,
                          size_t c_refs_count) {
  auto &CAS = unwrap(c_cas)->getGraphDB();

  ArrayRef Data((const char *)c_data.data, c_data.size);
  SmallVector<ArrayRef<uint8_t>, 8> RefDigests;
  RefDigests.reserve(c_refs_count);
  for (unsigned I = 0; I != c_refs_count; ++I) {
    ObjectID Ref = ObjectID::fromOpaqueData(c_refs[I].opaque);
    RefDigests.push_back(CAS.getDigest(Ref));
  }
  DigestTy Digest = LLOnDiskCASContext::hashObject(Data, RefDigests);
  llondiskcas_digest_array_t c_digest;
  static_assert(sizeof(DigestTy) == sizeof(llondiskcas_digest_array_t),
                "mismatched hash sizes!");
  std::uninitialized_copy(Digest.begin(), Digest.end(), c_digest.data);
  return c_digest;
}

bool llondiskcas_cas_get_objectid(llondiskcas_t c_cas,
                                  llondiskcas_digest_ref_t c_digest,
                                  llondiskcas_objectid_t *c_id_p,
                                  char **error) {
  auto &CAS = unwrap(c_cas)->getGraphDB();
  auto ID = CAS.getReference(ArrayRef(c_digest.data, c_digest.size));
  if (!ID)
    return reportError(ID.takeError(), error, true);

  *c_id_p = llondiskcas_objectid_t{ID->getOpaqueData()};
  return false;
}

llondiskcas_digest_ref_t
llondiskcas_objectid_get_digest(llondiskcas_t c_cas,
                                llondiskcas_objectid_t c_id) {
  auto &CAS = unwrap(c_cas)->getGraphDB();
  ObjectID ID = ObjectID::fromOpaqueData(c_id.opaque);
  ArrayRef<uint8_t> Digest = CAS.getDigest(ID);
  return llondiskcas_digest_ref_t{Digest.data(), Digest.size()};
}

char *_Nonnull llondiskcas_objectid_print_digest(llondiskcas_t c_cas,
                                                 llondiskcas_objectid_t c_id) {
  auto &CAS = unwrap(c_cas)->getGraphDB();
  ObjectID ID = ObjectID::fromOpaqueData(c_id.opaque);
  return copyPrintedDigest(CAS.getDigest(ID));
}

bool llondiskcas_cas_contains_object(llondiskcas_t c_cas,
                                     llondiskcas_objectid_t c_id) {
  auto &CAS = unwrap(c_cas)->getGraphDB();
  ObjectID ID = ObjectID::fromOpaqueData(c_id.opaque);
  return CAS.containsObject(ID);
}

llondiskcas_load_result_t
llondiskcas_cas_load_object(llondiskcas_t c_cas, llondiskcas_objectid_t c_id,
                            llondiskcas_loaded_object_t *c_obj_p,
                            char **error) {
  auto &CAS = unwrap(c_cas)->getGraphDB();
  ObjectID ID = ObjectID::fromOpaqueData(c_id.opaque);
  Expected<std::optional<ondisk::ObjectHandle>> ObjOpt = CAS.load(ID);
  if (!ObjOpt)
    return reportError(ObjOpt.takeError(), error,
                       LLONDISKCAS_LOAD_RESULT_ERROR);
  if (!*ObjOpt)
    return LLONDISKCAS_LOAD_RESULT_NOTFOUND;

  ondisk::ObjectHandle Obj = **ObjOpt;
  *c_obj_p = llondiskcas_loaded_object_t{Obj.getOpaqueData()};
  return LLONDISKCAS_LOAD_RESULT_SUCCESS;
}

bool llondiskcas_cas_store_object(llondiskcas_t c_cas,
                                  llondiskcas_data_t c_data,
                                  const llondiskcas_objectid_t *c_refs,
                                  size_t c_refs_count,
                                  llondiskcas_objectid_t *c_id_p,
                                  char **error) {
  auto &CAS = unwrap(c_cas)->getGraphDB();

  ArrayRef Data((const char *)c_data.data, c_data.size);
  SmallVector<ObjectID, 64> Refs;
  Refs.reserve(c_refs_count);
  for (unsigned I = 0; I != c_refs_count; ++I) {
    Refs.push_back(ObjectID::fromOpaqueData(c_refs[I].opaque));
  }

  SmallVector<ArrayRef<uint8_t>, 8> RefDigests;
  RefDigests.reserve(c_refs_count);
  for (ObjectID Ref : Refs)
    RefDigests.push_back(CAS.getDigest(Ref));
  DigestTy Digest = LLOnDiskCASContext::hashObject(Data, RefDigests);
  auto StoredID = CAS.getReference(Digest);
  if (!StoredID)
    return reportError(StoredID.takeError(), error, true);

  if (Error E = CAS.store(*StoredID, Refs, Data))
    return reportError(std::move(E), error, true);
  *c_id_p = llondiskcas_objectid_t{StoredID->getOpaqueData()};
  return false;
}

bool llondiskcas_cas_store_object_for_id(llondiskcas_t c_cas,
                                         llondiskcas_objectid_t c_known_id,
                                         llondiskcas_data_t c_data,
                                         const llondiskcas_objectid_t *c_refs,
                                         size_t c_refs_count, char **error) {
  auto &CAS = unwrap(c_cas)->getGraphDB();

  ObjectID StoredID = ObjectID::fromOpaqueData(c_known_id.opaque);
  ArrayRef Data((const char *)c_data.data, c_data.size);
  SmallVector<ObjectID, 64> Refs;
  Refs.reserve(c_refs_count);
  for (unsigned I = 0; I != c_refs_count; ++I) {
    Refs.push_back(ObjectID::fromOpaqueData(c_refs[I].opaque));
  }

  if (Error E = CAS.store(StoredID, Refs, Data))
    return reportError(std::move(E), error, true);
  return false;
}

bool llondiskcas_cas_store_file_for_id(llondiskcas_t c_cas,
                                       llondiskcas_objectid_t c_known_id,
                                       const char *file_path, char **error) {
  auto &CAS = unwrap(c_cas)->getGraphDB();
  ObjectID StoredID = ObjectID::fromOpaqueData(c_known_id.opaque);
  if (Error E = CAS.storeFile(StoredID, file_path))
    return reportError(std::move(E), error, true);
  return false;
}

bool llondiskcas_cas_store_file(llondiskcas_t c_cas, const char *file_path,
                                llondiskcas_objectid_t *c_id_p, char **error) {
  auto &CAS = unwrap(c_cas)->getGraphDB();
  StringRef Path = file_path;

  auto Digest = LLOnDiskCASContext::hashFile(Path);
  if (!Digest)
    return reportError(Digest.takeError(), error, true);
  auto StoredID = CAS.getReference(*Digest);
  if (!StoredID)
    return reportError(StoredID.takeError(), error, true);

  if (Error E = CAS.storeFile(*StoredID, Path))
    return reportError(std::move(E), error, true);
  *c_id_p = llondiskcas_objectid_t{StoredID->getOpaqueData()};
  return false;
}

static Error storeBufferToFile(ArrayRef<char> Data, StringRef Path) {
  SmallString<256> TmpPath;
  SmallString<256> Model;
  Model += sys::path::parent_path(Path);
  sys::path::append(Model, "%%%%%%%.tmp");
  if (std::error_code EC = sys::fs::createUniqueFile(Model, TmpPath))
    return createFileError(Model, EC);
  auto RemoveTmpFile = scope_exit([&] {
    if (!TmpPath.empty())
      sys::fs::remove(TmpPath);
  });

  std::error_code EC;
  raw_fd_ostream FS(TmpPath, EC);
  if (EC)
    return createFileError(TmpPath, EC);
  FS.write(Data.begin(), Data.size());
  FS.close();
  if (FS.has_error())
    return createFileError(TmpPath, FS.error());

  if (std::error_code EC = sys::fs::rename(TmpPath, Path))
    return createFileError(Path, EC);
  TmpPath.clear();

  return Error::success();
}

static Error copyFromInternalDBFile(const OnDiskGraphDB::FileBackedData &FBData,
                                    StringRef Path) {
  // Optimized version using the underlying database file.
  assert(FBData.FileInfo.has_value());

  llondiskcas::UniqueTempFile UniqueTmp;
  auto ExpectedPath = UniqueTmp.createAndCopyFrom(sys::path::parent_path(Path),
                                                  FBData.FileInfo->FilePath);
  if (!ExpectedPath)
    return ExpectedPath.takeError();
  StringRef TmpPath = *ExpectedPath;

  if (FBData.FileInfo->IsFileNulTerminated) {
    // Remove the nul terminator.
    int FD;
    if (std::error_code EC =
            sys::fs::openFileForWrite(TmpPath, FD, sys::fs::CD_OpenExisting))
      return createFileError(TmpPath, EC);
    auto CloseFile = scope_exit([&FD] {
      sys::fs::file_t File = sys::fs::convertFDToNativeFile(FD);
      sys::fs::closeFile(File);
    });
    if (std::error_code EC = sys::fs::resize_file(FD, FBData.Data.size()))
      return createFileError(TmpPath, EC);
  }

  if (Error E = UniqueTmp.renameTo(Path))
    return E;

  return Error::success();
}

bool llondiskcas_cas_export_data_to_filepath(llondiskcas_t c_cas,
                                             llondiskcas_loaded_object_t c_obj,
                                             const char *file_path,
                                             char **error) {
  auto &CAS = unwrap(c_cas)->getGraphDB();
  StringRef Path = file_path;

  auto FBData =
      CAS.getInternalFileBackedObjectData(ondisk::ObjectHandle(c_obj.opaque));
  if (!FBData.FileInfo.has_value()) {
    if (Error E = storeBufferToFile(FBData.Data, Path))
      return reportError(std::move(E), error, true);
    return false;
  }

  if (Error E = copyFromInternalDBFile(FBData, Path))
    return reportError(std::move(E), error, true);
  return false;
}

llondiskcas_data_t
llondiskcas_loaded_object_get_data(llondiskcas_t c_cas,
                                   llondiskcas_loaded_object_t c_obj) {
  auto &CAS = unwrap(c_cas)->getGraphDB();
  ondisk::ObjectHandle Obj = ondisk::ObjectHandle(c_obj.opaque);
  auto Data = CAS.getObjectData(Obj);
  return llondiskcas_data_t{Data.data(), Data.size()};
}

llondiskcas_object_refs_t
llondiskcas_loaded_object_get_refs(llondiskcas_t c_cas,
                                   llondiskcas_loaded_object_t c_obj) {
  auto &CAS = unwrap(c_cas)->getGraphDB();
  ondisk::ObjectHandle Obj = ondisk::ObjectHandle(c_obj.opaque);
  auto Refs = CAS.getObjectRefs(Obj);
  return llondiskcas_object_refs_t{Refs.begin().getOpaqueData(),
                                   Refs.end().getOpaqueData()};
}

llondiskcas_data_t llondiskcas_loaded_object_get_internal_filebacked_data(
    llondiskcas_t c_cas, llondiskcas_loaded_object_t c_obj, char **out_filepath,
    bool *out_file_is_nulterminated) {
  auto &CAS = unwrap(c_cas)->getGraphDB();
  ondisk::ObjectHandle Obj = ondisk::ObjectHandle(c_obj.opaque);
  ondisk::OnDiskGraphDB::FileBackedData FBData =
      CAS.getInternalFileBackedObjectData(Obj);
  if (FBData.FileInfo) {
    *out_filepath = copyNewMallocString(FBData.FileInfo->FilePath);
    *out_file_is_nulterminated = FBData.FileInfo->IsFileNulTerminated;
  } else {
    *out_filepath = nullptr;
    *out_file_is_nulterminated = false;
  }
  return llondiskcas_data_t{FBData.Data.data(), FBData.Data.size()};
}

size_t llondiskcas_object_refs_get_count(llondiskcas_t c_cas,
                                         llondiskcas_object_refs_t c_refs) {
  auto B = object_refs_iterator::fromOpaqueData(c_refs.opaque_b);
  auto E = object_refs_iterator::fromOpaqueData(c_refs.opaque_e);
  return E - B;
}

llondiskcas_objectid_t
llondiskcas_object_refs_get_id(llondiskcas_t c_cas,
                               llondiskcas_object_refs_t c_refs, size_t index) {
  auto RefsI = object_refs_iterator::fromOpaqueData(c_refs.opaque_b);
  ObjectID Ref = *(RefsI + index);
  return llondiskcas_objectid_t{Ref.getOpaqueData()};
}

llondiskcas_load_result_t llondiskcas_actioncache_get_for_digest(
    llondiskcas_t c_cas, llondiskcas_digest_ref_t key,
    llondiskcas_objectid_t *p_value, char **error) {
  auto &DB = *unwrap(c_cas);
  ArrayRef Key(key.data, key.size);
  std::optional<ObjectID> Value;
  if (Error E = cacheGet(DB.getKeyValueDB(), Key).moveInto(Value))
    return reportError(std::move(E), error, LLONDISKCAS_LOAD_RESULT_ERROR);
  if (!Value)
    return LLONDISKCAS_LOAD_RESULT_NOTFOUND;
  *p_value = llondiskcas_objectid_t{Value->getOpaqueData()};
  return LLONDISKCAS_LOAD_RESULT_SUCCESS;
}

bool llondiskcas_actioncache_put_for_digest(llondiskcas_t c_cas,
                                            llondiskcas_digest_ref_t key,
                                            llondiskcas_objectid_t c_value,
                                            char **error) {
  auto &DB = *unwrap(c_cas);
  ObjectID Value = ObjectID::fromOpaqueData(c_value.opaque);
  ArrayRef Key(key.data, key.size);
  Expected<ObjectID> Ret = cachePut(DB.getKeyValueDB(), Key, Value);
  if (!Ret)
    return reportError(Ret.takeError(), error, true);
  if (*Ret != Value)
    return reportError(
        createStringError(errc::invalid_argument, "cache poisoned"), error,
        true);
  return false;
}
