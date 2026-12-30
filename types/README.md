# Type declarations

Teal declarations used to type-check lua-acp-client and its specs. They are for development only; the rock ships none
of them.

| File            | What it declares                                                                                 |
| --------------- | ------------------------------------------------------------------------------------------------ |
| `ffi.d.tl`      | The parts of [LuaJIT's FFI](https://luajit.org/ext_ffi_api.html) `acp.process` uses              |
| `bit.d.tl`      | The parts of [LuaJIT's bit library](https://bitop.luajit.org/api.html) `acp.process` uses        |
| `busted.d.tl`   | The [busted](https://lunarmodules.github.io/busted/) globals the unit specs use                  |
| `luassert.d.tl` | The [luassert](https://lunarmodules.github.io/luassert/) assertions the specs use; add as needed |

A Teal project that uses the rock needs `ffi.d.tl` and `bit.d.tl` (or its own declarations of `ffi` and `bit`) on its
include path, because `acp/process.tl` requires them.
