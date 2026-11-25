// Check that the names that the Objective-C runtime gives to the classes of Swift's generic classes, which are the types
// in the mangling of Swift 3 and before, are the ones that the C++ remangler makes: the default, which makes them with the
// writer that is generated from the grammar of that mangling, and the check that makes them both and stops if they differ.

// RUN: %empty-directory(%t)
// RUN: %target-build-swift %s -o %t/main
// RUN: %target-codesign %t/main
// RUN: %target-run %t/main > %t/default.txt
// RUN: env %env-SWIFT_DEBUG_GENERATED_LEGACY_CLASS_NAME=2 %target-run %t/main > %t/compared.txt
// RUN: env %env-SWIFT_DEBUG_GENERATED_LEGACY_CLASS_NAME=0 %target-run %t/main > %t/cplusplus.txt
// RUN: diff %t/default.txt %t/cplusplus.txt
// RUN: diff %t/compared.txt %t/cplusplus.txt
// RUN: %FileCheck %s < %t/default.txt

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

func show<T>(_ type: T.Type) {
  print(NSStringFromClass(type as! AnyClass))
}

show(GenericClass<Int>.self)
show(GenericClass<PlainStruct>.self)
show(GenericClass<PlainEnum>.self)
show(GenericClass<[Int]>.self)
show(GenericClass<String?>.self)
show(GenericClass<PlainStruct.Type>.self)
show(GenericClass<ProtocolA>.self)
show(GenericClass<ProtocolA & ProtocolB>.self)
show(GenericClass<NSObject>.self)
show(GenericClass<GenericClass<Int>>.self)
show(Outer<Int>.Inner<String>.self)
show(GenericClass<(PlainStruct, PlainEnum)>.self)
show(GenericClass<(x: Int, y: String)>.self)
show(GenericClass<(PlainStruct) -> Int>.self)
show(GenericClass<() -> ()>.self)
show(GenericClass<[String: Int]>.self)

// CHECK: _TtGC4main12GenericClassSi_
// CHECK: _TtGC4main12GenericClassVS_11PlainStruct_
// CHECK: _TtGC4main12GenericClassOS_9PlainEnum_
// CHECK: _TtGC4main12GenericClassGSaSi__
// CHECK: _TtGC4main12GenericClassGSqSS__
// CHECK: _TtGC4main12GenericClassMVS_11PlainStruct_
// CHECK: _TtGC4main12GenericClassPS_9ProtocolA__
// CHECK: _TtGC4main12GenericClassPS_9ProtocolAS_9ProtocolB__
// CHECK: _TtGC4main12GenericClassCSo8NSObject_
// CHECK: _TtGC4main12GenericClassGS0_Si__
// CHECK: _TtGCC4main5Outer5InnerSi_SS_
// CHECK: _TtGC4main12GenericClassTVS_11PlainStructOS_9PlainEnum__
// CHECK: _TtGC4main12GenericClassT1xSi1ySS__
// CHECK: _TtGC4main12GenericClassFVS_11PlainStructSi_
// CHECK: _TtGC4main12GenericClassFT_T__
// CHECK: _TtGC4main12GenericClassGVs10DictionarySSSi__
