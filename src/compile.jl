# From specification to scene. The stages follow the layered grammar:
#
#   1 normalise   composite marks lower to primitives; layers are checked
#   2 resolve     layers get their columns; dates become milliseconds; marks
#                 are picked for the quick form; statistics and positions chosen
#   3 transform   nonlinear scale transformations, before any statistic
#   4 compute     statistics, per layer, facet panel and group
#   5 arrange     position adjustments: stack, fill, dodge, jitter
#   6 train       each scale's domain over every layer (the only global step)
#   7 map         data to the unit square        ┐
#   8 project     coordinates (Cartesian here)   ├ in layout.jl, which needs
#   9 lay out     text, ticks, guides, panels    │ the panels' sizes first
#  10 assemble    the scene                      ┘

"""Where a row's mark was drawn, for annotations that target the row."""
struct Anchor
    x::Float64
    y::Float64
    panel::Int
    r::Float64                       # the mark's radius at the anchor: labels keep clear of it
    color::Union{Nothing,String}
    series::Int
    layer::Int
    rank::Int                        # which mark to prefer when several draw the row: points first
    side::Symbol                     # where a label reads best: :E of a point, :N of a bar's end
end

mutable struct Context
    chart::Chart
    theme::Theme
    rules::Vector{RuleNote}
    interactive::Bool                                    # build the interaction subtree
    paths::Vector{Tuple{Int,Int,Int,Vector{Int}}}        # drawn paths: layer, panel, group, rows
    anchors::Dict{Tuple{UInt,Int},Vector{Anchor}}        # (table, source row) => where its marks were drawn
    highlighted::Union{Nothing,Vector{Any}}              # series levels that stand out, when highlighting picks whole series
    align::NTuple{4,Float64}                             # least insets of the panels from the chart's edges (top, right, bottom, left), to line up with neighbours
    frame::NTuple{4,Float64}                             # the insets the panels took, recorded by the layout
    domains::Dict{Symbol,Tuple{Float64,Float64}}         # the position scales' final domains, in data units
    cache::Dict{Symbol,Any}                              # what is computed once per build, such as time's frames
end
Context(c::Chart, t::Theme, rules::Vector{RuleNote}; interactive::Bool = false, align = (0.0, 0.0, 0.0, 0.0)) =
    Context(c, t, rules, interactive, Tuple{Int,Int,Int,Vector{Int}}[], Dict{Tuple{UInt,Int},Vector{Anchor}}(), nothing,
            Float64.(align), (0.0, 0.0, 0.0, 0.0), Dict{Symbol,Tuple{Float64,Float64}}(), Dict{Symbol,Any}())

note!(ctx::Context, property, value, rule, because) = push!(ctx.rules, RuleNote(string(property), string(value), string(rule), string(because)))

"""One layer after resolution: aesthetic columns, source rows and settings."""
mutable struct LayerData
    index::Int
    mark::Mark
    stat::Stat
    position::Position
    cols::Dict{Symbol,AbstractVector}
    rows::Vector{Int}
    labels::Dict{Symbol,String}
    attrs::Dict{Symbol,Any}
    orientation::Symbol             # :vertical (categories along x) or :horizontal
    time::Dict{Symbol,Symbol}       # axis => :date or :datetime
    rules::Vector{Tuple{BitVector,Dict{Symbol,Any}}}   # style rules: the source rows they match, and their settings
    table::Any                      # the source table, or nothing for a rule without data
    highlight::BitVector            # the source rows that stand out; empty when nothing is highlighted
    extras::Dict{Symbol,Any}        # interaction aesthetics, read from source rows: tooltip fields, href, id, drill
end

const AESTHETICS = (:x, :y, :color, :fill, :size, :opacity, :shape, :linetype, :group, :ymin, :ymax, :xmin, :xmax, :xend, :yend, :label,
                    :tooltip, :href, :id, :drill, :time)
# Aesthetics for the web (Tier 1 of Part IV): what a tooltip lists, a link,
# an identity across states, the child data a mark opens, and time, which
# plays the rows frame by frame.
const INTERACTION_AESTHETICS = (:tooltip, :href, :id, :drill, :time)
const DISCRETE_GROUPING = (:color, :fill, :shape, :linetype)
axisof(a::Symbol) = a in (:x, :xmin, :xmax, :xend) ? :x : a in (:y, :ymin, :ymax, :yend) ? :y : nothing
valueaxis(ld::LayerData) = ld.orientation === :vertical ? :y : :x
cataxis(ld::LayerData) = ld.orientation === :vertical ? :x : :y
isfixed(ld::LayerData) = isempty(ld.cols)            # a rule at constant values, without data

# The id of the mark drawn for row `i` of a layer: the source row when rows
# are drawn as they are (`l2-r17`), the computed row otherwise (`l2-s3`).
markid(ld::LayerData, i) = ld.stat isa Identity ? "l$(ld.index)-r$(ld.rows[i])" : "l$(ld.index)-s$i"

# ---- 1. normalise ----

function normalise(ctx::Context)
    layers = reduce(vcat, [lower(unblend(l)) for l in ctx.chart.layers.layers])
    layers = [l.data === nothing ? l : prepare_layer(l.data, l, ctx) for l in layers]
    for (i, l) in enumerate(layers)
        l.mark === nothing && throw(ArgumentError("layer $i has no mark: multiply it by `line()`, `point()`, `bar()` or another mark"))
        allowed = attributes_allowed(l.mark)
        for (k, _) in l.attributes
            k in allowed ||
                throw(ArgumentError("`$(markname(l.mark))` has no setting `$k`$(suggest(k, allowed)); it takes " * join(allowed, ", ")))
        end
        for r in l.rules, (k, _) in r.attributes
            k in allowed && !(k in STRUCTURAL) ||
                throw(ArgumentError("`style` cannot set `$k` on `$(markname(l.mark))`$(suggest(k, setdiff(allowed, STRUCTURAL))); it sets " *
                                    join(setdiff(allowed, STRUCTURAL), ", ")))
        end
        if l.mark isa RuleMark && l.data === nothing
            isempty(l.mapping) || throw(ArgumentError("a rule with a mapping needs data: multiply it by `data(table)`"))
            any(p -> first(p) in (:x, :y), l.attributes) ||
                throw(ArgumentError("`rule` needs a value, as in `rule(y = 0)`, or data and a mapping"))
            continue
        end
        l.data === nothing && throw(ArgumentError("layer $i has no data: multiply it by `data(table)`"))
        isempty(l.mapping) && throw(ArgumentError("layer $i maps no columns: multiply it by `mapping(...)`"))
    end
    layers
end

# A data source that lives elsewhere, such as a database, may answer a layer
# that reduces its data (M4, bins) with the reduced rows, computed where the
# data are: it returns the layer to draw instead. Tables in memory are drawn
# as they are.
prepare_layer(table, l::Layer, ctx::Context) = l

# ---- 2. resolve ----

colname(c::Symbol) = c
colname(c::AbstractString) = Symbol(c)
colname(c::Pair) = colname(first(c))
collabel(c::Pair) = string(last(c))
collabel(c) = nothing

hascolumn(table, c) = colname(c) in Tables.columnnames(Tables.columns(table))

