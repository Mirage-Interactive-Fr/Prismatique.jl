"""One immutable configuration revision, independent of any code revision."""
struct Revision
    id::String
    parents::Tuple{Vararg{String}}
    profiles::String
    message::String
end

function check_id(id)
    id isa String && occursin(r"\A[0-9a-f]{64}\z", id) || fail("Invalid revision id")
    return id
end

function stored_profile(p)
    table = Dict{String,Any}(p.values)
    isempty(p.parents) || (table["extends"] = copy(p.parents))
    isempty(p.locks) || (table["lock"] = sort(p.locks))
    return table
end

canonical(table) = sprint(io -> TOML.print(io, table; sorted=true))

"""Return a detached copy of profile settings suitable for TOML editing."""
function profile_table(graph::Profiles)
    rows = Dict(k => stored_profile(v) for (k,v) in graph.profiles)
    return Dict{String,Any}("schema"=>1, "profiles"=>rows)
end

"""Return (parent, child) edges of composition. The order of parents is significant."""
function composition_edges(graph::Profiles)
    return [(parent, name) for name in sort!(collect(keys(graph.profiles)))
                           for parent in graph.profiles[name].parents]
end

function contents(graph, parents, message)
    profile = canonical(Dict("prism" => profile_table(graph)))
    load_profiles(IOBuffer(profile))
    return canonical(Dict{String,Any}("format"=>1, "parents"=>collect(String, parents),
                                      "message"=>message, "profiles"=>profile))
end

"""Load a revision, checking both its content digest and the stored profiles."""
function read_revision(store, id)
    file = joinpath(store, check_id(id) * ".toml")
    islink(file) && fail("Linked revision file")
    raw = read(file, String)
    bytes2hex(sha256(raw)) == id || fail("Revision digest mismatch")
    data = TOML.parse(raw)
    data["format"] === 1 || fail("Unsupported history format")
    names = names_list(data["parents"], "parents")
    foreach(check_id, names)
    load_profiles(IOBuffer(data["profiles"]))
    return Revision(id, Tuple(names), data["profiles"], data["message"])
end

"""Reconstruct the profile graph from a verified revision."""
load_profiles(rev::Revision) = load_profiles(IOBuffer(rev.profiles))

"""
    record_revision!(store, profiles; parents=(), message="")

Persist only the profile graph and history metadata. Identical records share
the same id. No branch or current pointer is implicitly moved.
"""
function record_revision!(store, graph::Profiles; parents=(), message::String="")
    islink(store) && fail("Linked revision store")
    ids = String[check_id(p) for p in parents]
    allunique(ids) || fail("Duplicate revision parents")
    foreach(id -> read_revision(store, id), ids)
    raw = contents(graph, ids, message)
    id = bytes2hex(sha256(raw))
    mkpath(store)
    path = joinpath(store, id * ".toml")
    if !ispath(path)
        mktemp(store) do tmp, io
            write(io, raw)
            close(io)
            try
                hardlink(tmp, path)
            catch e
                isfile(path) || rethrow(e)
            end
        end
    end
    return read_revision(store, id)
end

"""Follow all parent links once and return revisions in child-first traversal order."""
function history(store, head)
    seen = Set{String}()
    rows = Revision[]
    pending = [check_id(head)]
    while !isempty(pending)
        id = pop!(pending)
        id in seen && continue
        push!(seen, id)
        row = read_revision(store, id)
        push!(rows, row)
        append!(pending, reverse(row.parents))
    end
    return rows
end

"""Compare effective values and their provenance across any two profiles."""
function differences(a::Resolution, b::Resolution)
    left, right = Dict(a.entries), Dict(b.entries)
    rows = NamedTuple[]
    for key in sort!(collect(union(keys(left), keys(right))))
        x, y = get(left, key, nothing), get(right, key, nothing)
        isequal(x,y) || push!(rows, (key=key, before=x, after=y))
    end
    return rows
end

"""
    resolve_choices(profile, choices; automatic=Dict())

Validate finite backend choices. An explicit setting must be supported. An
`"auto"` setting requires a selection supplied by the host. Locks protect the
request and the returned records preserve both requested and actual values.
"""
function resolve_choices(profile::Resolution, choices; automatic=Dict())
    rows = NamedTuple[]
    for name in sort!(collect(keys(choices)); by=String)
        values = choices[name]
        values isa AbstractVector && all(x -> x isa String && x != "auto", values) ||
            fail("Expected concrete choices for $name")
        request = profile[name]
        value = request == "auto" ? get(automatic, name, nothing) : request
        value in values || fail("Unsupported selection for $name: $value")
        push!(rows, (key=String(name), requested=request, effective=value,
                     provenance=provenance(profile, name)))
    end
    return rows
end
