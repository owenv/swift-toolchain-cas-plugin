//===- OnDiskCommon.h -------------------------------------------*- C++ -*-===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#ifndef LLONDISKCAS_ONDISKCOMMON_H
#define LLONDISKCAS_ONDISKCOMMON_H

#include "llvm/ADT/SmallString.h"
#include "llvm/Support/Error.h"

namespace llondiskcas {

/// Helper RAII class for copying a file to a unique file path. At destruction
/// time it will delete any new temporary files created.
class UniqueTempFile {
public:
  UniqueTempFile() = default;
  ~UniqueTempFile();

  /// Create a new unique file path under \p ParentPath and copy the contents
  /// of \p CopyFromPath into it. It will use file cloning when applicable.
  ///
  /// \returns the new unique file path.
  llvm::Expected<llvm::StringRef>
  createAndCopyFrom(llvm::StringRef ParentPath, llvm::StringRef CopyFromPath);

  /// Rename the new unique file to \p RenameToPath. This is useful to indicate
  /// that the unique file doesn't need to be cleared at destruction time.
  llvm::Error renameTo(llvm::StringRef RenameToPath);

private:
  llvm::SmallString<256> TmpPath;
  llvm::SmallString<256> UniqueTmpPath;
};

} // namespace llondiskcas

#endif // LLONDISKCAS_ONDISKCOMMON_H
