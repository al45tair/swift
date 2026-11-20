// RUN: %target-swift-frontend -emit-sil -Xllvm -sil-print-types %s | %FileCheck %s --check-prefix=CHECK-ON
// RUN: %target-swift-frontend -emit-sil -Xllvm -sil-print-types -disable-will-throw %s | %FileCheck %s --check-prefix=CHECK-OFF

// By default, a throw tells the handler for errors, and so a debugger, with
// swift_willThrow or swift_willThrowTyped; -disable-will-throw leaves that out.

enum MyError: Error {
  case a
}

// CHECK-ON-LABEL: sil hidden @$s{{.*}}1fyyKF :
// CHECK-ON: builtin "willThrow"
// CHECK-OFF-LABEL: sil hidden @$s{{.*}}1fyyKF :
// CHECK-OFF-NOT: willThrow
// CHECK-OFF: } // end sil function
func f() throws {
  throw MyError.a
}

// CHECK-ON-LABEL: sil hidden @$s{{.*}}1gyyAA7MyErrorOYKF :
// CHECK-ON: function_ref @swift_willThrowTyped
// CHECK-OFF-LABEL: sil hidden @$s{{.*}}1gyyAA7MyErrorOYKF :
// CHECK-OFF-NOT: willThrow
// CHECK-OFF: } // end sil function
func g() throws(MyError) {
  throw .a
}

// An error that is thrown on, and not made here, isn't told about again
// CHECK-ON-LABEL: sil hidden @$s{{.*}}1hyyKF :
// CHECK-ON-NOT: willThrow
// CHECK-ON: } // end sil function
func h() throws {
  try f()
}
