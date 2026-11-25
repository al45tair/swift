// Check that the symbols of the legacy mangling, which Swift 3 and before wrote, are demangled as the C++ demangler
// demangles them, by the demangler that is generated from the grammar of the mangling.

// RUN: %empty-directory(%t)
// RUN: %target-build-swift %s -o %t/main
// RUN: %target-codesign %t/main
// RUN: %target-run %t/main > %t/default.txt
// RUN: %FileCheck %s < %t/default.txt

// REQUIRES: executable_test
// REQUIRES: stdlib_generated_metadata_lookup
// UNSUPPORTED: use_os_stdlib
// UNSUPPORTED: back_deployment_runtime

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

@_silgen_name("swift_demangle")
func _demangle(
  _ mangledName: UnsafePointer<CChar>?, _ mangledNameLength: UInt, _ outputBuffer: UnsafeMutablePointer<CChar>?,
  _ outputBufferSize: UnsafeMutablePointer<UInt>?, _ flags: UInt32
) -> UnsafeMutablePointer<CChar>?

func demangle(_ name: String) -> String {
  guard let text = name.withCString({ _demangle($0, UInt(name.utf8.count), nil, nil, 0) }) else { return "nil" }
  defer { free(text) }
  return String(cString: text)
}

let names = [
  "_TFC3foo3bar3basfT3zimCS_3zim_T_",
  "_TFsoi1pFTSiSi_Si",
  "_TMC3Joo3bar",
  "_TWPC3Joo3barS_8barrables",
  "_TwcaC3Poo3bar",
  "_TTOFSC3fdoFTSdSd_Sd",
  "_TF4test7genericu0_RxS_1PrFxx",
  "_TTSg5Si___TF4test3foourFxx",
  "_TTSf0gs___TFVs17ZLegacyStringCore15_invariantCheckfT_T_",
  "_TTSf1cl35_TFF7specgen6callerFSiT_U_FTSiSi_T_Si___TTSg5Si___TF7specgen12take_closureFFTSiSi_T_T_",
  "_TTRXFo_oSSoSS_dSb_XFo_iSSiSS_dSb_",
  "_TtGSaSi_",
  "_TtBi64_",
]
for name in names {
  print(demangle(name))
}

// CHECK: foo.bar.bas(zim: foo.zim) -> ()
// CHECK: Swift.+ infix(Swift.Int, Swift.Int) -> Swift.Int
// CHECK: type metadata for Joo.bar
// CHECK: protocol witness table for Joo.bar : Joo.barrable in Swift
// CHECK: assignWithCopy value witness for Poo.bar
// CHECK: @nonobjc __C_Synthesized.fdo(Swift.Double, Swift.Double) -> Swift.Double
// CHECK: test.generic<A, B where A: test.P>(A) -> A
// CHECK: generic specialization <Swift.Int> of test.foo<A>(A) -> A
// CHECK: function signature specialization <Arg[0] = Owned To Guaranteed and Exploded> of Swift.ZLegacyStringCore._invariantCheck() -> ()
// CHECK: function signature specialization <Arg[0] = [Closure Propagated : closure #1 (Swift.Int, Swift.Int) -> () in specgen.caller(Swift.Int) -> (), Argument Types : [Swift.Int]> of generic specialization <Swift.Int> of specgen.take_closure((Swift.Int, Swift.Int) -> ()) -> ()
// CHECK: reabstraction thunk helper from @callee_owned (@in Swift.String, @in Swift.String) -> (@unowned Swift.Bool) to @callee_owned (@owned Swift.String, @owned Swift.String) -> (@unowned Swift.Bool)
// CHECK: Swift.Array<Swift.Int>
// CHECK: Builtin.Int64
