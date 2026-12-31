"""Probe: do kernel-raised errors reach the caller's except under nogc?"""
import from pathlib { Path }
import from tests.support { assert_native_identity }

glob FIXTURE = str(
         Path(__file__).resolve().parent / "fixtures" / "probe_kernel_errors.jac"
     );

test "probe: kernel errors reach except under nogc" {
    assert_native_identity(FIXTURE, profiles=["nogc"]);
}

test "probe: kernel errors reach except under managed" {
    assert_native_identity(FIXTURE, profiles=["managed"]);
}
