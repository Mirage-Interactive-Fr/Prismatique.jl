# Prismatique.jl

[![CI](https://github.com/Mirage-Interactive-Fr/Prismatique.jl/actions/workflows/CI.yml/badge.svg)](https://github.com/Mirage-Interactive-Fr/Prismatique.jl/actions/workflows/CI.yml)

**Give a set of Julia settings a name, then reuse it across runs.** Define
profiles in `Project.toml`, see where each value came from and compare
experiments without editing the defaults.

**Visual guides** · [Profiles and parameter grids](docs/profiles-and-grids.svg) · [Ramure × Prismatique](docs/code-and-configuration.svg)

<details>
<summary>Profiles and parameter grids</summary>

![Profiles and parameter grids](docs/profiles-and-grids.svg)

</details>

<details>
<summary>Ramure × Prismatique</summary>

![Ramure × Prismatique](docs/code-and-configuration.svg)

</details>

[Quick start](#quick-start) · [Parameter grids](#parameter-grids) ·
[Tests with Ramure](#test-julia-packages-with-ramure) ·
[Benchmarks with PerfChecker](#benchmark-with-perfchecker) ·
[History](#configuration-history)

## Quick start

Prismatique is in General and uses only Julia standard libraries. Start
Julia 1.13+ with `julia --project=.` in your project directory.

```julia
import Pkg
Pkg.add("Prismatique")
```

Add the following to the project's `Project.toml`. Pkg manages dependencies.
Prismatique reads the `[prism]` tables.

```toml
[prism]
schema = 1

[prism.profiles.quick]
jobs = 1
threads = 1
samples = 5
size = 1000

[prism.profiles.full]
extends = "quick"
threads = 4
samples = 30
size = 100000
lock = ["size"]
```

```julia
using Prismatique

profiles = load_profiles("Project.toml")
quick = resolve_profile(profiles, :quick)
full = resolve_profile(profiles, :full)

@assert full[:jobs] == 1
@assert full[:threads] == 4
@assert parameter_locked(full, :size)
@assert provenance(full, :size) == (source="full", locked_by="full")
```

The full run inherits the job count and fixes the input size so a caller
cannot silently change the workload. Try a temporary override.

```julia
trial = resolve_profile(profiles, :full; overrides=[:threads => 2])
@assert trial[:threads] == 2
@assert full[:threads] == 4
@show differences(full, trial)
```

A profile is data. Your program decides how to use it. Resolving `threads = 4`
leaves the running Julia process unchanged.

## Parameter grids

Compare two sample budgets at three thread counts. This constructs six
configurations without starting any processes or benchmarks.

```julia
axes_to_try = (:threads => [1, 2, 4], :samples => [10, 30])
rows = configuration_matrix(profiles, :full, axes_to_try; limit=6)
@assert length(rows) == 6
for row in rows
    println(fingerprint(row), "  ", row[:threads], "  ", row[:samples])
end
```

Use a tuple of pairs for axes of different types to avoid Julia promoting
mixed values. Store the fingerprint alongside the code revision, Julia
version and machine when comparing results.

## Test Julia packages with Ramure

Suppose you maintain the two repositories in the
[Ramure navigation example](https://github.com/Mirage-Interactive-Fr/Ramure.jl).
Add the profiles above to the same coordinator `Project.toml`. Install
the Julia library with `Pkg.add("Ramure")` and run this from that directory
after committing changes in both repositories.

```julia
using Ramure

function test_profile(config)
    results = Ramure.run_battery("navigation";
        instances=["default", "bounds"],
        jobs=config[:jobs], threads=config[:threads])
    return [(r.member, r.instance, r.state) for r in results]
end

test_profile(quick)
```

Use `test_profile(full)` to repeat the suite with four compute threads per
test process. Both profiles run one job at a time. Ramure sets the thread
count when launching Julia. The `bounds` instance forces bounds checks on.
Inspect every result, including `:no_suite` for a missing test entry point.

## Benchmark with PerfChecker

Install [PerfChecker](https://github.com/Mirage-Interactive-Fr/PerfChecker.jl)
with `Pkg.add("PerfChecker")` (example uses 1.2). This example passes only
`size` and `samples` to the benchmark. Setup and verification run outside the
timed sort. The callbacks run in the current Julia process.

```julia
using PerfChecker

function benchmark_sort(config)
    n = config[:size]
    scenario = (
        prepare = () -> collect(n:-1:1),
        operation = values -> sort!(values),
        verify = (values, result) -> result === values && issorted(values),
        cleanup = values -> nothing,
    )
    bundles = run_scenario(scenario; id="sort_descending",
        samples=config[:samples],
        qualification_limits="Interactive example in the current Julia process.")
    return (profile=fingerprint(config), bundles=bundles)
end

result = benchmark_sort(quick)
```

Try `benchmark_sort(full)` for a larger input and more samples. To compare
two implementations fairly, give both the same profile. The profile
fingerprint describes the full configuration, including fields this
particular benchmark does not use.

## Configuration history

Profiles can be saved as immutable snapshots without altering any Git branch.
The caller owns the location and the selected head. Store only public settings
and references to secrets. The snapshot contains the entire profile graph.

```julia
using Prismatique
graph = load_profiles()
mktempdir() do store
    initial = record_revision!(store, graph)
    next = record_revision!(store, graph; parents=[initial.id], message="QA baseline")
    @assert length(history(store, next.id)) == 2
    @assert composition_edges(load_profiles(initial)) == composition_edges(graph)
end
```

A revision digest covers the profile graph, ordered parent ids and message.
`fingerprint` instead compares the effective settings of a single run.
Use `differences(a, b)` to inspect value and origin changes. For an automatic
backend, supply the host decision to `resolve_choices` together with the
available options. This preserves the user's request alongside the selected
implementation. It never silently substitutes a missing explicit backend.

## Resolution rules

* Values are strings, signed 64-bit integers, finite 64-bit floats or booleans.
  Strings such as `"auto"` are application policy. The resolver preserves them.
* `extends` accepts a parent name or an ordered list. Every profile is checked
  on load, including unused ones. Cycles and unknown parents raise an error.
* Equal inherited values select the first locked source, or the first source
  when none is locked. Conflicting parents require an explicit child value of
  the same type. A lock blocks all overrides, including temporary overrides.
* An override must refer to an existing key. It never writes to the project.
* Matrix axes are sorted by name, with the first varying fastest. The default
  limit is 1,024 rows. The size is checked before expanding the product.
* `fingerprint` identifies resolved values and their types. Record the code
  revision, profile, runtime and machine separately for reproducible measurements.
  Never put credentials in configuration profiles.

## Development

From this checkout, run `julia --project=. -e 'using Pkg; Pkg.test()'`.
The repository uses its own `ci` profile to check the public API on Linux,
macOS and Windows. Development goes through feature branches into `dev`.
Qualified releases reach `main` before registration and tagging.

Licensed under the [European Union Public Licence 1.2](LICENSE).
