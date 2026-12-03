# The algebra of frames (Part II of the design), after Wilkinson and Polaris:
# `blend` puts several columns on one axis, `nest` places one variable inside
# another and `cross` sets one against another. They are functions, so Julia's
# operator precedence plays no part: `blend(nest(:a, :b), :c)` says what binds.
#
# A blend is lowered in stage 1: the table is stacked, one copy of its rows
# per blended column, under a generated key that colour maps to. Nests and
# crosses are columns derived from two others, which a facet or a categorical
# axis takes like any column.

"""
    Blend

Several columns on one axis, made with [`blend`](@ref).
"""
struct Blend
    columns::Vector{Any}
end
Base.:(==)(a::Blend, b::Blend) = a.columns == b.columns

"""
    blend(columns...)

Several columns on one axis, so that a wide table draws without reshaping:
one series per column, named by the column's label and coloured by it.

```julia
data(accounts) * mapping(:quarter, blend(:revenue, :costs, :profit)) * line()
data(accounts) * mapping(:quarter, [:revenue, :costs => "Costs"]) * line()   # the same, in short
```

The table is stacked under a generated column, `:series`, which holds the
columns' labels in the order given; `color` maps to it unless the layer maps
colour itself, when the series only group the marks. The values go in a column
`:value`. Rules and annotations can use both: `style(:series => "Costs"; dash = true)`.
"""
function blend(columns...)
    length(columns) >= 2 || throw(ArgumentError("`blend` takes two or more columns to put on one axis"))
    all(c -> c isa Union{Symbol,AbstractString,Pair}, columns) ||
        throw(ArgumentError("`blend` takes columns, as in `blend(:revenue, :costs => \"Costs\")`"))
    Blend(collect(Any, columns))
end

Base.show(io::IO, b::Blend) = print(io, "blend(", join((column_repr(c) for c in b.columns), ", "), ")")
column_repr(b::Blend) = string(b)

"""A table stacked for a blend. It is a column table like any other; the type
only names what it is in a specification."""
struct Blended{T<:NamedTuple}
    columns::T
    key::Symbol
    value::Symbol
end
Tables.istable(::Type{<:Blended}) = true
Tables.columnaccess(::Type{<:Blended}) = true
Tables.columns(b::Blended) = b.columns

# A name no column of the table has.
function fresh_name(names, base::Symbol)
    name = base
    while name in names
        name = Symbol(name, :_)
    end
    name
end

# A positional entry of a mapping as a blend, or nothing: `blend(...)`, or a
# vector of columns in short.
asblend(c::Blend) = c
asblend(c::AbstractVector) = blend(c...)
asblend(c) = nothing

"""
    unblend(l::Layer) -> Layer

A layer whose mapping blends columns, as a layer over the stacked table: the
blend becomes the value column, and the series key maps to colour, or to
`group` when colour is taken.
"""
function unblend(l::Layer)
    which = findall(c -> asblend(c) !== nothing, l.mapping.positional)
    isempty(which) && return l
    length(which) == 1 || throw(ArgumentError("`mapping` blends columns on one axis at a time; x and y both hold a blend here"))
    l.data === nothing && throw(ArgumentError("a blend needs data: multiply the layer by `data(table)`"))
    b = asblend(l.mapping.positional[only(which)])
    cols = Tables.columns(l.data)
    names = collect(Symbol, Tables.columnnames(cols))
    for c in b.columns
        colname(c) in names || throw(ArgumentError("no column $(repr(colname(c))) to blend; the table has " * join(repr.(names), ", ")))
    end
    k = length(b.columns)
    n = isempty(names) ? 0 : length(Tables.getcolumn(cols, first(names)))
    key, value = fresh_name(names, :series), fresh_name(names, :value)
    labels = [something(collabel(c), metadata_label(l.data, colname(c)), string(colname(c))) for c in b.columns]
    stacked = merge(NamedTuple{Tuple(names)}(Tuple(repeat(collect(Tables.getcolumn(cols, nm)), k) for nm in names)),
                    NamedTuple{(key, value)}((repeat(labels; inner = n), reduce(vcat, [collect(Tables.getcolumn(cols, colname(c))) for c in b.columns]))))
    positional = copy(l.mapping.positional)
    positional[only(which)] = value => ""                 # the blended axis has no one name: its title is the subtitle's to give
    named = copy(l.mapping.named)
    push!(named, (any(p -> first(p) === :color, named) ? :group : :color) => key)
    Layer(Blended(stacked, key, value), Mapping(positional, named), l.mark, l.attributes, l.rules)
end

function data_repr(b::Blended)
    n = length(first(b.columns))
    "data($(n)×$(length(b.columns)) table, blended)"
end

"""
    ByValue

An order of categories by a value, made with [`byvalue`](@ref).
"""
struct ByValue
    column::Any                      # the column whose values order the categories, or nothing for the layer's own
    by::Any                          # how a category's values become one: `sum` by default
    rev::Bool                        # the largest first
end

"""
    byvalue(column = nothing; by = sum, rev = true)

An order for a scale's categories: by their values, the largest first, as house
styles ask of categories with no order of their own. A category's value is the
`by` of its rows (their `sum` unless told: `mean`, `maximum`, `last`…), in
`column`, or else in the layer's own value: the other position, or the count
of its rows for bars that count. `rev = false` puts the smallest first.

```julia
c |> scale(:y; order = byvalue())                 # bars in order of their length (`order = :value` in short)
c |> scale(:color; order = byvalue(:growth; by = last))
```
"""
byvalue(column = nothing; by = sum, rev::Bool = true) = ByValue(column, by, rev)
Base.show(io::IO, o::ByValue) = print(io, "byvalue(", o.column === nothing ? "" : repr(o.column), ")")
