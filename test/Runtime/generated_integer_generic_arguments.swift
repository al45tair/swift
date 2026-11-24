// Check that the integer arguments of a generic type, which the compiler can't make of more than 32 bits yet, are
// read and written by the runtime as they are over all of what an `Int` can be, and that what an `Int` can't be is
// not made into a type of another number.  The names are written by hand, as the compiler can't make them.

// RUN: %empty-directory(%t)
// RUN: %target-build-swift -Xfrontend -disable-availability-checking %s -o %t/main
// RUN: %target-codesign %t/main
// RUN: %target-run %t/main | %FileCheck %s

// REQUIRES: executable_test
// REQUIRES: stdlib_generated_metadata_lookup
// UNSUPPORTED: use_os_stdlib
// UNSUPPORTED: back_deployment_runtime

struct Foo<let N: Int> {}

// The value of each is what the index in the name is, and one more: `_` is 0 and `0_` is 1
let valid = [
  "$_", "$0_", "$1_", "$n0_", "$2147483646_", "$2147483647_", "$n2147483646_", "$n2147483647_",
  "$4294967295_", "$4294967296_", "$1099511627775_", "$n1099511627775_",
  "$4611686018427387902_", "$4611686018427387903_", "$4611686018427387904_",
  "$9223372036854775805_", "$9223372036854775806_",
  "$n4611686018427387903_", "$n9223372036854775806_", "$n9223372036854775807_",
]

// More than an `Int` can be: 2^63 and more, and a magnitude of more than 2^63, and more than 64 bits
let invalid = [
  "$9223372036854775807_", "$18446744073709551614_", "$n9223372036854775808_", "$n18446744073709551614_",
  "$18446744073709551615_", "$n18446744073709551615_", "$99999999999999999999999_",
]

for value in valid {
  let name = "4main3FooVy\(value)G"
  guard let type = _typeByName(name) else { print(value, "is not a type"); continue }
  let written = _mangledTypeName(type) ?? "nil"
  print(value, written == name ? "is written as it was read" : "is written as \(written)", _typeByName(name) == type ? "" : "and is not the same type again")
}
for value in invalid {
  print(value, _typeByName("4main3FooVy\(value)G") == nil ? "is not a type" : "is a type")
}

// CHECK: $_ is written as it was read
// CHECK-NEXT: $0_ is written as it was read
// CHECK-NEXT: $1_ is written as it was read
// CHECK-NEXT: $n0_ is written as it was read
// CHECK-NEXT: $2147483646_ is written as it was read
// CHECK-NEXT: $2147483647_ is written as it was read
// CHECK-NEXT: $n2147483646_ is written as it was read
// CHECK-NEXT: $n2147483647_ is written as it was read
// CHECK-NEXT: $4294967295_ is written as it was read
// CHECK-NEXT: $4294967296_ is written as it was read
// CHECK-NEXT: $1099511627775_ is written as it was read
// CHECK-NEXT: $n1099511627775_ is written as it was read
// CHECK-NEXT: $4611686018427387902_ is written as it was read
// CHECK-NEXT: $4611686018427387903_ is written as it was read
// CHECK-NEXT: $4611686018427387904_ is written as it was read
// CHECK-NEXT: $9223372036854775805_ is written as it was read
// CHECK-NEXT: $9223372036854775806_ is written as it was read
// CHECK-NEXT: $n4611686018427387903_ is written as it was read
// CHECK-NEXT: $n9223372036854775806_ is written as it was read
// CHECK-NEXT: $n9223372036854775807_ is written as it was read
// CHECK-NEXT: $9223372036854775807_ is not a type
// CHECK-NEXT: $18446744073709551614_ is not a type
// CHECK-NEXT: $n9223372036854775808_ is not a type
// CHECK-NEXT: $n18446744073709551614_ is not a type
// CHECK-NEXT: $18446744073709551615_ is not a type
// CHECK-NEXT: $n18446744073709551615_ is not a type
// CHECK-NEXT: $99999999999999999999999_ is not a type