function getcolumn(table, c)
    cols = Tables.columns(table)
    name = colname(c)
    names = Tables.columnnames(cols)
    name in names || throw(ArgumentError("no column $(repr(name)); the table has " * join(repr.(collect(names)), ", ")))
    Tables.getcolumn(cols, name)
end

function metadata_label(table, name::Symbol)
    try
        DataAPI.colmetadatasupport(typeof(table)).read || return nothing
        v = DataAPI.colmetadata(table, name, "label", nothing)
        v === nothing ? nothing : string(v)
    catch
        nothing
    end
end

function aesthetics(m::Mapping)
    aes = Pair{Symbol,Any}[]
    length(m.positional) > 2 &&
        throw(ArgumentError("`mapping` takes at most two positional columns, for x and y; map others by name, as in `color = :region`"))
    for (k, c) in zip((:x, :y), m.positional)
        push!(aes, k => c)
    end
    for (k, c) in m.named
        k in AESTHETICS || throw(ArgumentError("unknown aesthetic `$k`; the aesthetics are " * join(AESTHETICS, ", ")))
        any(p -> first(p) == k, aes) && throw(ArgumentError("`$k` is mapped twice"))
        push!(aes, k => c)
    end
    aes
end

facet_columns(f::FacetSpec) = f.wrap !== nothing ? Pair{Symbol,Any}[:facet_col => f.wrap] :
    Pair{Symbol,Any}[k => v for (k, v) in ((:facet_row, f.rows), (:facet_col, f.cols)) if v !== nothing]

function resolve(ctx::Context, layers::Vector{Layer})
    out = LayerData[]
    for (i, l) in enumerate(layers)
        attrs = point_settings(l.mark, l.attributes)
        time = Dict{Symbol,Symbol}()
        for ax in (:x, :y)                               # constant positions, as in `rule(x = Date(2020))`
            haskey(attrs, ax) || continue
            v = attrs[ax]
            if v isa Dates.TimeType
                time[ax] = timekind(typeof(v))
                attrs[ax] = timevalue(v)
            end
        end
        if l.data === nothing
            rules = [(trues(0), point_settings(l.mark, r.attributes)) for r in l.rules if r.condition === nothing]
            length(rules) == length(l.rules) || throw(ArgumentError("a rule without data can only be styled for all its marks: `style(; ...)`"))
            push!(out, LayerData(i, l.mark, Identity(), NoPosition(), Dict{Symbol,AbstractVector}(), Int[],
                                 Dict{Symbol,String}(), attrs, :vertical, time, rules, nothing, falses(0), Dict{Symbol,Any}()))
            continue
        end
        cols = Dict{Symbol,AbstractVector}()
        labels = Dict{Symbol,String}()
        extras = Dict{Symbol,Any}()
        for (k, c) in aesthetics(l.mapping)
            if k in INTERACTION_AESTHETICS              # read per source row, never grouped or dropped
                extras[k] = k === :tooltip ? tooltip_fields(l.data, c) : getcolumn(l.data, c)
                continue
            end
            cols[k] = getcolumn(l.data, c)
            labels[k] = something(collabel(c), metadata_label(l.data, colname(c)), string(colname(c)))
        end
        if ctx.chart.facet !== nothing
            for (k, c) in facet_columns(ctx.chart.facet)
                if hascolumn(l.data, c)
                    cols[k] = getcolumn(l.data, c)
                    labels[k] = something(collabel(c), string(colname(c)))
                else
                    note!(ctx, "layer $i", "in every panel", "facet-repeat", "its data have no column $(repr(colname(c)))")
                end
            end
        end
        n = length(first(values(cols)))
        rules = [(condition_mask(ctx, l, r.condition, n), point_settings(l.mark, r.attributes)) for r in l.rules]
        conditions = [(r.condition isa Selection ? (r.condition, false) : (r.condition.sel, true), point_settings(l.mark, r.attributes))
                      for r in l.rules if r.condition isa Union{Selection,NotSelected}]
        hc = ctx.chart.highlight === nothing ? nothing : ctx.chart.highlight.condition
        hl = hc === nothing || (hc isa Pair && !hascolumn(l.data, first(hc))) ? falses(0) : rule_mask(l.data, hc, n)
        keep = [all(((k, v),) -> drawable(k, v[r]), cols) for r in 1:n]
        # a filter by a selection drops, in print, the rows its starting state leaves out
        sf = get(ctx.chart.interaction.options, :filter, nothing)
        if sf isa Selection && !ctx.interactive
            keep .&= selection_mask(sf, l, n)
        end
        dropped = n - count(keep)
        dropped > 0 && note!(ctx, "layer $i rows", "$dropped left out", "drop-missing",
                           "rows with a missing value in a mapped column, or a number that is not finite on an axis or a numeric scale, cannot be drawn")
        for k in collect(keys(cols))
            cols[k] = collect(cols[k][keep])
        end
        rows = findall(keep)
        isempty(rows) && throw(ArgumentError("layer $i has no rows left to draw"))
        # Dates and times become milliseconds on their axis.
        for (k, v) in collect(cols)
            ax = axisof(k)
            T = nonmissingtype(eltype(v))
            (ax === nothing || !(T <: Dates.TimeType)) && continue
            kind = timekind(T)
            kind === :none && throw(ArgumentError("$T cannot go on an axis yet; use Date or DateTime"))
            get(time, ax, kind) == kind || throw(ArgumentError("the $ax axis mixes dates and times"))
            time[ax] = kind
            cols[k] = timevalue.(v)
        end
        mark = l.mark isa AutoMark ? pick_mark(ctx, i, cols, time) : l.mark
        stat, orientation = choose_stat(ctx, i, mark, cols, attrs)
        check_required(mark, stat, cols)
        if stat isa Union{Bin2d,HexBin}
            for a in (:color, :fill)
                haskey(cols, a) && throw(ArgumentError("`$(stat isa Bin2d ? "bin2d" : "hexbin")` colours its cells by their count, so `$a` cannot be mapped; facet to compare groups"))
            end
        end
        position = choose_position(ctx, i, mark, attrs, cols)
        isempty(conditions) || (extras[:conditions] = conditions)
        push!(out, LayerData(i, mark, stat, position, cols, rows, labels, attrs, orientation, time, rules, l.data, hl, extras))
    end
    out
end

# Whether a row's value on aesthetic `k` can be drawn. A missing value cannot;
# nor can a number that is not finite (NaN, ±Inf, or a ratio such as 1//0)
# where the aesthetic is read on a scale of numbers (a position, or a colour,
# fill, size or opacity), since it has no place on one and no ticks, ramp or
# range can be found around it.
const NUMBER_SCALES = (:color, :fill, :size, :opacity)
drawable(k::Symbol, x) = !ismissing(x) && !((axisof(k) !== nothing || k in NUMBER_SCALES) && x isa Real && !isfinite(x))

# Whether a column holds numbers only, as statistics and transformations need.
allnumbers(v::AbstractVector) = eltype(v) <: Real || all(x -> x isa Real, v)

