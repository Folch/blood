# html

WHATWG HTML character reference decoding, opaque safe-markup wrappers, and context-aware
escapers for HTML text, attributes, JavaScript, CSS, and URLs. Pure Blood (`caps: []`),
no FFI, no C, and no I/O.

```blood
let title = html.decode_entities("Tom &amp; Jerry &notit; &#x20AC; &#128; &#00000065")
let href = html.decode_entities_in("/p?a=1&copy=2&copy1=3&notin;4", .Attribute)
let safe = html.escape_text("<script>alert('x')</script>")
let url = html.escape_url("javascript:alert(1)")
let raw = html.SafeHtml.raw_trusted("<p>trusted</p>")
let _ = (title, href, safe, url, raw.as_str())
```

## Character references

- `decode_entities(s)` decodes HTML character references in `DecodeContext.Data`.
- `decode_entities_in(s, context)` decodes in `DecodeContext.Data` or
  `DecodeContext.Attribute` per WHATWG HTML §13.2.5.72–§13.2.5.80.
- `decode_entities_into(src, context, mut out)` appends decoded bytes into `out`,
  preserving surrounding raw bytes (including ill-formed UTF-8) verbatim.
- `named_entity_into(name, mut dst)` looks up an exact semicolon-terminated WHATWG name
  (without `&` or `;`), writes `1..=6` UTF-8 bytes into `dst`, and returns the byte count
  (`0` if unknown or if `dst` is too small) with zero heap allocations.
- Covers all 2,231 WHATWG `entities.json` entries (2,125 semicolon-terminated names,
  including 93 dual-codepoint entries, plus all 106 semicolon-less names), longest-match
  consumption, decimal and `&#x`/`&#X` hex numeric references (unlimited digits saturating
  at `0x11_0000`, optional `;`), Windows-1252 C1 remapping for `0x80..=0x9F`, and
  `U+FFFD` replacement for `0`, surrogates, and values above `0x10_FFFF`.
- Two entries (`&nGt;` and `&nLt;`) expand from 5 encoded bytes to 6 UTF-8 bytes
  (worst-case output ratio `6/5`); every other entry is `<=` its encoded length.

## Safe wrappers

`SafeHtml`, `SafeCss`, `SafeJs`, `SafeUrl`, and `SafeAttr` each hold a `priv text: str`
field and expose `raw_trusted(move s)`, `as_str(v) -> view str`, and `into_str(move v) -> str`.
They derive `Eq` and `Show`.

## Context escapers

Every `escape_*` helper returns a `str` (except `escape_attr_unquoted_into`); every
`*_into` helper appends into a trailing `mut out: std.bytes.Bytes`.

- `escape_text` / `escape_text_into` and `escape_attr` / `escape_attr_into`: escape
  `&`, `<`, `>`, `"`, `'` to `&amp;`, `&lt;`, `&gt;`, `&quot;`, `&#39;` (matching
  `pkg/http`).
- `escape_attr_unquoted_into`: produces a complete unquoted HTML attribute value (not a
  fragment), escaping HTML specials plus `` ` ``, `=`, `+`, ASCII C0 controls/space, and
  DEL (`NUL` becomes `&#65533;`). An empty string emits `""` so `name=` cannot swallow a
  following attribute name or `>`.
- `escape_js_string` / `escape_js_string_into`: escapes the interior of an existing JS
  `'...'`, `"..."`, or `` `...` `` literal (`\`, `\t`, `\n`, `\r`, quotes, `` ` ``, `$`,
  `{`, `}`, `<`, `>`, `&`, `/`, `=`, `+`, remaining C0/DEL, and `U+2028`/`U+2029`), so
  neither `${...}` nor `{...}` after a literal `$` can start template interpolation.
- `escape_js_value` / `escape_js_value_into`: encodes via `std.json.encode` and escapes
  `<`, `>`, `&`, `U+2028`, and `U+2029` as `\uXXXX`.
- `escape_css_string` / `escape_css_string_into`: escapes the interior of a quoted CSS
  string using 6-hex-digit CSS escapes followed by a single space terminator (`\00003c `)
  per CSS Syntax Level 3 §4.3.7 so neither following hex digits nor whitespace are altered.
- `escape_css_value` / `escape_css_value_into`: strictly allowlists space/comma-separated
  CSS identifiers, numbers/percentages/dimensions, and 3/4/6/8-digit hex colors; emits
  `ZgotmplZ` for anything else.
- `is_safe_url`: allows relative references (no `:` before `/`, `?`, `#`, including `//`)
  and `http`, `https`, or `mailto` after skipping leading ASCII bytes `<= 0x20` without
  stripping embedded controls (matching `pkg/http`).
