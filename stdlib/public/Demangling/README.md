# The generated demangler

`Generated/` is a demangler for symbols to text, in Swift, that `demangle-gen` writes from the grammar of
the mangling (`Mangling.rst`). The runtime can use it in place of the C++ demangler in this directory's
parent, `lib/Demangling`, if it is built with an option. Do not edit the files in `Generated/`: write
them again with `Scripts/regenerate-for-swift.sh <swift-checkout>` in demangle-gen.

| | |
| --- | --- |
| `Generated/` | The text demangler and the runtime that it needs, all internal, in the enumeration `_Demangler` |
| `GeneratedLegacyClassName.swift` | `_swift_generatedLegacyTypeName`, which writes the name that the Objective-C runtime has of a generic class (the mangling of Swift 3 and before) |
| `GeneratedDemanglerEntryPoint.swift` | `_swift_generatedDemangleSymbol`, the one function that `stdlib/public/runtime/Demangle.cpp` calls |
| `stdlib/public/runtime/Demangle.cpp` | `demangleSymbolForRuntime`, `swift_demangle` and `_swift_runtime_demangle` use it if the option is on |

## Building it

| Build | Option | Fall back to the C++ demangler |
| --- | --- | --- |
| `utils/build-script`, `stdlib/` | `SWIFT_STDLIB_USE_GENERATED_DEMANGLER` | `SWIFT_STDLIB_GENERATED_DEMANGLER_FALLBACK` (on) |
| `Runtimes/Core` | `SwiftCore_ENABLE_GENERATED_DEMANGLER` | `SwiftCore_ENABLE_GENERATED_DEMANGLER_FALLBACK` (on) |

The generated metadata lookup (`GeneratedMetadataLookup.swift`) has the same pair of options, which need the demangler
above:

| Build | Option | Fall back to the C++ lookup |
| --- | --- | --- |
| `utils/build-script`, `stdlib/` | `SWIFT_STDLIB_USE_GENERATED_METADATA_LOOKUP` | `SWIFT_STDLIB_GENERATED_METADATA_LOOKUP_FALLBACK` (on) |
| `Runtimes/Core` | `SwiftCore_ENABLE_GENERATED_METADATA_LOOKUP` | `SwiftCore_ENABLE_GENERATED_METADATA_LOOKUP_FALLBACK` (on) |

With the fallback off, a name that the generated lookup can't make metadata of is not found, and is written to the file that
`SWIFT_DEBUG_GENERATED_METADATA_LOOKUP_LOG` names, if it names one. The C++ lookup is still used for the names that don't go
to the generated one: names that are references to accessor functions, the `Module.Class` convenience syntax, lookups that
the generated lookup makes while it runs, and `SWIFT_DEBUG_GENERATED_METADATA_LOOKUP=0`.

The options are off by default. They need the dynamic standard library, and in `stdlib/`, no
bootstrapping of the compiler.

The generated files are built as a static library, `swiftGeneratedDemangler`, that is linked into
`libswiftCore`, and not as part of the module `Swift`, so that they can have `-Xllvm -inline-threshold=2500`,
which makes the demangler 11–17% faster and would make the rest of the standard library 28% bigger. In
`stdlib/public/core/CMakeLists.txt` this is `add_swift_target_library` and a few lines to link it; in
`Runtimes/Core/Core/CMakeLists.txt` it is a `STATIC` library with the care that is described in the
demangle-gen documentation, "Using the demangler in the Swift runtime".

## The legacy mangling

The same demangler reads the symbols of Swift 3 and before (`_T` and not `_T0`), and the generated writer writes the names of generic
classes for Objective-C. Both are made from `LegacyMangling.md` in demangle-gen. The C++ code is still there for what the generated
code declines, and `SWIFT_DEBUG_GENERATED_LEGACY_CLASS_NAME` (0, 1 or 2) says which is used, as the other `SWIFT_DEBUG_GENERATED_*`
variables do. The guide to adding to a mangling is `Mangling/ChangingTheMangling.md` in demangle-gen.

## Working on it

- The generated files are found with `file(GLOB_RECURSE … CONFIGURE_DEPENDS)`, so a new file is noticed by the next build. Plans for a
  list that doesn't need a glob are in demangle-gen, `Plans/InTheSwiftRepository.md`.
- `Runtimes/Core` has copies of the runtime's C++ sources, which `cmake -P Runtimes/Resync.cmake` makes. After
  changing `Demangle.cpp` do that, or the build uses the old file and crashes calling the entry point.
- The lit tests use the universal `lib/swift/macosx/libswiftCore.dylib`. Build `swiftCore-macosx` and
  `swiftRuntime-macosx` first, or they use an old library. `test/Backtracing` needs `--param backtracing`.
- The generated demangler prints what `swift-demangle` does, with a few deliberate corrections, listed in
  demangle-gen in `Mangling/SwiftDemangleDifferences.md`.
