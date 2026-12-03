# The Charts.jl gallery: every example chart as interactive HTML on one page,
# each beside the code that made it. The code shown is the code that runs: each
# snippet is evaluated to build its chart. Run from the package folder:
#
#   julia --project=. examples/gallery_page.jl [output folder]
#
# It writes gallery.html, a complete page to open in a browser, and
# gallery-body.html, the same page without the document wrapper.

include("gallery_charts.jl")        # the data, `sections` and `entries`

out = isempty(ARGS) ? mkpath(joinpath(dirname(@__DIR__), "scratch", "gallery")) : mkpath(ARGS[1])

# ---- the page ----

esc(s) = replace(s, '&' => "&amp;", '<' => "&lt;", '>' => "&gt;", '"' => "&quot;")

# Julia, lightly highlighted: strings, symbols, numbers with units, comments.
function syntax_highlight(code)
    rx = r"(#[^\n]*)|(\"(?:[^\"\\]|\\.)*\")|((?<![\w:]):[A-Za-z_]\w*)|(\b\d+(?:\.\d+)?(?:mm|pt|px)?\b)|(\b(?:true|false|nothing)\b)"
    io = IOBuffer()
    last = 1
    for m in eachmatch(rx, code)
        print(io, esc(code[last:prevind(code, m.offset)]))
        cls = m.captures[1] !== nothing ? "c" : m.captures[2] !== nothing ? "s" : m.captures[3] !== nothing ? "y" : "n"
        print(io, "<span class=\"", cls, "\">", esc(m.match), "</span>")
        last = m.offset + ncodeunits(m.match)
    end
    print(io, esc(code[last:end]))
    String(take!(io))
end