- `escape_url` / `escape_url_into`: emits `#ZgotmplZ` when `!is_safe_url(s)`, else strips
  leading ASCII bytes `<= 0x20`, preserves valid `%XX` escapes and safe RFC 3986 URL
  bytes, and percent-encodes all other bytes (including `'`, `(`, `)`, `\`, quotes, angle
  brackets, spaces, controls, bare `%`, and non-ASCII bytes). Because `escape_url`
  preserves `&`, `#`, and `;`, wrap it with `escape_attr(escape_url(u))` (or
  `escape_attr_unquoted_into`) before interpolating into HTML markup so entities like
  `&colon;` or `&#58;` cannot decode into a scheme delimiter.

## Runtime templates

`Templates` (multi-file bundle) and `Template` (single standalone template) compile
Jinja-lite markup in two phases: add sources with `Templates.Builder.add`, then call
`seal()` to resolve inheritance, specialize includes, and stamp every `{{ expr }}` with a
static escape plan. Sealed templates are plain immutable data with no locks or linear handles.

```blood
let builder = html.Templates.builder()
builder.add("base.html", """
<!doctype html><title>{% block title %}App{% endblock %}</title>
<body>{% block body %}{% endblock %}</body>
""")?
builder.add("page.html", """
{% extends "base.html" %}
{% block title %}{{ title }}{% endblock %}
{% block body %}<a href="{{ next }}">Go</a>{% endblock %}
""")?
let templates = builder.seal()?

let data = html.Data.builder()
data.set_json("title", "A </title> B")?
data.set_json("next", "javascript:alert(1)")?
let out: html.SafeHtml = templates.render("page.html", data.finish())?
let _ = out.as_str()
```

### Syntax and data

- **Delimiters:** `{{ expr }}`, `{% tag ... %}`, `{# comment #}`, plus whitespace-trimming
  markers (`{{-`, `-}}`, `{%-`, `-%}`, `{#-`, `-#}`).
- **Raw blocks:** `{% raw %}...{% endraw %}` emits literal delimiters verbatim while still
  running through the static HTML context analyzer.
- **Expressions:** identifiers, dotted/bracket lookup (`a.b[0]`, `obj["k"]`), literals
  (`str`, integer, float, `true`, `false`, `null`), `==`, `!=`, `<`, `<=`, `>`, `>=`, `in`,
  `not in`, `and`, `or`, `not`, parentheses, and 5 pure read-only filters: `len`,
  `default(fallback)`, `lower`, `upper`, and `trim`.
- **Control flow:** `{% if %}...{% elif %}...{% else %}...{% endif %}`,
  `{% for x in xs %}...{% else %}...{% endfor %}` (binding `loop.{index,index1,first,last,len}`),
  `{% include "literal" %}` (with optional `with expr`), and
  `{% extends "literal" %}` / `{% block name %}...{% endblock %}`.
- **Data:** `Data` combines `std.json.Value` with `SafeHtml`, `SafeCss`, `SafeJs`, `SafeUrl`,
  and `SafeAttr`, using `Data.Object { entries: Vec<(str, Data)> }` (linear scan, last-wins)
  rather than an unseeded map. Use `Data.builder()`, `Data.encode`, or `render_json`.
- **Budgets:** `RenderOptions` caps `max_output_bytes` (16 MiB), `max_include_depth` (32),
  `max_loop_iterations` (1,000,000 cumulative across nested loops), `max_data_depth` (128),
  and `strict_vars` (`false` by default). On failure `render_into` truncates `out` back to
  its starting length. `TemplateError` never embeds runtime data values.

### Security model

- **Serve rendered HTML as UTF-8:** always send `Content-Type: text/html; charset=utf-8`
  (or an equivalent UTF-8 transport header/BOM) so browsers cannot reinterpret output under
  a stateful legacy encoding such as ISO-2022-JP.
- **No `| safe` filter:** `{{ x | safe }}` is rejected at parse time with
  `TemplateError.UnknownFilter`. Pass trusted markup exclusively through typed `Safe*`
  values (`Data.Builder.set_html`, `set_css`, `set_js`, `set_url`, `set_attr`).
