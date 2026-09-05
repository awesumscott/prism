# prism C# bindings

C# object model over `annex/prism/include/prism_c.h` (design: `../../docs/c-abi.md`).

## Projects

- `Prism/` — the library (`PrismTree`, `Control` + `TextBlock`/`Button`/`Checkbox`/`StackPanel`/`Border`,
  the four `*Signal` types, `RunOptions`).
- `Prism.Tests/` — xunit, headless (builds a tree, lays it out, asserts rendered text, clicks, checks
  cap-gated actions, checks exception/thread/dispose behavior).
- `Prism.Sample/` — a console program building the `examples/app_tree.zig` tree in C#.

## Build

```sh
~/.dotnet/dotnet build Prism/Prism.csproj
~/.dotnet/dotnet build Prism.Tests/Prism.Tests.csproj
~/.dotnet/dotnet build Prism.Sample/Prism.Sample.csproj
```

## Run the tests against the native library

`Prism.Tests` needs `libprism_c.so` (built from the Zig tree) resolvable at runtime: via `PRISM_C_LIB`
(a full path), a copy beside the test assembly, or default OS probing.

```sh
./test.sh
```

builds the native library with the shared Zig cache, exports `PRISM_C_LIB`, and runs `dotnet test`.

## Run the sample

```sh
PRISM_C_LIB=/path/to/libprism_c.so ~/.dotnet/dotnet run --project Prism.Sample -- --mode terminal
```
