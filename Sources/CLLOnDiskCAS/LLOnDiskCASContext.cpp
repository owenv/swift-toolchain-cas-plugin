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

#include "LLOnDiskCASContext.h"
#include "blake2/blake2.h"
#include "llvm/ADT/SmallString.h"
#include "llvm/Support/Base64.h"
#include "llvm/Support/Errc.h"
#include "llvm/Support/FileSystem.h"

using namespace llvm;
using namespace llondiskcas;

// NOTE: Functionality here (hashing/printing/parsing digests) is duplicated by
// the other implementations of this CAS identifier scheme, so a change here is
// a wire-format change that has to be made in lockstep with them. While
// unlikely to change, it would be ideal to access the functionality from a
// common place and avoid duplication.

static std::string sanitizedEncodeBase64(ArrayRef<uint8_t> Bytes) {
  std::string B64 = encodeBase64(Bytes);
  std::replace(B64.begin(), B64.end(), '+', '-');
  std::replace(B64.begin(), B64.end(), '/', '_');
  return B64;
}

static Error sanitizedDecodeBase64(StringRef Input, std::vector<char> &Output) {
  SmallString<90> B64(Input);
  std::replace(B64.begin(), B64.end(), '-', '+');
  std::replace(B64.begin(), B64.end(), '_', '/');
  return decodeBase64(B64, Output);
}

Expected<DigestTy> LLOnDiskCASContext::parseDigest(StringRef PrintedDigest) {
  // Test for the kind in the first position.
  if (LLVM_UNLIKELY(!PrintedDigest.consume_front("0")))
    return createStringError(errc::invalid_argument,
                             "invalid kind for cas-id hash '" + PrintedDigest +
                                 "'");
  // Test for "~" in the second position.
  if (LLVM_UNLIKELY(!PrintedDigest.consume_front("~")))
    return createStringError(errc::invalid_argument,
                             "missing '~' for cas-id hash '" + PrintedDigest +
                                 "'");

  std::vector<char> Binary;
  if (Error E = sanitizedDecodeBase64(PrintedDigest, Binary))
    return E;

  if (Binary.size() != sizeof(DigestTy) - 1)
    return createStringError(errc::invalid_argument,
                             "wrong size for cas-id hash '" + PrintedDigest +
                                 "'");

  DigestTy Digest;
  Digest[0] = 0;
  std::uninitialized_copy(Binary.begin(), Binary.end(), Digest.data() + 1);
  return Digest;
}

void LLOnDiskCASContext::printDigest(ArrayRef<uint8_t> Digest, raw_ostream &OS) {
  OS << "0~" << sanitizedEncodeBase64(Digest.drop_front());
}

DigestTy LLOnDiskCASContext::hashObject(ArrayRef<char> Data,
                                     ArrayRef<ArrayRef<uint8_t>> RefDigests) {
  blake2b_state State;
  blake2b_init(&State, 64);
  for (ArrayRef<uint8_t> Ref : RefDigests) {
    assert(Ref.size() == sizeof(DigestTy) &&
           "Expected object ref to match the digest hash size");
    blake2b_update(&State, Ref.data(), Ref.size());
  }
  blake2b_update(&State, (const uint8_t *)Data.data(), Data.size());

  DigestTy Digest;
  Digest[0] = 0;
  blake2b_final(&State, Digest.data() + 1, Digest.size() - 1);
  return Digest;
}

Expected<DigestTy> LLOnDiskCASContext::hashFile(StringRef FilePath) {
  sys::fs::file_t FD;
  if (Error E = sys::fs::openNativeFileForRead(FilePath).moveInto(FD))
    return E;

  blake2b_state State;
  blake2b_init(&State, 64);

  size_t ChunkSize = sys::fs::DefaultReadChunkSize;
  SmallVector<char, 0> Buffer;
  Buffer.resize_for_overwrite(ChunkSize);
  for (;;) {
    Expected<size_t> ReadBytes =
        sys::fs::readNativeFile(FD, MutableArrayRef(Buffer.begin(), ChunkSize));
    if (!ReadBytes)
      return ReadBytes.takeError();
    if (*ReadBytes == 0)
      break;
    blake2b_update(&State, (const uint8_t *)Buffer.data(), *ReadBytes);
  }

  DigestTy Digest;
  Digest[0] = 0;
  blake2b_final(&State, Digest.data() + 1, Digest.size() - 1);
  return Digest;
}