# The fields a `tooltip` mapping lists: `:col`, `:col => "Label"`,
# `:col => format` or `:col => ("Label", format)`, alone or in a tuple.
function tooltip_fields(table, spec)
    specs = spec isa Union{Tuple,AbstractVector} ? collect(spec) : [spec]
    map(specs) do s
        col, rest = s isa Pair ? (first(s), last(s)) : (s, nothing)
        label, fmt = rest isa AbstractString ? (String(rest), nothing) : rest isa Tuple ? (String(rest[1]), rest[2]) :
                     rest === nothing ? (nothing, nothing) : (nothing, rest)
        fmt === nothing || fmt isa Union{NumberFormat,Function,AbstractString} ||
            throw(ArgumentError("a tooltip field's format is a number format, such as `percent`, a date pattern or a function"))
        name = colname(col)
        (something(label, metadata_label(table, name), string(name)), getcolumn(table, col), fmt)
    end
end

# Settings as a dictionary; a point's `size` is its diameter, kept as a radius.
function point_settings(mark, pairs)
    attrs = Dict{Symbol,Any}(pairs)
    mark isa PointMark && haskey(attrs, :size) && (attrs[:radius] = topt(pop!(attrs, :size)) / 2)
    attrs
end

# Which rows a style rule applies to. A rule on a selection applies in print
# where the selection's starting state says; on the web the runtime applies
# it, so the drawing leaves it out.
function condition_mask(ctx::Context, l::Layer, cond, n)
    cond isa Selection && return ctx.interactive ? falses(n) : selection_mask(cond, l, n)
    cond isa NotSelected && return ctx.interactive ? falses(n) : .!selection_mask(cond.sel, l, n)
    rule_mask(l.data, cond, n)
end

# Which rows of a table a style rule's condition picks.
function rule_mask(table, cond, n)
    cond === nothing && return trues(n)
    picked(x) = x === true
    if cond isa Pair
        col = getcolumn(table, first(cond))
        v = last(cond)
        test = v isa Function ? v : v isa Union{AbstractVector,AbstractSet,Tuple} ? (x -> x in v) : (x -> isequal(x, v))
        return BitVector([picked(test(x)) for x in col])
    elseif cond isa Function
        return BitVector([picked(cond(r)) for r in Tables.rows(table)])
    end
    throw(ArgumentError("a style condition is `:column => value`, `:column => [values]`, `:column => predicate` or a function of the row"))
end

# Show Me's idea, for the quick form: the mark follows from the column types.
function pick_mark(ctx, i, cols, time)
    x = cols[:x]
    if !haskey(cols, :y)
        note!(ctx, "mark", "bar", "pick-mark", "one column: count its values")
        return BarMark()
    end
    y = cols[:y]
    xc, yc = iscontinuous(x), iscontinuous(y)
    if xc && yc
        groups = haskey(cols, :color) ? cols[:color] : fill(nothing, length(x))
        one_per_x = length(unique(zip(x, groups))) == length(x)
        ordered = haskey(time, :x) || nonmissingtype(eltype(x)) <: Integer || looks_like_years(x)
        if one_per_x && ordered
            note!(ctx, "mark", "line", "pick-mark", "x is ordered, with one y per x in each group")
            return LineMark()
        end
        note!(ctx, "mark", "point", "pick-mark", "both columns are numbers")
        return PointMark()
    elseif xc != yc
        note!(ctx, "mark", "bar", "pick-mark", "a category against a number")
        return BarMark()
    end
    throw(ArgumentError("cannot choose a mark for two categorical columns; give one with `line()`, `point()` or `bar()`"))
end

# Which axis holds categories, for marks that have one: x unless only y does.
function orientation_of(cols)
    hasx, hasy = haskey(cols, :x), haskey(cols, :y)
    hasx && hasy && return iscontinuous(cols[:x]) && !iscontinuous(cols[:y]) ? :horizontal : :vertical
    hasx ? :vertical : :horizontal
end

function choose_stat(ctx, i, mark::Mark, cols, attrs)
    explicit = haskey(attrs, :stat) ? tostat(attrs[:stat]) : nothing
    if mark isa BarMark
        hasx, hasy = haskey(cols, :x), haskey(cols, :y)
        if hasx && hasy && !iscontinuous(cols[:x]) && !iscontinuous(cols[:y])
            throw(ArgumentError("bars need one numeric position; both x and y are categories"))
        end
        o = orientation_of(cols)
        if !(hasx && hasy)
            explicit isa Summary && throw(ArgumentError("`stat = :$(explicit.f)` needs a value to summarise: map both x and y"))
            note!(ctx, "layer $i statistic", "count", "mark-stat", "bars with one position count rows")
            return Count(), o
        end
        return something(explicit, Identity()), o
    elseif mark isa BoxMark
        return BoxStat(), orientation_of(cols)
    elseif mark isa Union{PointMark,LineMark} && explicit isa Union{Count,Summary}
        return explicit, orientation_of(cols)
    elseif explicit isa M4
        mark isa LineMark || throw(ArgumentError("`stat = :m4` reduces lines; points take `bin2d()` or `hexbin()`"))
        get(attrs, :order, :x) === :data && throw(ArgumentError("`stat = :m4` reduces lines drawn in order of x, not `order = :data`"))
    elseif mark isa LineMark && explicit === nothing && get(attrs, :order, :x) !== :data && haskey(cols, :x) &&
           length(cols[:x]) > 4 * m4_columns(ctx) && iscontinuous(cols[:x])
        note!(ctx, "layer $i statistic", "m4", "line-m4", "a line of more points than pixels is reduced to the points that draw it; `stat = :none` keeps them all")
        return M4(0), :vertical
    end
    something(explicit, Identity()), :vertical
end

const REQUIRED = Dict(
    PointMark => (:x, :y), LineMark => (:x, :y), AreaMark => (:x, :y), TextMark => (:x, :y, :label),
    RibbonMark => (:x, :ymin, :ymax), TileMark => (:x, :y), BoxMark => (:x, :y), LinkMark => (:x, :y, :xend, :yend),
)

function check_required(mark, stat, cols)
    need = if stat isa Union{Density,Bin}
        (:x,)
    elseif stat isa Union{Fit,M4,Bin2d,HexBin}
        (:x, :y)
    elseif mark isa ErrorbarMark
        haskey(cols, :ymin) ? (:x, :ymin, :ymax) : (:y, :xmin, :xmax)
    elseif mark isa RuleMark
        haskey(cols, :x) || haskey(cols, :y) ? () : (:x,)
    else
        get(REQUIRED, typeof(mark), ())
    end
    missing_ = [a for a in need if !haskey(cols, a)]
    isempty(missing_) || throw(ArgumentError("`$(markname(mark))` needs " * join(need, ", ") * "; map " * join(missing_, " and ")))
    # bins, densities, fits and reductions compute with numbers (dates are numbers by now)
    if stat isa Union{Density,Bin,Fit,M4,Bin2d,HexBin}
        name = stat isa Bin ? "histogram" : stat isa Fit ? "smooth" : statname(stat)
        for a in need
            allnumbers(cols[a]) ||
                throw(ArgumentError("`$name` computes with numbers, and $a holds categories; count categories with `bar()`, or map a numeric column to $a"))
        end
    end
end

function choose_position(ctx, i, mark::Mark, attrs, cols)
    p = get(attrs, :position, nothing)
    if p !== nothing
        pos = toposition(p)
        pos isa Jitter && !(mark isa PointMark) && throw(ArgumentError("only points can be jittered"))
        pos isa Union{Stack,Fill,Dodge} && !(mark isa Union{BarMark,RectMark,AreaMark}) &&
            throw(ArgumentError("only bars and areas stack, fill or dodge"))
        return pos
    end
    grouped = haskey(cols, :group) || any(a -> haskey(cols, a) && !iscontinuous(cols[a]), (:color, :fill))
    if mark isa Union{BarMark,RectMark} && grouped
        note!(ctx, "layer $i position", "stack", "bar-stack", "groups of bars stack unless dodged")
        return Stack()
    elseif mark isa AreaMark && grouped
        note!(ctx, "layer $i position", "stack", "area-stack", "areas of several groups stack")
        return Stack()
    end
    NoPosition()