- **Fail-closed context analysis at `seal()`:**
  - HTML text escapes via `escape_text` (`SafeHtml` raw). RCDATA (`<title>`, `<textarea>`)
    always escapes, including `SafeHtml`.
  - Quoted and unquoted plain attributes escape via `escape_attr` /
    `escape_attr_unquoted_into` (adjacent ambiguous unquoted expressions are rejected).
  - URL attributes (`href`, `src`, `action`, `formaction`, `xlink:href`, and related attrs)
    filter schemes at start (`SafeUrl` -> attr-escaped; `javascript:`/`vbscript:`/`data:` ->
    `#ZgotmplZ`), percent-encode path/query/fragment segments, and chain `escape_attr`.
    Filtering is scheme-based (matching Go `html/template`), not same-origin or Trusted
    Types: do not bind untrusted full URLs directly to active resource sinks (`<script src>`,
    `<base href>`, `<object data>`, `<embed src>`, `<link href>`, `<iframe src>`) without a
    fixed path prefix (such as `/static/{{ file }}`), an origin allowlist, or CSP.
  - `ping`/`archive`/`attributionsrc` (resetting URL state per whitespace-separated member), `srcset`/
    `imagesrcset` (requiring whitespace after `,` before a new dynamic candidate; multi-candidate
    list expansion applies only when the expression ends at the closing quote),
    `<meta http-equiv="refresh" content>` (in either attribute order), and `<iframe srcdoc>`
    (requires `SafeHtml`, else `ZgotmplZ`) must be quoted.
  - `<script>` and quoted `on*` event handlers track regex-vs-division JS state, emit
    HTML-safe JSON in expression position (parenthesizing top-level untrusted objects,
    negative numbers, and strings in directive-prologue positions; `SafeJs` raw in JS;
    JSON-stringified inside `application/json` and `application/ld+json`), escape
    JS strings and template literals, rewrite static `<` hazards (`<!--`, `<script`,
    `</script`, and chunk-end prefixes) in JS strings inside `<script>` to `\u003c`, and
    chain `escape_attr` on `on*`. Runtime JS sinks (`eval`, `new Function`, dynamic
    `import()`, `location`, `innerHTML`) are outside template auto-escaping.
  - `<style>` and quoted `style` attributes escape values via `escape_css_value` (`SafeCss`
    raw), strings via `escape_css_string`, and `url(...)`/`@import` via URL filtering +
    CSS escaping, chaining `escape_attr` on `style="..."`. CSS substitution functions
    (`var()`, `env()`, `attr()`, `first-valid()`, `if()`, and custom `--*()`) are rejected
    inside `@import` and tracked URL-bearing CSS functions (`image-set()`,
    `-webkit-image-set()`, `image()`, `cross-fade()`, `-webkit-cross-fade()`, `src()`);
    Structural `{`, `}`, `[`, and `]` tokens inside `@import` or tracked URL-bearing
    CSS functions, and structural `;` tokens inside their nested parentheses, are also
    rejected with `DisallowedContext` (delimiter bytes inside strings, comments,
    escapes, or URL tokens are unaffected). Deferred CSS URL interpretation outside
    those functions (for example via external stylesheets or custom-property/attribute
    substitution) requires caller-side URL validation, analogous to runtime JS sinks.
  - Tag names, attribute names (except standalone `SafeAttr` at `<tag {{ x }}>` not followed
    by `=`, non-`SafeAttr` -> `ZgotmplZ`), HTML/JS/CSS comments, JS regex literals, DOCTYPE,
    CDATA, non-style RAWTEXT, `<plaintext>`, unknown or oversized (`> 256` B) `<script type>`
    /`<meta http-equiv>`, `<meta charset>` and `<meta http-equiv="content-type" content>`
    (in either attribute order), `<frameset>`/`<frame>`/`<col>`, unsafe elements inside `<select>`,
    literal NUL bytes, trailing literal CR at an open structured-attribute template boundary, interpolation inside `importmap`/`speculationrules` scripts, static
    ES module specifiers (`import "..."` / `from "..."`), ambiguous JS expression/ASI
    boundaries (add explicit `;` or `(...)`), non-computed JS object/class keys and method
    names (use `{ [{{ key }}]: ... }`), ungrouped `function` or object-literal expressions in
    `class ... extends` heritage (wrap in `(...)`), genuine nested `class` expressions inside
    `class ... extends` heritage (even when parenthesized), non-whitespace control
    bytes in `srcset`/URL lists,
    tagged JS template literal text, extendable JS numeric escapes or
    unterminated HTML character references, unescaped quotes/`(` inside unquoted CSS `url()`,
    literal `:` after a dynamic URL prefix, literal `/` after a
    possibly empty root-relative URL segment, foreign `<svg>`/`<math>` breakouts/CDATA/
    nested `<svg>`/`<math>`/`<script>`/`<style>`/`<foreignObject>`/`<annotation-xml>`/
    unmatched end tags, animation target attributes, and URL-bearing SVG presentation
    attributes (such as `cursor`, `fill`, `stroke`, `filter`, `clip-path`, `mask`, and
    `marker-*`), `<script>` after `<!--`, and
    dynamic `include`/`extends` names are rejected with `DisallowedContext` or `Syntax`.
  - `if`/`elif`/`else` branches (including implicit empty `else`) and `for`/`else` bodies
    must exit in compatible contexts (`AmbiguousContext`). Inheritance and include cycles
    fail with `Cycle`.

## Filesystem loader (`html.fs`)

Template filesystem loading lives in the companion package `pkg/html/fs` (`namespace html.fs`,
`caps: [.Fs]`) so `pkg/html` stays `caps: []`. `load_file` and `load_dir` accept `LoadOptions`
(`max_files`, `max_file_bytes`, `max_total_bytes`, `max_depth`), reject `..` segments, NUL
and control bytes, backslashes on POSIX, trailing slashes, relative ancestor symlinks, all
traversed symlinks (absolute caller root prefixes are permitted so system symlinks such as
`/var` and `/tmp` work), non-regular `.html` entries, and invalid UTF-8, and load `.html`
files in deterministic sorted order with forward-slash relative names.
