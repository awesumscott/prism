# prism C# bindings

C# object model over `include/prism_c.h` (design: `c-abi.md`).

## Projects

- `Prism/` — the library (`PrismTree`, `Control` + `TextBlock`/`Button`/`Checkbox`/`StackPanel`/`Border`,
  the four `*Signal` types, `RunOptions`, and `PixelBuffer` — the borrowed frame a host blits into a
  window it owns, `c-abi.md` §9c).
- `Prism.Tests/` — xunit, headless (builds a tree, lays it out, asserts rendered text, clicks, checks
  cap-gated actions, checks exception/thread/dispose behavior). `PixelSeamTests` drives the host-embed
  seam the same way — no window is opened, so the BLIT itself is the one step untested here (`01M2M8MF59`).
- `Prism.Sample/` — a console program building the `examples/app_tree.zig` tree in C#.
- `Prism.PackConsumer/` — a consumer of the PACKAGE (a `PackageReference`, never a project reference),
  run by `pack-test.sh` to prove the produced nupkg resolves its native.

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

builds the native library, exports `PRISM_C_LIB`, and runs `dotnet test`. `test.sh`, `pack.sh`, `win-validate.sh`, `win-uia-check.sh` and `win-embed-check.sh`
source `env.sh` (`win-nvda-check.sh` does not: it needs no dotnet), which resolves dotnet (`$DOTNET`, then PATH, then `~/.dotnet/dotnet`; none: exit 77, which `win-uia-check.sh` and `win-embed-check.sh` report as 2, could not run) and the per-tree Zig cache.

## Run the sample

```sh
PRISM_C_LIB=/path/to/libprism_c.so ~/.dotnet/dotnet run --project Prism.Sample -- --mode terminal
```

A C# host that opens native Win32 windows should mark its UI thread `[STAThread]` (the sample's `Main` does): a .NET `Main` is an MTA by
default, and on an MTA thread prism leaves COM alone and its UI Automation providers drop `UseComThreading` (Windows then marshals each
client call to the window's thread itself), which works but is the less-travelled path. A WinForms/WPF thread is already an STA.

## NuGet package

`Enix.Prism` — `lib/net10.0/Prism.dll` plus the natives at `runtimes/linux-x64/native/libprism_c.so` and
`runtimes/win-x64/native/prism_c.dll`. That layout is not a convention the package guesses at: it is the
list `NativeMethods.ProbePaths` walks, asserted from the resolver's side by `Prism.Tests`
(`NativeResolverTests`) and from the package's side by `pack-test.sh`. (The .NET host's own deps.json
probing resolves the same files — measured — so the probe is what makes the SHIPPED layout resolvable
without relying on host machinery the package does not control.) The package id is `Enix.Prism`, not
`Prism`, which on nuget.org is the long-established Prism MVVM library; the assembly and namespace stay
`Prism`.

The version is `PRISM_ABI_MAJOR.PRISM_ABI_MINOR.<patch>`, read out of `include/prism_c.h` at pack time,
so a consumer's version range is an ABI range.

```sh
./pack.sh            # builds both natives (`-Doptimize=safe`) from the Zig tree, then packs
./pack-test.sh       # pack.sh + inspect the nupkg's entries + restore/run Prism.PackConsumer
```

`dotnet pack` **packages** the natives; it never builds them. Their existence is a checked precondition:
run with a missing or stale native, the pack fails naming the exact `zig build` command
(`Prism.csproj`'s `PrismVerifyNatives`). Nothing is ever hand-copied into the repo — `pack.sh` installs
to `zig-out-pack/<rid>/`, deliberately not the `zig-out/` the `test.sh` dev loop owns.

**A package cannot ship a `Prism.dll` and a native from different ABI majors.** Three numbers must agree
before anything is packed: the header's `PRISM_ABI_MAJOR/MINOR`, `NativeMethods.AbiMajor` (the constant
compiled into the `Prism.dll` being packed), and the `PRISM_ABI_STAMP=<major>.<minor>` marker linked into
each native binary (`cabi.zig`'s `prism_abi_stamp`). The stamp is read from the file's bytes rather than
by calling `prism_abi_version()`, because `prism_c.dll` is cross-compiled and cannot be loaded on the
host that packs it — and it is the only one of the three that is a property of the ARTIFACT, so it is
what catches a stale native left over from before an ABI bump. `zig build test` pins the first two to the
library itself.

**Not verified here:** the win-x64 half of the package is inspected, never executed — no Windows runtime
on this host. `win-validate.sh` runs the cross-built `prism_c.dll` under WSL, but against a
self-contained publish, not through the package.

`win-uia-check.sh` (program `Prism.UiaCheck`, a framework-dependent `net10.0-windows` publish that uses WPF's
`System.Windows.Automation` and no prism code) is the other Windows-only tool, also out of `test.sh` and the gate: it
serves `examples/web/` from WSL, starts headed Edge on it and drives the accessibility mirror through UI Automation
(`accessibility-web.md`). It needs Windows with Edge, the .NET desktop runtime and an unlocked desktop; exit 0 held,
1 an assertion failed, 2 could not run.

`win-embed-check.sh` (program `Prism.Sample.Embed`, a framework-dependent `net10.0-windows` WinForms publish; `net10.0` because `Prism.csproj` is) is the third, also out of `test.sh` and the gate: a panel blitting the pixel seam with `Bitmap.LockBits` `Format32bppRgb`, the mouse through the pointer stream (context synthesis off, `WM_CONTEXTMENU` forwarded as kind 5), resize relayouting the tree. `--self-test` PrintWindows the panel and compares the demo Image's pixel with the tree's, then posts a left press and release at the point `prism_control_rect` reports for a button (plus the panel's offset in the form) and asserts its action ran. Exit 0 held, 1 failed, 2 PrintWindow read black in a locked session. PrintWindow uses flag 0 (the plain `WM_PRINT` route): `PW_RENDERFULLCONTENT` read black in most runs while the session was locked.