end

# ---- orders by value ----
# A scale ordered by value takes its levels' order from the data as they
# are stored, before any statistic: each category's rows, summed or summarised.

facet_order(f::FacetSpec, k::Symbol) = f.order isa NamedTuple ? get(f.order, k === :facet_row ? :rows : :cols, nothing) : f.order

# The order a scale's options ask for: the levels a `byvalue` order worked out, or the option as given.
function order_of(ctx::Context, aes::Symbol, options::AbstractDict)
    order_of(ctx, aes, get(options, :order, nothing))
end
order_of(ctx::Context, aes::Symbol, o) = o isa ByValue || o === :value ? get(get(ctx.cache, :orders, Dict{Symbol,Any}()), aes, nothing) : o

function value_orders!(ctx::Context, lds)
    asked = Pair{Symbol,Any}[aes => s.options[:order] for (aes, s) in ctx.chart.scales if haskey(s.options, :order)]
    f = ctx.chart.facet
    f === nothing || append!(asked, [k => facet_order(f, k) for k in (:facet_row, :facet_col)])
    orders = ctx.cache[:orders] = Dict{Symbol,Any}()
    for (aes, o) in asked
        o === :value && (o = byvalue())
        o isa ByValue || continue
        values = Dict{Any,Vector{Float64}}()
        levels = Any[]
        for ld in lds
            haskey(ld.cols, aes) || continue
            v = if o.column !== nothing
                getcolumn(ld.table, o.column)[ld.rows]
            else
                # the layer's own value: the other position, or one per row for bars that count
                other = aes === :x ? (:y,) : aes === :y ? (:x,) : (:y, :x)
                k = findfirst(a -> haskey(ld.cols, a) && iscontinuous(ld.cols[a]), other)
                k === nothing ? ones(length(ld.rows)) : ld.cols[other[k]]
            end
            for (lvl, x) in zip(ld.cols[aes], v)
                haskey(values, lvl) || push!(levels, lvl)
                ismissing(x) || push!(get!(values, lvl, Float64[]), Float64(x))
            end
        end
        isempty(levels) && continue
        score = Dict(lvl => isempty(values[lvl]) ? -Inf : Float64(o.by(values[lvl])) for lvl in levels)
        orders[aes] = sort(levels; by = lvl -> score[lvl], rev = o.rev, alg = MergeSort)
        note!(ctx, "$(aes).order", o.rev ? "by value, the largest first" : "by value, the smallest first", "order-value",
              "categories with no order of their own read best in the order of their values")
    end
    lds
end

# ---- 3. transform ----
# Nonlinear scale transformations apply here, before any statistic, so that
# statistics are computed in transformed space. What a statistic measures
# afresh (a count, a density) is transformed once computed, in stage 4.

# The transformation of an axis's scale: :identity, :log10, :log2, :log or :sqrt.
function axis_transform(ctx::Context, ax::Symbol)
    spec = get(ctx.chart.scales, ax, nothing)
    spec === nothing ? :identity : get(spec.options, :transform, :identity)
end

# Whether transformation `t` has a place for `v`, and the values it has none for.
transformable(t::Symbol, v) = t === :sqrt ? v >= 0 : v > 0
unshown(t::Symbol) = t === :sqrt ? "below zero" : "zero or below"

function transform!(ctx::Context, lds)
    for ax in (:x, :y)
        t = axis_transform(ctx, ax)
        t === :identity && continue
        shown(v) = transformable(t, v)
        floor_ = unshown(t)
        drop = "drop `transform` from `scale(:$ax; ...)`"
        for ld in lds
            if t !== :sqrt && ld.mark isa Union{BarMark,RectMark,AreaMark} && valueaxis(ld) == ax
                throw(ArgumentError("bars and areas start at zero, which a $t scale cannot show; use points or lines"))
            end
            # Only numbers are transformed: categories have no logarithm, and dates (milliseconds by now) none that reads as a date.
            if haskey(ld.time, ax)
                named = [ld.labels[k] for k in (ax, Symbol(ax, :min), Symbol(ax, :max), Symbol(ax, :end)) if haskey(ld.labels, k)]
                what = isempty(named) ? "the $ax axis" : first(named)
                throw(ArgumentError("a $t scale transforms numbers, and $what holds $(ld.time[ax] === :date ? "dates" : "times"); $drop"))
            end
            for k in (ax, Symbol(ax, :min), Symbol(ax, :max), Symbol(ax, :end))
                haskey(ld.cols, k) || continue
                allnumbers(ld.cols[k]) || throw(ArgumentError("a $t scale transforms numbers, and $(ld.labels[k]) holds categories; $drop"))
                v = Float64.(ld.cols[k])
                all(shown, v) || throw(ArgumentError("$(ld.labels[k]) has values a $t scale cannot show ($floor_)"))
                ld.cols[k] = forward.(t, v)
            end
            # a mark's constant positions, one or several, as in `rule(y = [1, 10])`
            if haskey(ld.attrs, ax)
                c = ld.attrs[ax]
                cs = c isa AbstractVector ? c : (c,)
                all(v -> v isa Real, cs) ||
                    throw(ArgumentError("`$(markname(ld.mark))($ax = $(repr(c)))` is not a number, and a $t scale transforms numbers; $drop"))
                all(shown, cs) ||
                    throw(ArgumentError("`$(markname(ld.mark))($ax = $(repr(c)))` has no place on a $t scale, which cannot show values $floor_"))
                ld.attrs[ax] = c isa AbstractVector ? forward.(t, c) : forward(t, c)
            end
        end
        note!(ctx, "$ax.transform", t, "transform-first", "statistics are computed in transformed space")
    end
    lds
end

# ---- 4. compute ----

narrow(v::AbstractVector) = isempty(v) ? v : identity.(v)

