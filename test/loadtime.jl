# The design's load-time targets (Part VII): under a second to load the
# package, and under a second from there to the first saved chart, once it is
# precompiled. Each is measured in a fresh process, three times, and the median
# held to the budget: one second, or CHARTS_LOAD_BUDGET seconds where the
# machine is slow or shared, as in continuous integration. From the package
# folder:
#
#   julia --project=. test/loadtime.jl

using Statistics

const BUDGET = parse(Float64, get(ENV, "CHARTS_LOAD_BUDGET", "1"))
const PROJECT = dirname(@__DIR__)
const PROBE = """
t0 = time_ns()
using Charts
t1 = time_ns()
c = chart((x = [1, 2, 3], y = [2.0, 1.0, 3.0]), :x, :y)
save(joinpath(mktempdir(), "first.pdf"), c)
t2 = time_ns()
print((t1 - t0) / 1e9, ' ', (t2 - t1) / 1e9)
"""

run(`$(Base.julia_cmd()) --project=$PROJECT --startup-file=no -e "using Charts"`)      # precompile first
times = map(1:3) do _
    parse.(Float64, split(read(`$(Base.julia_cmd()) --project=$PROJECT --startup-file=no -e $PROBE`, String)))
end
load, first_chart = median(first.(times)), median(last.(times))
println("load: ", round(load; digits = 2), " s; first saved chart: ", round(first_chart; digits = 2), " s (budget ", BUDGET, " s each)")
load <= BUDGET || error("loading Charts took $(round(load; digits = 2)) s, over the budget of $BUDGET s")
first_chart <= BUDGET || error("the first saved chart took $(round(first_chart; digits = 2)) s, over the budget of $BUDGET s")
