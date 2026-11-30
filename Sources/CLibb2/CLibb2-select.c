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

// The libb2 sources live outside this target directory so that SwiftPM does not
// also compile them as separate translation units; exactly one implementation
// is pulled in here.
#if __x86_64__
#include "../../ThirdParty/libb2/src/blake2b.c"
#else
#include "../../ThirdParty/libb2/src/blake2b-ref.c"
#endif