function compute!(ctx::Context, ld::LayerData)
    s = ld.stat
    (s isa Identity || isfixed(ld)) && return ld
    n = length(ld.rows)
    # a reduced line on the web keeps its rows, for the browser to reduce again on zoom
    raw = s isa M4 && ctx.interactive && n <= M4_RAW ?
          LayerData(ld.index, ld.mark, Identity(), ld.position, copy(ld.cols), copy(ld.rows), ld.labels, ld.attrs, ld.orientation,
                    ld.time, ld.rules, ld.table, ld.highlight, ld.extras) : nothing
    s isa M4 && ctx.interactive && raw === nothing &&
        note!(ctx, "layer $(ld.index) zoom", "magnifies the reduced line", "m4-zoom",
              "above $(thousands(M4_RAW, 1)) rows the data stay out of the page; a live session reduces them again for each zoom")
    out = s isa Union{Count,Summary,BoxStat} ? compute_stat(s, ld.cols, n, ctx; cat = cataxis(ld), val = valueaxis(ld)) :
          compute_stat(s, ld.cols, n, ctx)
    raw === nothing || (ld.extras[:m4raw] = (ld = raw, keep = Int.(out[:_row])))
    s isa M4 && (ld.extras[:reduced] = n)                  # readers are told the line is reduced
    ld.rows = ld.rows[Int.(pop!(out, :_row))]
    haskey(out, :_hex) && (ld.attrs[:hexsize] = only(pop!(out, :_hex)))
    ld.cols = Dict{Symbol,AbstractVector}(k => narrow(v) for (k, v) in out)
    s isa Union{Bin2d,HexBin} && (ld.labels[:color] = "count")
    s isa Count && (ld.labels[valueaxis(ld)] = "count")
    s isa Bin && (ld.labels[:y] = "count")
    s isa Density && (ld.labels[:y] = "density")
    # Other statistics compute from positions stage 3 transformed, so their results are in its space already. A
    # count or a density is measured afresh, in units of its own: a transformed axis transforms it now, as it did
    # the data (ggplot2's `map_statistic` does the same), or the axis would label a count of 4 as 16 on a square
    # root and a density of 0.3 as 2 on a log scale.
    k = measured(s, ld)
    t = k === nothing ? :identity : axis_transform(ctx, k)
    if t !== :identity
        v = Float64.(ld.cols[k])
        all(x -> transformable(t, x), v) ||
            throw(ArgumentError("the $(ld.labels[k]) has values a $t scale cannot show ($(unshown(t))); drop `transform` from `scale(:$k; ...)`"))
        ld.cols[k] = forward.(t, v)
    end
    ld
end

# The position a statistic measures afresh, rather than computing it from
# positions: the count of a category or of a bin, a density.
measured(::Stat, ld::LayerData) = nothing
measured(::Count, ld::LayerData) = valueaxis(ld)
measured(::Union{Bin,Density}, ld::LayerData) = :y

# ---- 5. arrange ----

# The aesthetic whose levels make the series: what stacks and dodges, what
# the legend toggles and hover highlights. Colour, else fill, else shape,
# else line type; only categories make series.
function series_aes(lds)
    for a in DISCRETE_GROUPING
        any(ld -> haskey(ld.cols, a) && !iscontinuous(ld.cols[a]), lds) && return a
    end
    :none
end

# The order of the series' levels, which stacks follow from the bottom up.
function color_levels(ctx::Context, lds, aes::Symbol = series_aes(lds))
    aes === :none && return Any[]
    with = [ld for ld in lds if haskey(ld.cols, aes)]
    isempty(with) && return Any[]
    spec = get(ctx.chart.scales, aes, ScaleSpec(aes, Dict{Symbol,Any}()))
    ordered_levels(reduce(vcat, [ld.cols[aes] for ld in with]), order_of(ctx, aes, spec.options))
end

facetkey(ld::LayerData, i) = (haskey(ld.cols, :facet_row) ? ld.cols[:facet_row][i] : nothing,
                              haskey(ld.cols, :facet_col) ? ld.cols[:facet_col][i] : nothing)

function arrange!(ctx::Context, ld::LayerData, levels, aes::Symbol)
    isfixed(ld) && return ld
    m = ld.mark
    if m isa Union{BarMark,RectMark,AreaMark}
        cat = m isa RectMark ? :xmin : m isa AreaMark ? :x : cataxis(ld)
        stack_values!(ld, cat, m isa AreaMark ? :y : valueaxis(ld), ld.position, levels, aes)
    elseif ld.position isa Jitter
        ax = !iscontinuous(ld.cols[:x]) ? :x : !iscontinuous(ld.cols[:y]) ? :y : nothing
        ax === nothing && throw(ArgumentError("jitter spreads points across a categorical axis, and both axes are numbers"))
        # A fixed pseudo-random offset per source row, so the picture is reproducible.
        ld.cols[:jitter] = [(((r * 2654435761) % 4294967296) / 4294967296 - 0.5) * ld.position.width for r in ld.rows]
        ld.attrs[:jitter_axis] = ax
    end
    ld
end

function stack_values!(ld::LayerData, cat::Symbol, val::Symbol, pos::Position, levels, aes::Symbol)
    v = Float64.(ld.cols[val])
    if !(pos isa Union{Stack,Fill})
        # an area runs from zero to its values, so its edge follows them below zero too; a bar's ends are kept in order
        ld.cols[:lo], ld.cols[:hi] = ld.mark isa AreaMark ? (zero(v), v) : (min.(v, 0.0), max.(v, 0.0))
        return
    end
    cats = ld.cols[cat]
    # rows in the order of their series' levels, each level's rank looked up once in a table
    table = level_table(levels)
    ranks = haskey(ld.cols, aes) ? Int[get(table, l, 0) for l in ld.cols[aes]] : zeros(Int, length(v))
    order = sortperm(ranks; alg = MergeSort)
    up, down = Dict{Any,Float64}(), Dict{Any,Float64}()
    lo, hi = similar(v), similar(v)
    for i in order
        key = (facetkey(ld, i), cats[i])
        if v[i] >= 0
            base = get(up, key, 0.0)
            lo[i], hi[i] = base, base + v[i]
            up[key] = hi[i]
        else
            base = get(down, key, 0.0)
            lo[i], hi[i] = base + v[i], base
            down[key] = lo[i]
        end
    end
    if pos isa Fill
        for i in eachindex(v)
            key = (facetkey(ld, i), cats[i])
            total = get(up, key, 0.0) - get(down, key, 0.0)
            total > 0 && (lo[i] /= total; hi[i] /= total)
        end
    end
    ld.cols[:lo], ld.cols[:hi] = lo, hi
end

# Highlighting that picks whole series recolours the series' scale; one that
# picks rows within series mutes rows instead. The levels that stand out, or
# nothing when highlighting is off or picks rows.
function highlighted_levels(ctx::Context, lds, aes::Symbol, levels)
    ctx.chart.highlight === nothing && return nothing
    picked = Any[]
    any_rows = false
    for ld in lds
        isempty(ld.highlight) && continue
        any_rows |= any(i -> ld.highlight[ld.rows[i]], eachindex(ld.rows))
        (aes === :none || !haskey(ld.cols, aes)) && continue
        state = Dict{Any,Bool}()
        for i in eachindex(ld.rows)
            lvl, m = ld.cols[aes][i], ld.highlight[ld.rows[i]]
            get(state, lvl, m) == m || return (note!(ctx, "highlight", "rows", "highlight",
                                                     "the condition picks rows within series, so those rows stand out"); nothing)
            state[lvl] = m
        end
        for (lvl, m) in state
            m && !any(isequal(lvl), picked) && push!(picked, lvl)
        end
    end
    any_rows || @warn "highlight($(repr(ctx.chart.highlight.condition))) matches no rows, so everything is muted"
    aes === :none && return nothing
    [l for l in levels if any(isequal(l), picked)]
end

# ---- 6. train ----

struct Facets
    rows::Vector{Any}                # [nothing] when there are no row facets
    cols::Vector{Any}
    wrap::Bool
    ncol::Int
end
nfacets(f::Facets) = f.wrap ? length(f.cols) : length(f.rows) * length(f.cols)

