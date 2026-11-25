// Check that the names that the runtime gives to types, with and without the names of their contexts, are the ones that the
// C++ printer gives: the default, which makes them from the mangled names of the types with the demangler that is generated
// from the grammar of the mangling, and the check that compares it with the printer and stops if they differ.

// RUN: %empty-directory(%t)
// RUN: %target-build-swift -target %target-swift-6.0-abi-triple %s -o %t/main
// RUN: %target-codesign %t/main
// RUN: %target-run %t/main > %t/default.txt
// RUN: env %env-SWIFT_DEBUG_GENERATED_TYPE_NAME=2 %target-run %t/main > %t/compared.txt
// RUN: env %env-SWIFT_DEBUG_GENERATED_TYPE_NAME=0 %target-run %t/main > %t/printed.txt
// RUN: diff %t/default.txt %t/printed.txt
// RUN: diff %t/compared.txt %t/printed.txt
// RUN: %FileCheck %s < %t/default.txt

// REQUIRES: executable_test
// UNSUPPORTED: use_os_stdlib
// UNSUPPORTED: back_deployment_runtime

import _Concurrency

struct Plain {}
enum En {}
class Cls {}
protocol P {}
protocol Q: AnyObject {}
protocol PP<A> { associatedtype A }
protocol QQ<A, B> { associatedtype A; associatedtype B }
struct G<T> { struct Inner<U> {} }
class H<T, U> { enum In<V> {} }
struct Pk<each T> {}
struct Ns { struct Pk2<each T> {} }
struct Café<T> {}
struct 😀Emoji {}
struct Failure: Error {}
extension Array { struct InExt {}; struct Pair<U> {} }
extension Dictionary.Keys { struct Ext {} }
extension Dictionary.Index { struct Ext {} }
extension Plain { struct Sub {} }
extension Cls { struct CExt<X> {} }
extension Optional { struct OExt {} }

typealias F1 = ((Int) -> Int)
typealias F2 = (() -> Void)
typealias F3 = ((Int, String) -> Bool)
typealias F4 = ((inout Int) -> Void)
typealias F5 = ((borrowing Cls) -> Void)
typealias F6 = ((consuming Cls) -> Void)
typealias F7 = ((Int) async -> Int)
typealias F8 = ((Int) throws -> Int)
typealias F9 = ((Int) async throws -> Int)
typealias F10 = ((Int) throws(Failure) -> Int)
typealias F12 = (@Sendable (Int) -> Int)
typealias F13 = (@convention(c) (Int32) -> Int32)
typealias F14 = (@convention(block) (Int) -> Int)
typealias F15 = ((Int) -> (Int) -> Int)

func show<T>(_ type: T.Type) {
  print(_typeName(type, qualified: true))
  print(_typeName(type, qualified: false))
}

show(Int.self)
show(String.self)
show([Int].self)
show([String: Int].self)
show(Int?.self)
show([[Int]].self)
show(Set<Int>.self)
show(Result<Int, any Error>.self)
show(Range<Int>.self)
show(Double.self)
show(Bool.self)
show(UnsafePointer<Int>.self)
show(UnsafeMutableRawPointer.self)
show(AnyObject.self)
show(Any.self)
show(Void.self)
show(Never.self)
show(Plain.self)
show(En.self)
show(Cls.self)
show((any P).self)
show((any Q).self)
show((any P & Q).self)
show((any P & Cls).self)
show((any P).Type.self)
show(Plain.Type.self)
show((any P).Protocol.self)
show(G<Int>.self)
show(G<Int>.Inner<String>.self)
show(H<Cls, Plain>.In<Int>.self)
show((Int, String).self)
show((a: Int, b: Plain).self)
show((a: Int, Int, c: (x: Plain, y: Plain)).self)
show(F1.self)
show(F2.self)
show(F3.self)
show(F4.self)
show(F5.self)
show(F6.self)
show(F7.self)
show(F8.self)
show(F9.self)
show(F10.self)
show(F12.self)
show(F13.self)
show(F14.self)
show(F15.self)
show((any PP<Int>).self)
show((any QQ<Int, String>).self)
show((any Sequence<Int>).self)
show((any Collection<String>).self)
show([(any Sequence<Int>, any Collection<Int>)].self)
show(Array<Int>.InExt.self)
show(Array<String>.Pair<Int>.self)
show(Dictionary<Int, String>.Keys.Ext.self)
show(Dictionary<Int, String>.Index.Ext.self)
show(Plain.Sub.self)
show(Cls.CExt<Int>.self)
show(Optional<Int>.OExt.self)
show(Pk<Int, String>.self)
show(Ns.Pk2<Int, Plain>.self)
show(Café<Int>.self)
show(😀Emoji.self)

