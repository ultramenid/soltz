# SPDX-License-Identifier: AGPL-3.0-only
# What a process cost over a span: CPU ms, interrupt wakeups and energy, each per second. python3 -I energy.py <pid> <seconds>
import ctypes, sys, time
class RUsage(ctypes.Structure):
    _fields_ = [("uuid", ctypes.c_uint8 * 16)] + [(n, ctypes.c_uint64) for n in (
        "user", "system", "pkg_idle_wkups", "interrupt_wkups", "pageins", "wired", "resident", "phys_footprint",
        "start_abstime", "exit_abstime", "child_user", "child_system", "child_pkg_idle", "child_interrupt",
        "child_pageins", "child_elapsed", "diskio_read", "diskio_written", "qos_default", "qos_maintenance",
        "qos_background", "qos_utility", "qos_legacy", "qos_user_initiated", "qos_user_interactive",
        "billed_system", "serviced_system", "logical_writes", "lifetime_max_footprint", "instructions", "cycles",
        "billed_energy", "serviced_energy", "interval_max_footprint", "runnable_time")]
lib = ctypes.CDLL("/usr/lib/libproc.dylib")
def read(pid):
    r = RUsage()
    if lib.proc_pid_rusage(pid, 4, ctypes.byref(r)) != 0: sys.exit("no such process")
    return r
pid, span = int(sys.argv[1]), float(sys.argv[2])
a = read(pid); time.sleep(span); b = read(pid)
class TB(ctypes.Structure): _fields_ = [("numer", ctypes.c_uint32), ("denom", ctypes.c_uint32)]
tb = TB(); ctypes.CDLL("/usr/lib/libSystem.dylib").mach_timebase_info(ctypes.byref(tb))
cpu = ((b.user + b.system) - (a.user + a.system)) * tb.numer / tb.denom / 1e6 / span
print(f"cpu {cpu:.1f} ms/s  wakeups {(b.interrupt_wkups - a.interrupt_wkups) / span:.0f}/s  idle wakeups {(b.pkg_idle_wkups - a.pkg_idle_wkups) / span:.0f}/s  energy {(b.billed_energy - a.billed_energy) / span / 1e6:.1f} mW")