const STYLE = """
:root {
  --ground: #eef1f4; --surface: #ffffff; --sheet: #ffffff; --ink: #1b232b; --ink2: #525d68;
  --rule: #d8dee5; --accent: #1f63a8; --tag: #e9eff6; --code: #f6f8fa;
  --sym: #1f63a8; --str: #5b6b16; --num: #8a4b14; --com: #6b7682;
  --sans: 'IBM Plex Sans', system-ui, -apple-system, 'Segoe UI', sans-serif;
  --cond: 'IBM Plex Sans Condensed', 'IBM Plex Sans', system-ui, sans-serif;
  --mono: 'IBM Plex Mono', ui-monospace, 'SF Mono', Menlo, monospace;
}
@media (prefers-color-scheme: dark) {
  :root:not([data-theme="light"]) {
    color-scheme: dark;
    --ground: #0d1217; --surface: #151c23; --ink: #e6eaee; --ink2: #a3aeb9;
    --rule: #26313b; --accent: #7fb2e9; --tag: #1c2732; --code: #10161c;
    --sym: #7fb2e9; --str: #b5c97a; --num: #e3a76a; --com: #8995a1;
  }
}
:root[data-theme="dark"] {
  color-scheme: dark;
  --ground: #0d1217; --surface: #151c23; --ink: #e6eaee; --ink2: #a3aeb9;
  --rule: #26313b; --accent: #7fb2e9; --tag: #1c2732; --code: #10161c;
  --sym: #7fb2e9; --str: #b5c97a; --num: #e3a76a; --com: #8995a1;
}
* { box-sizing: border-box; }
body { margin: 0; background: var(--ground); color: var(--ink); font: 15px/1.55 var(--sans); padding-inline: 16px; }
.wrap { max-width: 1080px; margin: 0 auto; padding-block: 48px 72px; display: grid; gap: 56px; }
header.intro { display: grid; gap: 18px; max-width: 760px; }
.kicker { font: 500 12px/1 var(--mono); letter-spacing: .06em; text-transform: uppercase; color: var(--ink2); margin: 0; }
h1 { font: 600 clamp(36px, 6vw, 56px)/1.02 var(--cond); letter-spacing: -.01em; margin: 0; text-wrap: balance; }
.lead { font-size: 17px; line-height: 1.55; color: var(--ink); margin: 0; max-width: 64ch; }
.hero-code { background: var(--surface); border: 1px solid var(--rule); border-radius: 6px; padding: 16px 18px; margin: 0;
  font: 13px/1.6 var(--mono); overflow-x: auto; color: var(--ink); }
.howto { display: grid; grid-template-columns: repeat(auto-fit, minmax(190px, 1fr)); gap: 10px 24px; margin: 0; padding: 0; list-style: none; }
.howto li { display: grid; gap: 2px; font-size: 14px; color: var(--ink2); }
.howto b { font-weight: 600; color: var(--ink); }
kbd { font: 500 12px/1 var(--mono); padding: 2px 5px; border: 1px solid var(--rule); border-bottom-width: 2px; border-radius: 4px; background: var(--surface); color: var(--ink); }
nav.toc { display: flex; flex-wrap: wrap; gap: 8px; position: sticky; top: env(safe-area-inset-top, 0px); z-index: 5;
  padding-block: 10px; background: var(--ground); margin-block: -10px; }
nav.toc a { font: 500 13px/1 var(--sans); color: var(--ink); text-decoration: none; padding: 8px 12px; border: 1px solid var(--rule);
  border-radius: 999px; background: var(--surface); }
nav.toc a:hover { border-color: var(--accent); color: var(--accent); }
nav.toc a span { color: var(--ink2); font-variant-numeric: tabular-nums; margin-left: 4px; }
section.group { display: grid; gap: 28px; scroll-margin-top: 64px; }
section.group > h2 { font: 600 26px/1.1 var(--cond); margin: 0; display: flex; align-items: baseline; gap: 12px; }
section.group > h2 small { font: 400 13px/1 var(--mono); color: var(--ink2); }
article.card { background: var(--surface); border: 1px solid var(--rule); border-radius: 8px; overflow: hidden; display: grid; }
.card-head { display: flex; flex-wrap: wrap; align-items: baseline; justify-content: space-between; gap: 6px 16px; padding: 14px 20px 12px; }
.card-head h3 { font: 600 16px/1.3 var(--sans); margin: 0; }
.tags { display: flex; flex-wrap: wrap; gap: 6px; }
.tags code { font: 12px/1 var(--mono); padding: 5px 7px; border-radius: 4px; background: var(--tag); color: var(--ink); }
.sheet { background: var(--sheet); padding: 20px 20px 16px; border-block: 1px solid var(--rule); }
.try { display: grid; grid-template-columns: auto 1fr; gap: 12px; align-items: baseline; padding: 14px 20px 4px; margin: 0; color: var(--ink2); font-size: 14px; }
.try b { font: 500 11px/1 var(--mono); letter-spacing: .08em; text-transform: uppercase; color: var(--accent); }
details { padding: 6px 20px 16px; }
summary { cursor: pointer; font: 500 13px/1.4 var(--sans); color: var(--ink); width: max-content; padding: 4px 0; }
summary:focus-visible, nav.toc a:focus-visible { outline: 2px solid var(--accent); outline-offset: 2px; border-radius: 4px; }
pre.code { margin: 10px 0 0; padding: 14px 16px; background: var(--code); border: 1px solid var(--rule); border-radius: 6px;
  font: 12.5px/1.6 var(--mono); overflow-x: auto; color: var(--ink); }
pre .s { color: var(--str); } pre .y { color: var(--sym); } pre .n { color: var(--num); } pre .c { color: var(--com); font-style: italic; }
footer { color: var(--ink2); font-size: 13px; border-top: 1px solid var(--rule); padding-top: 18px; display: grid; gap: 6px; max-width: 72ch; }
footer code, .lead code { font: 0.9em var(--mono); }
@media (max-width: 560px) {
  .wrap { padding-block: 28px 48px; gap: 40px; }
  .card-head, .try, details { padding-inline: 12px; }
  .sheet { padding: 12px 10px 10px; }
}
"""

