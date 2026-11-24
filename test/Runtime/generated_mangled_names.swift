// Check that the mangled names that the runtime makes of types from their metadata are the ones that the C++ remangler
// makes: the default writer, which is generated from the grammar of the mangling, and the check that compares it with the
// remangler and stops if they differ.

// RUN: %empty-directory(%t)
// RUN: %target-build-swift -target %target-swift-6.0-abi-triple %s -o %t/main
// RUN: %target-codesign %t/main
// RUN: %target-run %t/main > %t/default.txt
// RUN: env %env-SWIFT_DEBUG_GENERATED_MANGLED_NAME=2 %target-run %t/main > %t/compared.txt
// RUN: env %env-SWIFT_DEBUG_GENERATED_MANGLED_NAME=0 %target-run %t/main > %t/remangled.txt
// RUN: diff %t/default.txt %t/remangled.txt
// RUN: diff %t/compared.txt %t/remangled.txt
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

func show<T>(_ type: T.Type) { print(_mangledTypeName(type) ?? "nil") }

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
show((a: Int, b: (Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8)).self)
show((Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8,Int8).self)
show((Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain,Plain).self)
show([(Int,Int,Int,Int,Int,Int,Int,Int,Int,Int,Int,Int,Int,Int,Int,Int,Int,Int,Int,Int,Int,Int,Int,Int,Int,Int,Int,Int,Int,Int,Int,Int,Int,Int,Int,Int,Int,Int,Int,Int,Int,Int,Int,Int,Int,Int,Int,Int,Int,Int)].self)

// CHECK: Si
// CHECK-NEXT: SS
// CHECK-NEXT: SaySiG
// CHECK-NEXT: SDySSSiG
// CHECK-NEXT: SiSg
// CHECK-NEXT: SaySaySiGG
// CHECK-NEXT: ShySiG
// CHECK-NEXT: s6ResultOySis5Error_pG
// CHECK-NEXT: SnySiG
// CHECK-NEXT: Sd
// CHECK-NEXT: Sb
// CHECK-NEXT: SPySiG
// CHECK-NEXT: Sv
// CHECK-NEXT: yXl
// CHECK-NEXT: yp
// CHECK-NEXT: yt
// CHECK-NEXT: s5NeverO
// CHECK-NEXT: 4main5PlainV
// CHECK-NEXT: 4main2EnO
// CHECK-NEXT: 4main3ClsC
// CHECK-NEXT: 4main1P_p
// CHECK-NEXT: 4main1Q_p
// CHECK-NEXT: 4main1P_AA1Qp
// CHECK-NEXT: 4main1P_AA3ClsCXc
// CHECK-NEXT: 4main1P_pm
// CHECK-NEXT: 4main5PlainVm
// CHECK-NEXT: 4main1P_pm
// CHECK-NEXT: 4main1GVySiG
// CHECK-NEXT: 4main1GV5InnerVySi_SSG
// CHECK-NEXT: 4main1HC2InOyAA3ClsCAA5PlainV_SiG
// CHECK-NEXT: Si_SSt
// CHECK-NEXT: Si1a_4main5PlainV1bt
// CHECK-NEXT: Si1a_Si4main5PlainV1x_AD1yt1ct
// CHECK-NEXT: S2ic
// CHECK-NEXT: yyc
// CHECK-NEXT: SbSi_SStc
// CHECK-NEXT: ySizc
// CHECK-NEXT: y4main3ClsCc
// CHECK-NEXT: y4main3ClsCnc
// CHECK-NEXT: S2iYac
// CHECK-NEXT: S2iKc
// CHECK-NEXT: S2iYaKc
// CHECK-NEXT: S2i4main7FailureVYKc
// CHECK-NEXT: S2iYbc
// CHECK-NEXT: s5Int32VABXC
// CHECK-NEXT: S2iXB
// CHECK-NEXT: S2icSic
// CHECK-NEXT: 4main2PP_pSi1AAaBPRts_XP
// CHECK-NEXT: 4main2QQ_pSi1AAaBPRts_SS1BADRtsXP
// CHECK-NEXT: ST_pSi7ElementSTRts_XP
// CHECK-NEXT: Sl_pSS7ElementSlRts_XP
// CHECK-NEXT: SayST_pSi7ElementSTRts_XP_Sl_pSiAASlRts_XPtG
// CHECK-NEXT: Sa4mainE5InExtVySi_G
// CHECK-NEXT: Sa4mainE4PairVySS_SiG
// CHECK-NEXT: SD4KeysV4mainE3ExtVyxq___G
// CHECK-NEXT: SD5IndexV4mainE3ExtVyxq___G
// CHECK-NEXT: 4main5PlainV3SubV
// CHECK-NEXT: 4main3ClsC4CExtVy_SiG
// CHECK-NEXT: Sq4mainE4OExtVySi_G
// CHECK-NEXT: 4main2PkVySi_SSQPG
// CHECK-NEXT: 4main2NsV3Pk2Vy_Si_AA5PlainVQPG
// CHECK-NEXT: 4main007Caf_dmaVySiG
// CHECK-NEXT: 4main0011Emoji_yCCEdV
// CHECK-NEXT: Si1a_s4Int8V_A299Ct1bt
// CHECK-NEXT: s4Int8V_A1029Bt
// CHECK-NEXT: 4main5PlainV_A69Ct
// CHECK-NEXT: SaySi_S49itG
