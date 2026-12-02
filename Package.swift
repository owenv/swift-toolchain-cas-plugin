// swift-tools-version: 6.3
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

import PackageDescription

let package = Package(
    name: "toolchain-cas-plugin",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "ToolchainCASPlugin",
            type: .dynamic,
            targets: ["ToolchainCASPlugin"]
        ),
        .library(
            name: "LLOnDiskCAS",
            targets: ["LLOnDiskCAS"]
        ),
    ],
    traits: [
        .trait(
            name: "GRPCSupport",
            description: "Support for connecting to a caching daemon via GRPC over a Unix domain socket"
        ),
        .default(enabledTraits: []),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-protobuf.git", from: "1.38.1"),
        .package(url: "https://github.com/grpc/grpc-swift-2.git", from: "2.0.0"),
        .package(url: "https://github.com/grpc/grpc-swift-nio-transport.git", from: "2.0.0"),
        .package(url: "https://github.com/grpc/grpc-swift-protobuf.git", from: "2.0.0"),
    ],

    targets: [
        // Vendored BLAKE2b sources.
        .target(
            name: "CLibb2",
            dependencies: [],
            cSettings: [
                .headerSearchPath("./")
            ]
        ),

        // LLVM sources vendored from llvm-project; see the `import-llvm` plugin.
        .target(
            name: "LLOnDiskCAS_LLVMSupport",
            dependencies: [],
            path: "ThirdParty/LLVMCAS/lib/LLVMSupport",
            exclude: [
                "Unix",
                "Windows",
            ],
            cSettings: [
                .define("NDEBUG", to: "1", .when(configuration: .release)),
                .unsafeFlags(["-Wno-shorten-64-to-32"], .when(platforms: [.macOS])),
            ],
            linkerSettings: [
                .linkedLibrary("ntdll", .when(platforms: [.windows]))
            ]
        ),
        .target(
            name: "LLOnDiskCAS_LLVMCAS",
            dependencies: [],
            path: "ThirdParty/LLVMCAS/lib/LLVMCAS",
            cSettings: [
                .define("NDEBUG", to: "1", .when(configuration: .release)),
                .unsafeFlags(["-Wno-shorten-64-to-32"], .when(platforms: [.macOS])),
            ]
        ),

        .target(
            name: "CLLOnDiskCAS",
            dependencies: [
                "LLOnDiskCAS_LLVMCAS",
                "LLOnDiskCAS_LLVMSupport",
                "CLibb2",
            ],
            cSettings: [
                .define("NDEBUG", to: "1", .when(configuration: .release)),
                .unsafeFlags(["-Wno-shorten-64-to-32"], .when(platforms: [.macOS])),
            ]
        ),

        .target(
            name: "LLOnDiskCAS",
            dependencies: [
                "CLLOnDiskCAS"
            ]
        ),

        .target(
            name: "CompilationCacheServiceModel",
            dependencies: [
                .product(name: "GRPCCore", package: "grpc-swift-2", condition: .when(traits: ["GRPCSupport"])),
                .product(name: "GRPCProtobuf", package: "grpc-swift-protobuf", condition: .when(traits: ["GRPCSupport"])),
                .product(name: "SwiftProtobuf", package: "swift-protobuf", condition: .when(traits: ["GRPCSupport"])),
            ],
            exclude: ["compilation_caching_cas.proto", "compilation_caching_kv.proto"]
        ),
        .target(
            name: "ToolchainCASPlugin_CAPI",
            dependencies: []
        ),
        .target(
            name: "ToolchainCASPlugin",
            dependencies: [
                .target(name: "CompilationCacheServiceModel", condition: .when(traits: ["GRPCSupport"])),
                "ToolchainCASPlugin_CAPI",
                "LLOnDiskCAS",
                .product(name: "GRPCCore", package: "grpc-swift-2", condition: .when(traits: ["GRPCSupport"])),
                .product(
                    name: "GRPCNIOTransportHTTP2Posix",
                    package: "grpc-swift-nio-transport",
                    condition: .when(traits: ["GRPCSupport"])
                ),
                .product(name: "SwiftProtobuf", package: "swift-protobuf", condition: .when(traits: ["GRPCSupport"])),
            ],
            exclude: ["service_cache_value.proto"]
        ),

        .testTarget(
            name: "CLibb2Tests",
            dependencies: ["CLibb2"]
        ),
        .testTarget(
            name: "LLOnDiskCASTests",
            dependencies: ["LLOnDiskCAS"]
        ),
        .testTarget(
            name: "ToolchainCASPluginTests",
            dependencies: [
                "ToolchainCASPlugin",
                .target(name: "CompilationCacheServiceModel", condition: .when(traits: ["GRPCSupport"])),
                .product(name: "GRPCCore", package: "grpc-swift-2", condition: .when(traits: ["GRPCSupport"])),
                .product(
                    name: "GRPCNIOTransportHTTP2Posix",
                    package: "grpc-swift-nio-transport",
                    condition: .when(traits: ["GRPCSupport"])
                ),
            ]
        ),

        .plugin(
            name: "ImportLLVM",
            capability: .command(
                intent: .custom(
                    verb: "import-llvm",
                    description: "Re-import the vendored LLVM sources from an llvm-project checkout."
                ),
                permissions: [
                    .writeToPackageDirectory(
                        reason: "to update the vendored LLVM sources in 'ThirdParty/LLVMCAS'"
                    )
                ]
            )
        ),
    ],
    cxxLanguageStandard: .cxx17
)
