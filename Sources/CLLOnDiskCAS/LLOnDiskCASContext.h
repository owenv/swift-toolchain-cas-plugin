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

#ifndef LLONDISKCAS_LLONDISKCASCONTEXT_H
#define LLONDISKCAS_LLONDISKCASCONTEXT_H

#include "CLLOnDiskCAS.h"
#include "llvm/Support/Error.h"

namespace llondiskcas {

using DigestTy = std::array<uint8_t, 65>;

class LLOnDiskCASContext {
public:
  /// Identifies the hashing algorithm in the on-disk database.
  static llvm::StringRef getHashName() { return LLONDISKCAS_NAME; }

  static llvm::Expected<DigestTy> parseDigest(llvm::StringRef PrintedDigest);
  static void printDigest(llvm::ArrayRef<uint8_t> Digest, llvm::raw_ostream &OS);

  static DigestTy hashObject(llvm::ArrayRef<char> Data,
                             llvm::ArrayRef<llvm::ArrayRef<uint8_t>> RefDigests);

  static llvm::Expected<DigestTy> hashFile(llvm::StringRef FilePath);
};

} // namespace llondiskcas

#endif // LLONDISKCAS_LLONDISKCASCONTEXT_H