struct Scales
    x::Scale
    y::Scale
    color::Union{Nothing,ColorScale,ContinuousColorScale}
    facets::Facets
    fill::Union{Nothing,ColorScale,ContinuousColorScale}
    size::Union{Nothing,SizeScale}
    opacity::Union{Nothing,OpacityScale}
    shape::Union{Nothing,ShapeScale}
    linetype::Union{Nothing,LinetypeScale}
    series::Symbol                   # the aesthetic whose levels are the series, or :none
end

# The scale whose levels are the series (a colour, shape or line-type scale).
series_scale(sc::Scales) = sc.series === :none ? nothing : getfield(sc, sc.series)

# The axis a mark's lengths are measured on: areas and bins along y.
measureaxis(ld::LayerData) = ld.mark isa Union{RectMark,AreaMark} ? :y : valueaxis(ld)

function axis_values(ld::LayerData, ax::Symbol)
    vals = Any[]
    m = ld.mark
    if m isa Union{BarMark,RectMark,AreaMark} && !isfixed(ld) && measureaxis(ld) == ax
        append!(vals, ld.cols[:lo], ld.cols[:hi])
    elseif m isa HexMark && !isfixed(ld)
        sx, sy = ld.attrs[:hexsize]
        r = ax == :x ? sx * sqrt(3) / 2 : sy
        append!(vals, Float64.(ld.cols[ax]) .- r, Float64.(ld.cols[ax]) .+ r)
    elseif m isa BoxMark && !isfixed(ld) && valueaxis(ld) == ax
        append!(vals, ld.cols[:lower], ld.cols[:upper])
        foreach(o -> append!(vals, o), ld.cols[:outliers])
    elseif m isa LinkMark && !isfixed(ld) && Float64(get(ld.attrs, :curve, 0.0)) != 0 &&
           all(k -> haskey(ld.cols, k) && nonmissingtype(eltype(ld.cols[k])) <: Real, (:x, :y, :xend, :yend))
        # a curved link reaches beyond its ends: its middle stands `curve` of its length to the left,
        # exactly so in data units when the axes' units are equal
        append!(vals, ld.cols[ax], ld.cols[Symbol(ax, :end)])
        c = Float64(ld.attrs[:curve])
        x0, y0, x1, y1 = ld.cols[:x], ld.cols[:y], ld.cols[:xend], ld.cols[:yend]
        append!(vals, [ax == :x ? (x0[i] + x1[i]) / 2 - c * (y1[i] - y0[i]) : (y0[i] + y1[i]) / 2 + c * (x1[i] - x0[i]) for i in eachindex(x0)])
    else
        for k in (ax, Symbol(ax, :min), Symbol(ax, :max), Symbol(ax, :end))
            haskey(ld.cols, k) && append!(vals, ld.cols[k])
        end
    end
    haskey(ld.attrs, ax) && append!(vals, ld.attrs[ax] isa AbstractVector ? ld.attrs[ax] : [ld.attrs[ax]])
    vals
end

function axis_label(lds, ax)
    for ld in lds, k in (ax, Symbol(ax, :min), Symbol(ax, :max), Symbol(ax, :end))
        haskey(ld.labels, k) && return ld.labels[k]
    end
    string(ax)
end

# Half the smallest gap between distinct values: the room a bar or tile on a
# continuous axis has on each side. A lone value has the room of one `unit` of
# its axis: 1 for numbers, a day for dates, a second for times (all of them in
# milliseconds), as ggplot2's `resolution` gives it.
function halfstep(vals, unit::Float64 = 1.0)
    u = sort!(unique(Float64.(vals)))
    length(u) < 2 ? unit / 2 : minimum(diff(u)) / 2
end
axis_unit(time::Symbol) = time === :date ? DAY : time === :datetime ? SECOND : 1.0

# Numbers a scale can compute with. A scale divides by its span and steps out
# from its ends (padding, ticks, a colour's ramp), so ends or a span near the
# largest float would overflow to infinity and be drawn nowhere; they are
# refused with advice instead.
function check_span(what, lo::Float64, hi::Float64)
    isfinite(4 * (hi - lo)) && isfinite(4 * max(abs(lo), abs(hi))) ||
        throw(ArgumentError("$what runs from $lo to $hi, too wide a range to compute with: divide the values by a power of ten, and say so in its title"))
    nothing
end

# Whether a layer's marks take a band along `ax`, which a continuous axis must
# then make room for at both ends and `bandpx` measures: bars and boxes along
# their categories, tiles along both axes.
takes_band(ld::LayerData, ax::Symbol) = !isfixed(ld) && (ld.mark isa TileMark || (ld.mark isa Union{BarMark,BoxMark} && cataxis(ld) == ax))

function train_position(ctx::Context, lds, ax::Symbol)
    spec = get(ctx.chart.scales, ax, ScaleSpec(ax, Dict{Symbol,Any}()))
    o = spec.options
    vals = [v for v in (axis_values(ld, ax) for ld in lds) if !isempty(v)]
    isempty(vals) && throw(ArgumentError("nothing is mapped to $ax"))
    kinds = unique(iscontinuous.(vals))
    length(kinds) > 1 && throw(ArgumentError("layers disagree on whether $ax is a number or a category"))
    label = string(get(o, :label, axis_label(lds, ax)))
    if !only(kinds)
        levels = ordered_levels(reduce(vcat, vals), order_of(ctx, ax, o))
        note!(ctx, "$ax.scale", "categorical, $(length(levels)) levels", "scale-by-type", "the column holds categories")
        return CategoricalScale(ax, levels, label)
    end
    kinds_t = unique(ld.time[ax] for ld in lds if haskey(ld.time, ax))
    length(kinds_t) > 1 && throw(ArgumentError("the $ax axis mixes dates and times"))
    time = isempty(kinds_t) ? :none : only(kinds_t)
    allv = Float64.(reduce(vcat, vals))
    lo, hi = extrema(allv)
    # rows with such values were left out in resolve, so one here is a constant position or comes from a statistic
    all(isfinite, allv) || throw(ArgumentError("the $ax axis is given a value that is not a finite number ($(join(unique(filter(!isfinite, allv)), ", "))): " *
                                               "an axis needs finite positions, so check the constants of `rule` and the layers' statistics"))
    check_span("the $ax axis", lo, hi)
    # What the data hold, apart from the grids statistics make (a fitted line's x, a density's):
    # the data decide whether the axis counts years or whole numbers.
    own = [ld for ld in lds if !(ld.stat isa Union{Fit,Density}) && !isempty(axis_values(ld, ax))]
    isempty(own) && (own = lds)
    datav = Float64.(reduce(vcat, [v for v in (axis_values(ld, ax) for ld in own) if !isempty(v)]))
    valued = any(ld -> ld.mark isa Union{BarMark,RectMark,AreaMark} && !isfixed(ld) && measureaxis(ld) == ax, lds)
    zero = get(o, :zero, false) || valued
    valued && note!(ctx, "$ax.domain", "includes zero", "bar-zero", "bars and areas are read by length, so they start at zero")
    banded = [ld for ld in lds if takes_band(ld, ax)]
    pad = isempty(banded) ? 0.0 : minimum(halfstep(ld.cols[ax], axis_unit(time)) for ld in banded)
    transform = get(o, :transform, :identity)
    fmt = get(o, :format, nothing)
    if fmt isa AbstractString
        time === :none && throw(ArgumentError("a format pattern such as $(repr(fmt)) is for dates; numbers take `number(...)`, as in `number(suffix = \"%\")`"))
        fmt = DatePattern(fmt)
    elseif fmt !== nothing && time !== :none && !(fmt isa Function)
        throw(ArgumentError("dates take a pattern as their format, such as \"u yyyy\" for \"Mar 2024\""))
    end
    if fmt === nothing
        big = maximum(abs, (inverse(transform, lo), inverse(transform, hi)))
        fmt = if time !== :none
            :time
        elseif transform === :identity && looks_like_years(datav)
            note!(ctx, "$ax.format", "plain", "format-year", "whole numbers from 1000 to 2999 read as years: no separators")
            plain
        elseif any(ld -> ld.position isa Fill && valueaxis(ld) == ax, lds)
            note!(ctx, "$ax.format", "percent", "fill-percent", "bars stacked to 100% show shares")
            percent
        elseif big >= 1e6
            note!(ctx, "$ax.format", "shortscale", "format-short", "values reach the millions: \"1.5m\" reads faster than \"1,500,000\"")
            shortscale
        else
            thousands
        end
    end
    time !== :none && note!(ctx, "$ax.scale", time, "scale-by-type", "the column holds $(time === :date ? "dates" : "times")")
    # years and counts: a tick at 2012.5 or 0.5 would name a value the data cannot take
    integer = time === :none && transform === :identity && all(isinteger, datav) &&
              (looks_like_years(datav) || all(ld -> !haskey(ld.cols, ax) || nonmissingtype(eltype(ld.cols[ax])) <: Integer, own))
    ContinuousScale(ax, lo, hi, zero, (lo, hi), TickSet(Float64[], 1.0, 0.0), String[], fmt, label, transform, time, pad, integer)