// CHECK: Swift.Int
// CHECK-NEXT: Int
// CHECK-NEXT: Swift.String
// CHECK-NEXT: String
// CHECK-NEXT: Swift.Array<Swift.Int>
// CHECK-NEXT: Array<Int>
// CHECK-NEXT: Swift.Dictionary<Swift.String, Swift.Int>
// CHECK-NEXT: Dictionary<String, Int>
// CHECK-NEXT: Swift.Optional<Swift.Int>
// CHECK-NEXT: Optional<Int>
// CHECK-NEXT: Swift.Array<Swift.Array<Swift.Int>>
// CHECK-NEXT: Array<Array<Int>>
// CHECK-NEXT: Swift.Set<Swift.Int>
// CHECK-NEXT: Set<Int>
// CHECK-NEXT: Swift.Result<Swift.Int, Swift.Error>
// CHECK-NEXT: Result<Int, Error>
// CHECK-NEXT: Swift.Range<Swift.Int>
// CHECK-NEXT: Range<Int>
// CHECK-NEXT: Swift.Double
// CHECK-NEXT: Double
// CHECK-NEXT: Swift.Bool
// CHECK-NEXT: Bool
// CHECK-NEXT: Swift.UnsafePointer<Swift.Int>
// CHECK-NEXT: UnsafePointer<Int>
// CHECK-NEXT: Swift.UnsafeMutableRawPointer
// CHECK-NEXT: UnsafeMutableRawPointer
// CHECK-NEXT: Swift.AnyObject
// CHECK-NEXT: AnyObject
// CHECK-NEXT: Any
// CHECK-NEXT: Any
// CHECK-NEXT: ()
// CHECK-NEXT: ()
// CHECK-NEXT: Swift.Never
// CHECK-NEXT: Never
// CHECK-NEXT: main.Plain
// CHECK-NEXT: Plain
// CHECK-NEXT: main.En
// CHECK-NEXT: En
// CHECK-NEXT: main.Cls
// CHECK-NEXT: Cls
// CHECK-NEXT: main.P
// CHECK-NEXT: P
// CHECK-NEXT: main.Q
// CHECK-NEXT: Q
// CHECK-NEXT: main.P & main.Q
// CHECK-NEXT: P & Q
// CHECK-NEXT: main.Cls & main.P
// CHECK-NEXT: Cls & P
// CHECK-NEXT: main.P.Protocol
// CHECK-NEXT: P.Protocol
// CHECK-NEXT: main.Plain.Type
// CHECK-NEXT: Plain.Type
// CHECK-NEXT: main.P.Protocol
// CHECK-NEXT: P.Protocol
// CHECK-NEXT: main.G<Swift.Int>
// CHECK-NEXT: G<Int>
// CHECK-NEXT: main.G<Swift.Int>.Inner<Swift.String>
// CHECK-NEXT: Inner<String>
// CHECK-NEXT: main.H<main.Cls, main.Plain>.In<Swift.Int>
// CHECK-NEXT: In<Int>
// CHECK-NEXT: (Swift.Int, Swift.String)
// CHECK-NEXT: (Int, String)
// CHECK-NEXT: (a: Swift.Int, b: main.Plain)
// CHECK-NEXT: (a: Int, b: Plain)
// CHECK-NEXT: (a: Swift.Int, Swift.Int, c: (x: main.Plain, y: main.Plain))
// CHECK-NEXT: (a: Int, Int, c: (x: Plain, y: Plain))
// CHECK-NEXT: (Swift.Int) -> Swift.Int
// CHECK-NEXT: (Int) -> Int
// CHECK-NEXT: () -> ()
// CHECK-NEXT: () -> ()
// CHECK-NEXT: (Swift.Int, Swift.String) -> Swift.Bool
// CHECK-NEXT: (Int, String) -> Bool
// CHECK-NEXT: (inout Swift.Int) -> ()
// CHECK-NEXT: (inout Int) -> ()
// CHECK-NEXT: (main.Cls) -> ()
// CHECK-NEXT: (Cls) -> ()
// CHECK-NEXT: (__owned main.Cls) -> ()
// CHECK-NEXT: (__owned Cls) -> ()
// CHECK-NEXT: (Swift.Int) async -> Swift.Int
// CHECK-NEXT: (Int) async -> Int
// CHECK-NEXT: (Swift.Int) throws -> Swift.Int
// CHECK-NEXT: (Int) throws -> Int
// CHECK-NEXT: (Swift.Int) async throws -> Swift.Int
// CHECK-NEXT: (Int) async throws -> Int
// CHECK-NEXT: (Swift.Int) throws(main.Failure) -> Swift.Int
// CHECK-NEXT: (Int) throws(Failure) -> Int
// CHECK-NEXT: @Sendable (Swift.Int) -> Swift.Int
// CHECK-NEXT: @Sendable (Int) -> Int
// CHECK-NEXT: @convention(c) (Swift.Int32) -> Swift.Int32
// CHECK-NEXT: @convention(c) (Int32) -> Int32
// CHECK-NEXT: @convention(block) (Swift.Int) -> Swift.Int
// CHECK-NEXT: @convention(block) (Int) -> Int
// CHECK-NEXT: (Swift.Int) -> (Swift.Int) -> Swift.Int
// CHECK-NEXT: (Int) -> (Int) -> Int
// CHECK-NEXT: any main.PP<Self.main.PP.A == Swift.Int>
// CHECK-NEXT: any PP<Self.PP.A == Int>
// CHECK-NEXT: any main.QQ<Self.main.QQ.A == Swift.Int, Self.main.QQ.B == Swift.String>
// CHECK-NEXT: any QQ<Self.QQ.A == Int, Self.QQ.B == String>
// CHECK-NEXT: any Swift.Sequence<Self.Swift.Sequence.Element == Swift.Int>
// CHECK-NEXT: any Sequence<Self.Sequence.Element == Int>
// CHECK-NEXT: any Swift.Collection<Self.Swift.Collection.Element == Swift.String>
// CHECK-NEXT: any Collection<Self.Collection.Element == String>
// CHECK-NEXT: Swift.Array<(any Swift.Sequence<Self.Swift.Sequence.Element == Swift.Int>, any Swift.Collection<Self.Swift.Collection.Element == Swift.Int>)>
// CHECK-NEXT: Array<(any Sequence<Self.Sequence.Element == Int>, any Collection<Self.Collection.Element == Int>)>
// CHECK-NEXT: (extension in main):Swift.Array<Swift.Int>.InExt
// CHECK-NEXT: InExt
// CHECK-NEXT: (extension in main):Swift.Array<Swift.String>.Pair<Swift.Int>
// CHECK-NEXT: Pair<Int>
// CHECK-NEXT: (extension in main):Swift.Dictionary<A, B>.Keys.Ext
// CHECK-NEXT: Ext
// CHECK-NEXT: (extension in main):Swift.Dictionary<A, B>.Index.Ext
// CHECK-NEXT: Ext
// CHECK-NEXT: main.Plain.Sub
// CHECK-NEXT: Sub
// CHECK-NEXT: main.Cls.CExt<Swift.Int>
// CHECK-NEXT: CExt<Int>
// CHECK-NEXT: (extension in main):Swift.Optional<Swift.Int>.OExt
// CHECK-NEXT: OExt
// CHECK-NEXT: main.Pk<Pack{Swift.Int, Swift.String}>
// CHECK-NEXT: Pk<Pack{Int, String}>
// CHECK-NEXT: main.Ns.Pk2<Pack{Swift.Int, main.Plain}>
// CHECK-NEXT: Pk2<Pack{Int, Plain}>
// CHECK-NEXT: main.Café<Swift.Int>
// CHECK-NEXT: Café<Int>
// CHECK-NEXT: main.😀Emoji
// CHECK-NEXT: 😀Emoji
