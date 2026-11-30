   # toolchain-cas-plugin

An implementation of the [LLVM CAS plugin API](https://github.com/swiftlang/llvm-project/blob/next/llvm/include/llvm-c/CAS/PluginAPI_functions.h)
that combines an on-disk CAS with a distributed caching service implementing a
gRPC API (see `Sources/CompilationCacheServiceModel`).

Building the package produces `libToolchainCASPlugin.dylib`, which a
CAS-enabled toolchain loads via `-fcas-plugin-path`.

## Regenerating the service model

`Sources/CompilationCacheServiceModel/*.grpc.swift` and `*.pb.swift` are checked
in so that building needs no `protoc`. To regenerate the sources after editing
a `.proto`, build `protoc-gen-grpc-swift-2` from
[grpc-swift-protobuf](https://github.com/grpc/grpc-swift-protobuf), put it on
`PATH`, and run:

```
protoc --proto_path=Sources/CompilationCacheServiceModel \
    --grpc-swift-2_out=Sources/CompilationCacheServiceModel \
    --grpc-swift-2_opt=Client=true,Server=false,Visibility=Public,FileNaming=FullPath \
    Sources/CompilationCacheServiceModel/compilation_caching_*.proto
```

## Updating the vendored LLVM sources

The `import-llvm` command plugin copies the required headers and sources out of
a checkout of the `next` branch of
[swiftlang/llvm-project](https://github.com/swiftlang/llvm-project), adds the
`llondiskcas-prefix.h` include to leaf files (which renames the LLVM symbols so
they cannot collide with another copy of LLVM in the same image), and applies
`ThirdParty/LLVMCAS/llvm-patch.diff`:

```
swift package --allow-writing-to-package-directory import-llvm /path/to/llvm-project --branch next
```
## Testing


Before submitting a pull request, please make sure you have tested your changes. You can run the full test suite by running `swift test` from the root of the repository.
 
## Contributing

Contributions are welcomed and encouraged! Please see the
[Contributing to Swift guide](https://swift.org/contributing/).

Before submitting a pull request, please make sure that it follows the Swift project [guidelines for contributing
 code](https://swift.org/contributing/#contributing-code). Bug reports should be
 filed in [the issue tracker](https://github.com/swiftlang/toolchain-cas-plugin/issues) of
 `toolchain-cas-plugin` repository on GitHub.

To be a truly great community, [Swift.org](https://swift.org/) needs to welcome
developers from all walks of life, with different backgrounds, and with a wide
range of experience. A diverse and friendly community will have more great
ideas, more unique perspectives, and produce more great code. We will work
diligently to make the Swift community welcoming to everyone.

To give clarity of what is expected of our members, Swift has adopted the
code of conduct defined by the Contributor Covenant. This document is used
across many open source communities, and we think it articulates our values
well. For more, see the [Code of Conduct](https://swift.org/code-of-conduct/).

## License

See `LICENSE.txt`. The vendored third-party code keeps its own terms:
`ThirdParty/LLVMCAS` is Apache 2.0 with LLVM Exceptions (see
`ThirdParty/LLVMCAS/LICENSE.TXT`), and `ThirdParty/libb2` is CC0 1.0 (see
`ThirdParty/libb2/LICENSE`). Files outside `ThirdParty` that are adapted from
llvm-project keep its license, as noted in their headers.
