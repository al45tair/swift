// Check that the names that the Objective-C runtime has of the classes of Swift's generic classes are read by the
// metadata lookup that is generated from the grammar of the mangling, for a class that doesn't exist yet: the
// names are looked up before anything makes a class, and so aren't found where the runtime keeps the classes that
// it has made.  They are in the mangling of Swift 3 and before, which the grammar of the legacy mangling reads.

// RUN: %empty-directory(%t)
// RUN: %target-build-swift %s -o %t/main
// RUN: %target-codesign %t/main
// RUN: %target-run %t/main > %t/default.txt
// RUN: env %env-SWIFT_DEBUG_GENERATED_METADATA_LOOKUP=3 %target-run %t/main > %t/compared.txt
// RUN: env %env-SWIFT_DEBUG_GENERATED_METADATA_LOOKUP=0 %target-run %t/main > %t/cplusplus.txt
// RUN: diff %t/default.txt %t/cplusplus.txt
// RUN: %FileCheck %s < %t/default.txt
// RUN: %FileCheck %s < %t/compared.txt

// REQUIRES: executable_test
// REQUIRES: objc_interop
// REQUIRES: stdlib_generated_metadata_lookup
// UNSUPPORTED: use_os_stdlib
// UNSUPPORTED: back_deployment_runtime

import Foundation

class GenericClass<T>: NSObject {}
class Outer<T>: NSObject { class Inner<U>: NSObject {} }
struct PlainStruct {}
enum PlainEnum { case a }
protocol ProtocolA {}
protocol ProtocolB {}

// Each is looked up before any of them is made
let names = [
  "_TtGC4main12GenericClassSi_",
  "_TtGC4main12GenericClassVS_11PlainStruct_",
  "_TtGC4main12GenericClassOS_9PlainEnum_",
  "_TtGC4main12GenericClassGSaSi__",
  "_TtGC4main12GenericClassGSqSS__",
  "_TtGC4main12GenericClassMVS_11PlainStruct_",
  "_TtGC4main12GenericClassPS_9ProtocolA__",
  "_TtGC4main12GenericClassPS_9ProtocolAS_9ProtocolB__",
  "_TtGC4main12GenericClassCSo8NSObject_",
  "_TtGC4main12GenericClassaSo10CFArrayRef_",
  "_TtGC4main12GenericClassGS0_Si__",
  "_TtGCC4main5Outer5InnerSi_SS_",
  // Tuples, and functions, which are what the runtime writes for a class with a type like that for its argument
  "_TtGC4main12GenericClassTVS_11PlainStructOS_9PlainEnumS1___",
  "_TtGC4main12GenericClassT1xSi1ySS__",
  "_TtGC4main12GenericClassFMVS_11PlainStructS1__",
  "_TtGC4main12GenericClassFzMVS_11PlainStructS1__",
  "_TtGC4main12GenericClassFTVS_11PlainStructROS_9PlainEnum_Si_",
  "_TtGC4main12GenericClassFT_T__",
  "_TtGC4main12GenericClassFFSiSiSi_",
  // Not a generic class of this module
  "_TtGC4main11NoSuchClassSi_",
  // Not a name
  "_TtGC4main12GenericClassSi",
]
for name in names {
  print(name, NSClassFromString(name).map { "\($0)" } ?? "nil")
}

// CHECK: _TtGC4main12GenericClassSi_ GenericClass<Int>
// CHECK: _TtGC4main12GenericClassVS_11PlainStruct_ GenericClass<PlainStruct>
// CHECK: _TtGC4main12GenericClassOS_9PlainEnum_ GenericClass<PlainEnum>
// CHECK: _TtGC4main12GenericClassGSaSi__ GenericClass<Array<Int>>
// CHECK: _TtGC4main12GenericClassGSqSS__ GenericClass<Optional<String>>
// CHECK: _TtGC4main12GenericClassMVS_11PlainStruct_ GenericClass<PlainStruct.Type>
// CHECK: _TtGC4main12GenericClassPS_9ProtocolA__ GenericClass<ProtocolA>
// CHECK: _TtGC4main12GenericClassPS_9ProtocolAS_9ProtocolB__ GenericClass<ProtocolA & ProtocolB>
// CHECK: _TtGC4main12GenericClassCSo8NSObject_ GenericClass<NSObject>
// CHECK: _TtGC4main12GenericClassaSo10CFArrayRef_ GenericClass<CFArrayRef>
// CHECK: _TtGC4main12GenericClassGS0_Si__ GenericClass<GenericClass<Int>>
// CHECK: _TtGCC4main5Outer5InnerSi_SS_ Inner<String>
// CHECK: _TtGC4main12GenericClassTVS_11PlainStructOS_9PlainEnumS1___ GenericClass<(PlainStruct, PlainEnum, PlainStruct)>
// CHECK: _TtGC4main12GenericClassT1xSi1ySS__ GenericClass<(x: Int, y: String)>
// CHECK: _TtGC4main12GenericClassFMVS_11PlainStructS1__ GenericClass<(PlainStruct.Type) -> PlainStruct>
// CHECK: _TtGC4main12GenericClassFzMVS_11PlainStructS1__ GenericClass<(PlainStruct.Type) throws -> PlainStruct>
// CHECK: _TtGC4main12GenericClassFTVS_11PlainStructROS_9PlainEnum_Si_ GenericClass<(PlainStruct, inout PlainEnum) -> Int>
// CHECK: _TtGC4main12GenericClassFT_T__ GenericClass<() -> ()>
// CHECK: _TtGC4main12GenericClassFFSiSiSi_ GenericClass<((Int) -> Int) -> Int>
// CHECK: _TtGC4main11NoSuchClassSi_ nil
// CHECK: _TtGC4main12GenericClassSi nil
