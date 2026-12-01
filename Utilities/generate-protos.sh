#!/bin/bash
##===----------------------------------------------------------------------===##
##
## This source file is part of the Swift open source project
##
## Copyright (c) 2026 Apple Inc. and the Swift project authors
## Licensed under Apache License v2.0
##
## See https://swift.org/LICENSE.txt for license information
## See https://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
##
## SPDX-License-Identifier: Apache-2.0
##
##===----------------------------------------------------------------------===##

# Regenerates the checked-in Swift sources for the service's `.proto` files.

set -euo pipefail

cd "$(dirname "$0")/.."

protoc="${PROTOC:-protoc}"
model_dir=Sources/CompilationCacheServiceModel
plugin_dir=Sources/ToolchainCASPlugin

"$protoc" --proto_path="$model_dir" \
    --swift_out="$model_dir" \
    --swift_opt=Visibility=Public,FileNaming=FullPath \
    --grpc-swift-2_out="$model_dir" \
    --grpc-swift-2_opt=Client=true,Server=true,Visibility=Public,FileNaming=FullPath \
    "$model_dir"/compilation_caching_*.proto

"$protoc" --proto_path="$plugin_dir" \
    --swift_out="$plugin_dir" \
    --swift_opt=Visibility=Public,FileNaming=FullPath \
    "$plugin_dir"/service_cache_value.proto
