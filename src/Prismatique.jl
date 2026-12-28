"""Deterministic composition of typed configuration profiles from Project.toml."""
module Prismatique
using SHA, TOML
export load_profiles, resolve_profile, provenance, parameter_locked, fingerprint, configuration_matrix

const Scalar = Union{String, Int64, Float64, Bool}

struct Profile
    parents::Vector{String}
    values::Dict{String,Scalar}
    locks::Vector{String}
end

struct Setting
    value::Scalar
    source::String
    lock::Union{Nothing,String}
end

"""An immutable snapshot of the effective settings, in lexical order."""
struct Resolution
    name::String
    entries::Tuple{Vararg{Pair{String,Setting}}}
end

function setting(r::Resolution, key)
    for (name, value) in r.entries
        name == String(key) && return value
    end
    throw(KeyError(key))
end
Base.getindex(r::Resolution, key) = setting(r, key).value
Base.keys(r::Resolution) = first.(r.entries)

"""Return the profile that supplied a value and the profile that locked it, if any."""
function provenance(r::Resolution, key)
    s = setting(r, key)
    return (source=s.source, locked_by=s.lock)
end

"""Return whether a setting is fixed for all descendants."""
parameter_locked(r::Resolution, key) = !isnothing(setting(r, key).lock)

fail(msg) = throw(ArgumentError(msg))

function names_list(values, field)
    values isa AbstractVector && all(x -> x isa String && !isempty(x), values) ||
        fail("$field must be an array of names")
    allunique(values) || fail("Duplicate name in $field")
    return String[values...]
end

function scalar(value, key)
    value isa Scalar || fail("Expected a scalar for $key")
    value isa Float64 && !isfinite(value) && fail("Non-finite value for $key")
    return value
end

function parse_profile(name, row)
    row isa AbstractDict || fail("Expected a table for $name")
    parents = get(row, "extends", String[])
    parents isa String && (parents = [parents])
    values = Dict{String,Scalar}()
    for (key, value) in row
        key in ("extends", "lock") && continue
        isempty(strip(key)) && fail("Empty key in $name")
        values[key] = scalar(value, key)
    end
    return Profile(names_list(parents, "extends"), values, names_list(get(row, "lock", String[]), "lock"))
end

struct Profiles
    profiles::Dict{String,Profile}
    resolved::Dict{String,Resolution}
end

function combine(name, row, parents)
    candidates = Dict{String,Vector{Setting}}()
    for parent in parents, (key, setting) in parent.entries
        push!(get!(candidates, key, Setting[]), setting)
    end
    result = Dict{String,Setting}()
    for key in sort!(collect(union(keys(candidates), keys(row.values))))
        inherited = get(candidates, key, Setting[])
        locked = filter(s -> !isnothing(s.lock), inherited)
        if haskey(row.values, key)
            value = row.values[key]
            all(s -> typeof(s.value) == typeof(value), inherited) || fail("$name changes type of $key")
            isempty(locked) || fail("$name overrides locked $key")
            chosen = Setting(value, name, nothing)
        else
            chosen = first(isempty(locked) ? inherited : locked)
            all(s -> typeof(s.value) == typeof(chosen.value) && isequal(s.value, chosen.value), inherited) ||
                fail("Conflicting parents for $name.$key")
        end
        result[key] = chosen
    end
    for key in row.locks
        haskey(result, key) || fail("Cannot lock absent $name.$key")
        s = result[key]
        isnothing(s.lock) && (result[key] = Setting(s.value, s.source, name))
    end
    return Resolution(name, Tuple(sort!(collect(result); by=first)))
end

function visit!(profiles, name, stack)
    haskey(profiles.resolved, name) && return profiles.resolved[name]
    name in stack && fail("Cycle: " * join([stack; name], " -> "))
    haskey(profiles.profiles, name) || fail("Unknown profile: $name")
    row = profiles.profiles[name]
    push!(stack, name)
    parents = Resolution[visit!(profiles, parent, stack) for parent in row.parents]
    pop!(stack)
    return profiles.resolved[name] = combine(name, row, parents)
end

"""
    load_profiles(file="Project.toml")

Read a TOML file or IO stream. Validate all profiles, including unused parents,
before returning the graph. No scripts or environment variables are evaluated.
"""
function load_profiles(file="Project.toml")
    doc = file isa IO ? TOML.parse(read(file, String)) : TOML.parsefile(file)
    cfg = get(doc, "prism", nothing)
    cfg isa AbstractDict || fail("Expected [prism]")
    get(cfg, "schema", 1) === 1 || fail("Unsupported Prism schema")
    all(k -> k in ("schema", "profiles"), keys(cfg)) || fail("Unknown [prism] field")
    rows = get(cfg, "profiles", nothing)
    rows isa AbstractDict && !isempty(rows) || fail("Expected [prism.profiles.NAME]")
    profiles = Profiles(Dict{String,Profile}(), Dict{String,Resolution}())
    for name in sort!(collect(keys(rows)))
        isempty(strip(name)) && fail("Empty profile name")
        profiles.profiles[name] = parse_profile(name, rows[name])
    end
    for name in sort!(collect(keys(rows)))
        visit!(profiles, name, String[])
    end
    return profiles
end

"""
    resolve_profile(profiles, name; overrides=())

Apply temporary key => value pairs to an existing profile. Keys must exist,
match their inherited type and remain unlocked. The original profile is unchanged.
"""
function resolve_profile(profiles::Profiles, name; overrides=())
    base = get(profiles.resolved, String(name), nothing)
    isnothing(base) && fail("Unknown profile: $name")
    isempty(overrides) && return base
    values = Dict{String,Scalar}()
    for (key, value) in overrides
        k = String(key)
        k in keys(base) || fail("Unknown parameter: $k")
        haskey(values, k) && fail("Duplicate override: $k")
        values[k] = scalar(value, k)
    end
    return combine("<override>", Profile(String[], values, String[]), [base])
end

"""SHA-256 of effective scalar values and types. Profile names, locks and origins are excluded."""
function fingerprint(r::Resolution)
    io = IOBuffer()
    for (key, setting) in r.entries
        v = setting.value
        text = v isa Float64 ? bitstring(v) : string(v)
        print(io, ncodeunits(key), ':', key, ':', typeof(v), ':', ncodeunits(text), ':', text, '\n')
    end
    return bytes2hex(sha256(take!(io)))
end

"""
    configuration_matrix(profiles, name, axes; limit=1024)

Resolve a bounded Cartesian product in lexical axis order. The first axis varies fastest.
"""
function configuration_matrix(profiles, name, axes; limit::Int=1024)
    limit > 0 || fail("Expected a positive matrix limit")
    ordered = sort!(Any[p for p in axes]; by=p -> String(first(p)))
    count = 1
    for (_, choices) in ordered
        choices isa AbstractVector && !isempty(choices) || fail("Expected a nonempty axis vector")
        length(choices) <= div(limit, count) || fail("Matrix exceeds $limit configurations")
        count *= length(choices)
    end
    isempty(ordered) && return [resolve_profile(profiles, name)]
    rows = Resolution[]
    for values in Iterators.product((last(p) for p in ordered)...)
        push!(rows, resolve_profile(profiles, name; overrides=zip(first.(ordered), values)))
    end
    return rows
end

export profile_table, composition_edges, record_revision!, read_revision, history, differences, resolve_choices
include("history.jl")

end