end

function train_color(ctx::Context, lds, levels, aes::Symbol = :color)
    withcolor = filter(ld -> haskey(ld.cols, aes), lds)
    isempty(withcolor) && return nothing
    spec = get(ctx.chart.scales, aes, ScaleSpec(aes, Dict{Symbol,Any}()))
    pal = get(spec.options, :palette, nothing)
    label = string(get(spec.options, :label, withcolor[1].labels[aes]))
    vals = reduce(vcat, [ld.cols[aes] for ld in withcolor])
    numeric = iscontinuous(vals)
    few_whole = numeric && all(isinteger, vals) && length(unique(vals)) <= 8
    if numeric && (pal in (:sequential, :diverging) || any(ld -> ld.mark isa Union{TileMark,CellMark,HexMark}, withcolor) || !few_whole)
        lo, hi = extrema(Float64.(vals))
        check_span("$aes ($label)", lo, hi)
        diverging = pal === :diverging || (pal === nothing && lo < 0 < hi)
        stops = diverging ? token(ctx.theme, :diverging) : pal isa AbstractVector ? pal : token(ctx.theme, :sequential)
        note!(ctx, aes, diverging ? "diverging at zero" : "sequential", "color-continuous",
              diverging ? (pal === :diverging ? "as set" : "values fall on both sides of zero") : "numbers in one direction: lighter is more")
        return ContinuousColorScale(lo, hi, hexcolor.(stops), diverging ? 0.0 : nothing, label, get(spec.options, :format, thousands))
    end
    levels = ordered_levels(vals, order_of(ctx, aes, spec.options))
    colors = pal isa AbstractVector ? hexcolor.(pal) : palette(ctx.theme)
    if ctx.highlighted !== nothing && aes === series_aes(lds)
        # the series that stand out take the palette in order; the rest are muted
        muted, k = setting(ctx.theme, "highlight.color"), 0
        cs = [any(isequal(l), ctx.highlighted) ? colors[mod1(k += 1, length(colors))] : muted for l in levels]
        note!(ctx, aes, "$(k) highlighted, the rest muted", "highlight",
              "the series that stand out take the palette's first colours; the rest step back in grey")
        return ColorScale(levels, cs, label)
    end
    if length(levels) > length(colors)
        note!(ctx, aes, "$(length(levels)) levels, $(length(colors)) colours", "too-many-colours", "colours repeat; facets or highlighting would read better")
    else
        note!(ctx, aes, pal === nothing ? "theme palette" : "custom palette", "palette-theme",
              "$(length(levels)) levels, within the $(length(colors)) colours of the palette")
    end
    ColorScale(levels, [colors[mod1(i, length(colors))] for i in eachindex(levels)], label)
end

# Fill: its own scale, unless it maps the same column as colour, which it then shares.
function train_fill(ctx::Context, lds, color)
    with = filter(ld -> haskey(ld.cols, :fill), lds)
    isempty(with) && return nothing
    same = color !== nothing && all(ld -> haskey(ld.cols, :color) && get(ld.labels, :color, "") == ld.labels[:fill], with)
    same && !haskey(ctx.chart.scales, :fill) ? color : train_color(ctx, lds, Any[], :fill)
end

function scale_values(ctx::Context, lds, aes::Symbol)
    with = filter(ld -> haskey(ld.cols, aes), lds)
    isempty(with) && return nothing
    spec = get(ctx.chart.scales, aes, ScaleSpec(aes, Dict{Symbol,Any}()))
    reduce(vcat, [ld.cols[aes] for ld in with]), spec.options, string(get(spec.options, :label, with[1].labels[aes]))
end

function train_size(ctx::Context, lds)
    v = scale_values(ctx, lds, :size)
    v === nothing && return nothing
    vals, o, label = v
    range = haskey(o, :range) ? (topt(o[:range][1]), topt(o[:range][2])) : nothing
    if iscontinuous(vals)
        lo, hi = extrema(Float64.(vals))
        check_span("size ($label)", lo, hi)
        area = lo >= 0
        note!(ctx, "size", area ? "area proportional to value" : "from smallest to largest", "size-area",
              area ? "a point twice the value has twice the area, so sizes compare honestly" :
                     "values below zero cannot be areas, so sizes run from the smallest value to the largest")
        return SizeScale(lo, hi, Any[], label, get(o, :format, thousands), area, range)
    end
    levels = ordered_levels(vals, order_of(ctx, :size, o))
    note!(ctx, "size", "$(length(levels)) steps", "size-ordered", "categories get sizes in their order; size suggests an order, so use it for ordered ones")
    SizeScale(0.0, 0.0, levels, label, nothing, false, range)
end

function train_opacity(ctx::Context, lds)
    v = scale_values(ctx, lds, :opacity)
    v === nothing && return nothing
    vals, o, label = v
    range = haskey(o, :range) ? (Float64(o[:range][1]), Float64(o[:range][2])) : setting(ctx.theme, "opacity.range")
    iscontinuous(vals) || return OpacityScale(0.0, 0.0, ordered_levels(vals, order_of(ctx, :opacity, o)), label, nothing, range)
    lo, hi = extrema(Float64.(vals))
    check_span("opacity ($label)", lo, hi)
    OpacityScale(lo, hi, Any[], label, get(o, :format, thousands), range)
end

function train_shape(ctx::Context, lds)
    v = scale_values(ctx, lds, :shape)
    v === nothing && return nothing
    vals, o, label = v
    levels = ordered_levels(vals, order_of(ctx, :shape, o))
    shapes = Symbol[s for s in get(o, :palette, setting(ctx.theme, "shape.palette"))]
    for s in shapes
        s in SHAPES || throw(ArgumentError("unknown shape :$s; the shapes are " * join(SHAPES, ", ")))
    end
    length(levels) > length(shapes) &&
        throw(ArgumentError("$(length(levels)) levels of $label, but only $(length(shapes)) shapes: shapes beyond six are hard to tell apart, so use colour or facets"))
    note!(ctx, "shape", "$(length(levels)) shapes", "shape-palette", "shapes repeat the encoding of a category, so it survives greyscale")
    ShapeScale(levels, shapes[1:length(levels)], label)
