# Maths for apps (apps import only mojoui): the standard library's functions, re-exported.
from std.math import sqrt, log, log2, exp, sin, cos, tan, atan2, floor, ceil, pi



@no_inline
def cos_apart(x: Float64) -> Float64:
    """cos(x), kept out of line, for code that also takes sin(x): LLVM fuses a sin and a cos of the same value in one
    function into a sincos call, which the Android target can't lower ("no libcall available for fsincos": the build goes
    on and the pair comes out wrong; goal 91, D-9403). Writing it as sin(x + π/2) didn't help: LLVM folds that back to a
    cos once both are inlined together. A call it can't inline keeps them apart. scripts/check 91 M1 fails an Android
    build that prints the error."""
    return cos(x)