counts = Dict(k => count(e -> e[1] == k, entries) for (k, _) in sections)
io = IOBuffer()
print(io, """<title>Charts.jl Gallery</title>
<link rel="preconnect" href="https://fonts.googleapis.com"><link rel="preconnect" href="https://fonts.gstatic.com" crossorigin>
<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=IBM+Plex+Mono:wght@400;500&family=IBM+Plex+Sans+Condensed:wght@600&display=swap">
<style>$STYLE</style>
<div class="wrap">
<header class="intro">
<p class="kicker">Charts.jl · milestone 4 of 7: selections, drilldown and time</p>
<h1>A grammar of graphics for Julia, at home in print and in the browser</h1>
<p class="lead">Each chart below takes a few lines of Julia, shown beside it. Julia lays every chart out at three widths and draws it as SVG; a 22&nbsp;KB script (compressed) adds tooltips, hover, legends, zoom, selections, drilldown, playback and keyboard access. Resize the window and the chart reflows while its text keeps its size. The same chart saves as PDF or PNG for print.</p>
<pre class="hero-code">$(syntax_highlight("""growth = data(macro_) * mapping(:year, :growth, color = :region)
c = chart(growth * line(); title = "The East has grown fastest since 2022")
chart(macro_, :year, :growth; color = :region)   # the same chart, quickly
save("growth.pdf", c); save("growth.html", c)"""))</pre>
<ul class="howto">
<li><b>Hover</b><span>for the nearest value; the other series dim</span></li>
<li><b>Click a legend entry</b><span>to hide it; double-click to isolate it</span></li>
<li><b>Drag across a chart</b><span>to zoom the first two</span></li>
<li><b>Press <kbd>Tab</kbd>, then the arrows</b><span>to explore; <kbd>T</kbd> shows the data</span></li>
<li><b>Click, brush or press play</b><span>in the last section, to select, drill down and animate</span></li>
</ul>
</header>
<nav class="toc" aria-label="Sections">""")
for (k, name) in sections
    print(io, "<a href=\"#", k, "\">", name, "<span>", counts[k], "</span></a>")
end
print(io, "</nav>\n")

for (k, name) in sections
    print(io, "<section class=\"group\" id=\"", k, "\"><h2>", name, "</h2>\n")
    for e in entries
        sec, title, tags, try_, code = e
        sec == k || continue
        c = include_string(Main, code)
        print(io, "<article class=\"card\"><div class=\"card-head\"><h3>", esc(title), "</h3><div class=\"tags\">")
        foreach(t -> print(io, "<code>", esc(t), "</code>"), tags)
        sheet = length(e) > 5 ? " style=\"background:$(e[6])\"" : ""
        print(io, "</div></div><div class=\"sheet\"", sheet, ">", Charts.html(c), "</div>")
        print(io, "<p class=\"try\"><b>Try</b><span>", esc(try_), "</span></p>")
        print(io, "<details><summary>Show the code</summary><pre class=\"code\">", syntax_highlight(code), "</pre></details></article>\n")
    end
    print(io, "</section>\n")
end
print(io, """<footer>
<p style="margin:0">Data are illustrative. Charts are set in IBM Plex Sans, embedded in each chart so it measures and renders the same everywhere. Every chart is a static SVG first: with scripts off it is still complete, and screen readers get a navigable tree, a description of its data and a table.</p>
<p style="margin:0">Made with <code>Charts.html(c)</code>. The page is rebuilt by <code>examples/gallery_page.jl</code>.</p>
</footer>
</div>
""")
body = String(take!(io))
write(joinpath(out, "gallery-body.html"), body)
write(joinpath(out, "gallery.html"), "<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width, initial-scale=1\"></head><body>" * body * "</body></html>")
println("wrote the gallery to ", out, " (", round(sizeof(body) / 2^20; digits = 1), " MB)")
