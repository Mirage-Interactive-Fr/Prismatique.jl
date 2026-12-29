# Prismatique.jl

[![CI](https://github.com/Mirage-Interactive-Fr/Prismatique.jl/actions/workflows/CI.yml/badge.svg)](https://github.com/Mirage-Interactive-Fr/Prismatique.jl/actions/workflows/CI.yml)

Compose named configuration profiles in a Julia project. Find out which profile set
a parameter, protect a value against overrides, and run a bounded grid of experiments.
Prismatique works with Julia 1.13 or newer and depends only on standard libraries.

## Install

Until registration in General completes, use the public repository.

```julia
using Pkg
Pkg.add(url="https://github.com/Mirage-Interactive-Fr/Prismatique.jl")
```

## Model an experiment

Add this example to the project's `Project.toml`. Julia's package manager still
owns the dependency graph. Prismatique reads only the `[prism]` tables.

```toml
[prism]
schema = 1

[prism.profiles.base]
renderer = "auto"
threads = 2
vsync = false

[prism.profiles.desktop]
extends = "base"
renderer = "gpu"
lock = ["renderer"]

[prism.profiles.instrumented]
trace = true

[prism.profiles.benchmark]
extends = ["desktop", "instrumented"]
threads = 4
```

```julia
using Prismatique

profiles = load_profiles("Project.toml")
trial_base = resolve_profile(profiles, :benchmark)
@assert trial_base[:threads] == 4
@assert parameter_locked(trial_base, :renderer)
@assert provenance(trial_base, :renderer) == (source="desktop", locked_by="desktop")

trial = resolve_profile(profiles, :benchmark; overrides=[:threads => 8])
@assert trial_base[:threads] == 4
@assert trial[:threads] == 8

axes = (:threads => [1, 2, 4], :vsync => [false, true])
rows = configuration_matrix(profiles, :benchmark, axes; limit=16)
@assert length(rows) == 6
for row in rows
    println(fingerprint(row), "  ", row[:threads], "  ", row[:vsync])
end
```

Use a tuple of pairs for axes of different types. Julia may promote booleans
to integers in a vector literal containing integer and boolean vectors.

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

## Independent configuration history in version 0.2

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