end

function train_linetype(ctx::Context, lds)
    v = scale_values(ctx, lds, :linetype)
    v === nothing && return nothing
    vals, o, label = v
    levels = ordered_levels(vals, order_of(ctx, :linetype, o))
    dashes = Union{Nothing,String}[dash_value(d) for d in get(o, :palette, setting(ctx.theme, "linetype.palette"))]
    length(levels) > length(dashes) &&
        throw(ArgumentError("$(length(levels)) levels of $label, but only $(length(dashes)) line types: use colour or facets"))
    LinetypeScale(levels, dashes[1:length(levels)], label)
end

function train_facets(ctx::Context, lds)
    f = ctx.chart.facet
    f === nothing && return Facets(Any[nothing], Any[nothing], false, 1)
    level(k) = begin
        vals = [ld.cols[k] for ld in lds if haskey(ld.cols, k)]
        isempty(vals) ? Any[nothing] : ordered_levels(reduce(vcat, vals), order_of(ctx, k, facet_order(f, k)))
    end
    rows, cols = level(:facet_row), level(:facet_col)
    if f.wrap !== nothing
        n = length(cols)
        ncol = something(f.ncol, n <= 3 ? n : ceil(Int, sqrt(n)))
        note!(ctx, "facets", "$n panels in $ncol columns", "facet-wrap", "panels share their scales, so they can be compared")
        return Facets(Any[nothing], cols, true, ncol)
    end
    note!(ctx, "facets", "$(length(rows)) × $(length(cols)) panels", "facet-grid", "panels share their scales, so they can be compared")
    Facets(rows, cols, false, length(cols))
end

function train(ctx::Context, lds, levels)
    color = train_color(ctx, lds, levels)
    Scales(train_position(ctx, lds, :x), train_position(ctx, lds, :y), color, train_facets(ctx, lds),
           train_fill(ctx, lds, color), train_size(ctx, lds), train_opacity(ctx, lds), train_shape(ctx, lds), train_linetype(ctx, lds),
           series_aes(lds))
end

# ---- the pipeline ----

"""
    build(c::Chart; interactive = false) -> Scene

Compile a chart to its scene: resolved geometry with data ids, measured text,
guides and the rules behind every default. Every renderer starts from it.
With `interactive`, the scene also holds the interaction subtree that the web
runtime needs.
"""
build(c::Chart; interactive::Bool = false) = first(compile(c; interactive))

# The whole pipeline, keeping what `lint` and composition read besides the
# scene: the context, the resolved layers and the trained scales. `align`
# sets least insets for the panels, so composed charts line up.
function compile(c::Chart; interactive::Bool = false, align = (0.0, 0.0, 0.0, 0.0))
    ctx, lds, scales = trained(c; interactive, align)    # 1–6
    scene = layout(ctx, lds, scales)                     # 7–10
    scene, ctx, lds, scales
end

# Stages 1 to 6: a chart's layers and trained scales, which do not depend on
# where its panels end up. `ctx.cache[:trained]` counts the notes made so far:
# every layout of these layers starts from them.
function trained(c::Chart; interactive::Bool = false, align = (0.0, 0.0, 0.0, 0.0))
    ctx = Context(c, effective(c.theme, c.width.pt), RuleNote[]; interactive, align)
    if setting(ctx.theme, "medium") === :web && !haskey(c.theme.tokens, :base) && !haskey(SESSION_THEME[].tokens, :base)
        note!(ctx, "base size", "13 px", "web-text", "the web's default where print has 8.5 pt; relative sizes stay at 12 px or more, the floor for a screen")
    end
    layers = normalise(ctx)                              # 1
    lds = resolve(ctx, layers)                           # 2
    value_orders!(ctx, lds)
    transform!(ctx, lds)                                 # 3
    foreach(ld -> compute!(ctx, ld), lds)                # 4
    aes = series_aes(lds)
    levels = color_levels(ctx, lds, aes)
    foreach(ld -> arrange!(ctx, ld, levels, aes), lds)   # 5
    ctx.highlighted = highlighted_levels(ctx, lds, aes, levels)
    scales = train(ctx, lds, levels)                     # 6
    ctx.cache[:trained] = length(ctx.rules)
    ctx, lds, scales
end

# Whether the layers and scales `trained` made for one form of a chart
# (`staged`) serve another form `c` of it: one that differs only in what the
# layout reads, as the forms a composite makes do (a height, scale limits, the
# legend's place, insets). A width decides the theme and M4's pixel columns,
# and a height the cells of bin2d and hexbin, so those are trained again.
function serves(staged, c::Chart)
    c0, lds = staged[1].chart, staged[2]
    c.width == c0.width && (c.height == c0.height || !any(ld -> ld.stat isa Union{Bin2d,HexBin}, lds))
end

# Stages 7 to 10 for layers and scales that `trained` made, laid out for `c`,
# the chart they were made for or a form of it they serve (`serves`), so that
# the statistics of a chart run once however often a composite lays it out.
# The context starts afresh from the notes the first six stages made and what
# they computed once (value orders, what stands out). With `measure`, the
# layout stops once the panels are placed (`layout`).
function relayout(staged, c::Chart; align = (0.0, 0.0, 0.0, 0.0), measure::Bool = false)
    ctx0, lds, scales = staged
    ctx = Context(c, effective(c.theme, c.width.pt), ctx0.rules[1:ctx0.cache[:trained]]; interactive = ctx0.interactive, align)
    ctx.highlighted = ctx0.highlighted
    for k in (:trained, :orders, :frames)
        haskey(ctx0.cache, k) && (ctx.cache[k] = ctx0.cache[k])
    end
    scene = layout(ctx, lds, scales; measure)
    scene, ctx, lds, scales
end

"""
    spec(c::Chart) -> Layers

The specification behind a chart, with the quick form's choices filled in.
"""
function spec(c::Chart)
    ctx = Context(c, effective(c.theme, c.width.pt), RuleNote[])
    Layers(map(c.layers.layers) do l
        l.mark isa AutoMark || return l
        ld = only(resolve(ctx, [unblend(l)]))
        Layer(l.data, l.mapping, ld.mark, l.attributes)
    end)
end

"""
    explain(c::Chart)

The rules behind a chart's defaults: for each decision, the property, the
value, the rule and why. Returns the notes as a vector of `RuleNote`.
"""
explain(c::Chart) = print_notes(build(c; interactive = true).rules)

function print_notes(notes)
    w1 = maximum(length(n.property) for n in notes; init = 8) + 2
    w2 = min(28, maximum(length(n.value) for n in notes; init = 5) + 2)
    w3 = maximum(length(n.rule) for n in notes; init = 4) + 2
    println(rpad("property", w1), rpad("value", w2), rpad("rule", w3), "because")
    for n in notes
        println(rpad(n.property, w1), rpad(first(n.value, w2 - 2), w2), rpad(n.rule, w3), n.because)
    end
    notes
end
