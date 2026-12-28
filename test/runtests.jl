using Prismatique, Test

profiles(s) = load_profiles(IOBuffer(s))
const source = """
[prism]
schema = 1

[prism.profiles.base]
threads = 2
renderer = "auto"
vsync = false

[prism.profiles.desktop]
extends = "base"
renderer = "gpu"
lock = ["renderer"]

[prism.profiles.audit]
trace = true

[prism.profiles.run]
extends = ["desktop", "audit"]
threads = 4
"""

@testset "composition, locks and origins" begin
    profileset = profiles(source)
    r = resolve_profile(profileset, :run)
    @test r[:threads] == 4
    @test r["renderer"] == "gpu"
    @test r[:trace]
    @test parameter_locked(r, :renderer)
    @test provenance(r, :renderer) == (source="desktop", locked_by="desktop")
    @test provenance(r, :vsync).source == "base"
    @test_throws KeyError r[:missing]
    @test_throws ArgumentError resolve_profile(profileset, :absent)
    @test_throws ArgumentError resolve_profile(profileset, :run; overrides=[:threads => true])
    @test_throws ArgumentError resolve_profile(profileset, :run; overrides=[:renderer => "cpu"])
    @test_throws ArgumentError resolve_profile(profileset, :run; overrides=[:typo => true])
    other = resolve_profile(profileset, :run; overrides=Dict("threads" => 8))
    @test other[:threads] == 8
    @test r[:threads] == 4
    @test fingerprint(other) != fingerprint(r)
    @test length(fingerprint(r)) == 64
    @test fingerprint(r) == fingerprint(resolve_profile(profiles(source), "run"))
end

@testset "reject malformed graphs before use" begin
    for extra in ("extends = 'unknown'", "extends = 'a'", "lock = ['missing']",
                  "extends = 'b'\n[prism.profiles.b]\nextends = 'a'",
                  "extends = 'run'\nrenderer = 'cpu'", "extends = 'base'\nthreads = 1.0",
                  "a = [1,2]", "threads = nan", "extends = ['base', 'base']")
        @test_throws ArgumentError profiles(source * "\n[prism.profiles.a]\n" * extra)
    end
    conflict = """
    [prism.profiles.a]
    x = 1
    [prism.profiles.b]
    x = 2
    [prism.profiles.c]
    extends = ["a", "b"]
    """
    @test_throws ArgumentError profiles(conflict)
    @test resolve_profile(profiles(conflict * "x = 3"), "c")[:x] == 3
    @test_throws ArgumentError profiles(replace(source, "schema = 1" => "schema = 2"))
end

@testset "bounded matrix" begin
    p = profiles(source)
    axes = (:vsync => [false, true], :threads => [1, 2])
    rows = configuration_matrix(p, :run, axes)
    @test length(rows) == 4
    @test [r[:threads] for r in rows] == [1, 2, 1, 2]
    @test length(unique(fingerprint.(rows))) == 4
    @test fingerprint.(rows) == fingerprint.(configuration_matrix(p, :run, reverse(axes)))
    @test length(configuration_matrix(p, :run, [])) == 1
    @test_throws ArgumentError configuration_matrix(p, :run, axes; limit=3)
    @test_throws ArgumentError configuration_matrix(p, :run, [:threads => Int[]])
    @test_throws ArgumentError configuration_matrix(p, :run, [:renderer => ["x"]])
end

@testset "history is distinct from composition" begin
    mktempdir() do store
        graph = profiles(source)
        @test ("desktop", "run") in composition_edges(graph)
        a = record_revision!(store, graph)
        @test record_revision!(store, graph).id == a.id
        edited = profiles(replace(source,"threads = 4"=>"threads = 6"))
        b = record_revision!(store, edited; parents=[a.id])
        c = record_revision!(store, graph; parents=[a.id], message="another branch")
        d = record_revision!(store, edited; parents=[b.id,c.id])
        @test length(history(store,d.id)) == 4
        @test read_revision(store,d.id).parents == (b.id,c.id)
        @test resolve_profile(load_profiles(a), "run")[:threads] == 4
        @test resolve_profile(load_profiles(d), "run")[:threads] == 6
        @test only(differences(resolve_profile(graph,:run),resolve_profile(edited,:run))).key == "threads"
        @test_throws ArgumentError read_revision(store,"../other")
        @test_throws ArgumentError record_revision!(store, graph; parents=[a.id,a.id])
        write(joinpath(store, a.id * ".toml"), "tampered")
        @test_throws ArgumentError read_revision(store, a.id)
    end
end

@testset "backend choices" begin
    graph = profiles(source)
    base = resolve_profile(graph,"base")
    choices = Dict(:renderer=>["cpu","gpu"])
    @test only(resolve_choices(base, choices; automatic=Dict(:renderer=>"cpu"))).effective == "cpu"
    @test base[:renderer] == "auto"
    @test_throws ArgumentError resolve_choices(base, choices)
    @test_throws ArgumentError resolve_choices(resolve_profile(graph, :desktop), Dict(:renderer=>["cpu"]))
end
