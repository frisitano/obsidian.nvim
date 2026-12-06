---
title: Bases queries and reading views
tags:
  - bases
  - queries
---

# Bases queries and reading views

Build a table from your notes with Bases-style YAML, then navigate its results
inside Neovim. Definitions live in `.base` files, `base` fences or saved views
embedded in Markdown. The query engine reads obsidian.nvim's existing note cache;
the viewer keeps the source buffer available for editing.

The native module supports table views, interpreted expressions, formulas,
sorting, scalar grouping and column summaries. This guide defines the supported
language, integration requirements and resource bounds.

- [Quickstart](#quickstart)
- [Reading and editing](#reading-and-editing)
- [How it works](#how-it-works)
- [Markview attachment](#markview-attachment)
- [Headless query API](#headless-query-api)
- [Expressions and properties](#expressions-and-properties)
- [Columns, sorting and groups](#columns-sorting-and-groups)
- [Functions and methods](#functions-and-methods)
- [Dates, links and summaries](#dates-links-and-summaries)
- [Compatibility and extension scope](#compatibility-and-extension-scope)
- [Resource bounds](#resource-bounds)
- [Cache freshness](#cache-freshness)
- [Development and benchmarks](#development-and-benchmarks)

## Quickstart

Enable the existing cache and choose native Bases options in the ordinary setup:

```lua
require("obsidian").setup({
  workspaces = { { name = "notes", path = "~/notes" } },
  cache = { enabled = true },
  bases = { auto_render = false, renderer = "auto", page_size = 20, max_width = 32 },
})
```

Penlight 1.15.0 is a runtime query dependency. Install it for Lua 5.1 (for example,
`luarocks --lua-version=5.1 install penlight 1.15.0`) and expose its Lua paths to
Neovim before starting it.
Neovim/LuaJIT is required; the development checks use Neovim 0.12.6. Markview is
optional presentation. The default note cache and automatic Bases reading mode
remain disabled until explicitly configured.

Save this definition as `reading.base`:

```yaml
filters:
  and:
    - 'file.inFolder("Books")'
    - 'status != "finished"'
views:
  - type: table
    name: Reading
    order: [file.name, author, status]
```

Open the file and run **`:Obsidian bases`**. Bases opens a separate scratch
reading buffer in the same window. Split the window first to keep the definition
beside its result.

For an inline table, place the same YAML in a `base` fence inside a Markdown note.
To reuse the saved view, put `![[reading.base#Reading]]` on its own line. Surrounding
authored note text stays visible in the reading buffer.

## Reading and editing

Tables use real buffer lines. Normal cursor movement, visual selection, copying
and horizontal scrolling work with both renderers. The plain renderer styles
those lines with extmarks; Markview styles genuine Markdown tables in the result
buffer.

| Key | Action in the current table section |
| --- | --- |
| Enter | Follow a cell link or open the row's note |
| Tab | Choose a saved, named view |
| `]b` / `[b` | Next / previous page |
| `r` | Requery and refresh |
| `q` | Return to this visit's source buffer |
| `i/I/a/A/o/O/c/C/s/S/R` | Edit the corresponding source location |

Each table has a help line. Table controls are scoped to its help, title, data,
group and summary rows, so paging and view selection follow the table under the
cursor. In surrounding prose, `gx` follows authored links and edit keys return to
the matching source line. Enter follows available links and retains ordinary
text. Bases owns section routing for both renderers.

Editing a table row returns to the source embed or fence start. Source text,
modified state, unsaved edits and undo history remain with the original file.
The scratch buffer is read-only and stays outside file saves. Ordinary authored
links resolve against the original note URI.

### Automatic reading mode

Set `bases.auto_render = true` to open reading views on supported file/window events in
the active vault. The default is `false`. Cache readiness callbacks verify the
original window, source and vault before opening a result. Generated buffers are
marked as reading views so automatic attachment stays on source files.

Edit keys return to the original file; Escape restores reading mode. Buffer-local
mappings keep these transitions within the source/reading-view visit.

### Table presentation

Defaults are 20 rows per page and 32 display columns per cell. Page size is capped
at 100. Display names become column headings; groups appear as bordered full-width
rows. Summary footers identify the aggregation and describe returned rows across
all pages. Open the row's note to read a complete truncated value.

The Lua entry point is `require("obsidian.bases.render").open(bufnr, opts)`;
`page_size` and `max_width` select the page and cell budgets.

### Definitions and navigation

Embedded queries receive the source note's properties as `this`; standalone
Bases receive their own properties. Saved definitions resolve relative to the
note's directory, then the vault root, with optional `#View Name` selection.
Loaded Base buffers supply their unsaved definitions; unopened files are read
from disk. Resolved embeds and row destinations remain inside the captured vault.

The supported document forms are top-level Base fences, standalone `.base` files
and full-line Base references. Ordinary code examples, comments and inline text
remain authored text.

Cell metadata retains full link targets and heading/block fragments, including
multiple links inside one cell. Enter offers a native selection prompt for
multiple targets. Relative property links resolve from the result entry's note;
`file.name` links to that entry. Empty results carry empty entry metadata.

`require("obsidian.bases").metadata(bufnr)` returns detached cell byte ranges and
link targets. `vim.b[bufnr].document_source` maps preserved lines to the original
source buffer. Preview integrations can use these mappings independently.
Generated links are navigation metadata; authored note content owns backlinks.

## How it works

obsidian.nvim supplies YAML parsing, note records, cache readiness/generations,
file watchers and native note/link navigation. Penlight supplies the tabular
adapter. Bases owns the view plan, expression interpreter, query results and
source-aware reading buffer. Markview is an optional presentation layer.

<!-- figure: bases-dependencies | Native runtime dependencies and ownership -->
```plantuml
@startuml
top to bottom direction
skinparam ComponentBackgroundColor #eef2fb
skinparam ComponentBorderColor #5b6b8c
skinparam ComponentFontColor #1f2937
skinparam ArrowColor #5b6b8c
skinparam ArrowFontColor #1f2937
component "Neovim + LuaJIT\nBuffers, mappings, extmarks\nLua 5.1 module paths" as nvim
component "Native obsidian.bases\nView plan + interpreted expressions\nDetached results + reading-view routing" as bases
component "obsidian.nvim\nYAML / note cache / generation\nWatchers + note/link navigation" as obsidian
component "Penlight pl.data\nTabular row adapter\nTrusted filter closures" as penlight
component "Markview (optional)\nMarkdown table styling" as markview
nvim --> bases : native module / Obsidian bases command
bases --> obsidian : cache reads + native APIs
bases --> penlight : adapt and filter cached rows
bases --> markview : style reading-buffer tables
@enduml
```

A query validates the definition and selected view, parses expression ASTs,
filters cached row references, evaluates formulas/projections, applies grouping,
sorting and limits, then builds detached results and summaries. The expression
interpreter uses a fixed function allowlist and bounded evaluation environments.
Penlight receives trusted filter closures and constant field names.

<!-- figure: bases-query-pipeline | Definition and note cache to query results -->
```plantuml
@startuml
top to bottom direction
skinparam ComponentBackgroundColor #eef2fb
skinparam ComponentBorderColor #5b6b8c
skinparam ComponentFontColor #1f2937
skinparam ArrowColor #5b6b8c
skinparam ArrowFontColor #1f2937
component "Definition\n.base / Base fence / saved view\nSource properties as this" as definition
component "Parse + plan\nYAML / view validation\nExpression ASTs + function allowlist" as plan
component "Cache snapshot\nReady note records + generation\nBorrowed path/record references" as cache
component "Filter + project\nPenlight adapter + AST evaluation\nPer-row formulas / typed values" as evaluate
component "Order + aggregate\nGroup order / row sort / limit\nDetached columns / groups / summaries" as result
component "Reading buffer\nPaged real lines + source mappings\nPlain extmarks or Markview tables" as render
definition --> plan : parse YAML or accept parsed definition
plan --> evaluate : selected view / compiled filter closures
cache --> evaluate : ready generation
evaluate --> result : filtered projections / sort and group keys
result --> render : query result / generation check
@enduml
```

The source buffer and generated reading buffer have separate lifecycles. Source
mappings carry editing/navigation back to the file, while refresh rebuilds the
scratch result from the current source and cache generation.

<!-- figure: bases-reading-view | Source and reading-view lifecycle -->
```plantuml
@startuml
top to bottom direction
skinparam StateBackgroundColor #eef2fb
skinparam StateBorderColor #5b6b8c
skinparam StateFontColor #1f2937
skinparam ArrowColor #5b6b8c
skinparam ArrowFontColor #1f2937
state "Source buffer\nAuthored text / unsaved edits\nOriginal note URI" as source
state "Reading buffer\nRead-only scratch / real table lines\nCaptured vault + source/link mappings" as reading
state "Selected note or link\nNative navigation from source context" as target
state "Disposed viewer\nHandlers and timers released" as disposed
[*] --> source
source --> reading : render command or verified automatic visit
reading --> source : q / edit keys via source mapping
source --> reading : bases.auto_render: return to Normal after editing
reading --> reading : r / coalesced cache, source or definition event
reading --> target : Enter selected cell / row link
reading --> disposed : close / wipeout
@enduml
```

## Markview attachment

Configure Bases before Markview renders Markdown source. For lazy Markview
loading, call `require("obsidian.bases").on_markview_attach(buf)` after the existing
or default native `on_attach` callback. This attaches Bases for Markdown source
while preserving the rest of your Markview configuration.

Generated reading buffers use stable concealed links in normal, visual, insert
and command modes, with their hybrid preview disabled locally. Editable source
buffers retain their own preview settings. Plain buffer rows provide the
presentation fallback when Markview is unavailable or reports a render failure.

## Headless query API

`parse(source)` decodes Base YAML into a definition mapping.
`query(definition, opts)` accepts YAML or a parsed definition, validates the
selected view and returns detached query results. Wait for
the configured cache to become ready before querying:

```lua
local bases = require "obsidian.bases"
require("obsidian.cache").when_ready(function()
  local result, err = bases.query([[
filters:
  and:
    - type == "task"
    - task_project == this.project_id
    - file.hasTag("work")
formulas:
  label: 'if(title, title + " · " + task_status, file.name)'
  estimate: '(number(effort) * 1.2).round(1)'
properties:
  formula.label:
    displayName: Title
views:
  - type: table
    name: Tasks
    order: [formula.label, task_status, formula.estimate]
    sort:
      - property: task_status
        direction: DESC
    limit: 50
    summaries:
      formula.estimate: Sum
]], { view = "Tasks", this = { project_id = "example" } })
  if not result then
    vim.notify(err.code .. " at " .. err.location .. ": " .. err.message)
    return
  end
  -- result.rows[i] = { path = "relative/note.md", values = { ... } }
  -- result.columns: source column names; result.labels: display names.
  -- result.groups: contiguous { key, first, count } ranges.
  -- result.summaries: values by column, over the returned rows.
  -- result.summary_names: aggregation names by column.
  -- result.total: matching rows before groupOrder/limit.
  -- result.generation: version of the active in-process cache.
end)
```

`view` selects a named view, and `this` supplies host context. Queries verify cache
readiness and generation before and after evaluation. Treat borrowed cache rows
as cache-owned data; projected compound values in the result are detached copies.

Errors have `{ code, location, message, offset? }`. `location` identifies the YAML
field; expression offsets are one-based bytes. Codes are `yaml`, `schema`, `view`,
`expression`, `unsupported`, `type`, `resource`, `dependency`, `not_ready`, `stale`
and `internal`. Unrecognized syntax or calls return structured errors.

## Expressions and properties

### Literals and access

Expressions support escaped strings, finite decimal/exponent numbers, booleans,
null, list/object literals, parentheses, dotted access and bracket access. Lists
use zero-based indices. Strings use Unicode code points for length and indexing.

Properties include bare or `note.` frontmatter, nested properties, `formula.name`
and supplied `this`. List transformations provide `value`, `index` and `acc`;
custom summaries provide `values`. Missing traversal produces null.

Null, false, zero and the empty string are falsey. Empty collections are truthy.
Equality compares typed values, including lists, objects, dates and links.
Explicit conversions bridge string/numeric values; expression ordering compares
matching scalar types.

### Operators and filters

Supported operators are `+ - * / %`, unary `+ - !`, `== != < > <= >=` and
short-circuit `&& ||`. Multiplication precedes addition. Addition combines two
numbers or concatenates two strings. Use `.toString()` or `number()` to convert
mixed values explicitly. Invalid arithmetic, including division by zero and
non-finite output, returns typed errors. Remainder truncates toward zero.

Global and view filters are combined with AND. Filters accept expression strings
and nested `and`, `or`, `not` lists. A `not` list succeeds when every child is
false; empty AND/NOT is true, and empty OR is false.

### Formulas

Named formulas support references, lazy conditionals, cycle detection and local
per-row memoization. They evaluate in the row's lexical scope. Transformation
locals stay scoped to the list operation, and the formula memo remains local to
one row evaluation. Referenced unknown formulas return evaluation errors.

## Columns, sorting and groups

- **Columns:** `order` selects and orders projected columns. Missing values retain
  their position as `vim.NIL`/JSON null.
- **Sorting:** `sort` accepts multiple ASC/DESC keys; relative path ascending
  breaks ties deterministically. The total sort order is null, boolean, number,
  date, duration, string, link, file. Strings and paths compare bytewise. Sort and
  group keys use scalar values.
- **Grouping:** `groupBy` selects one scalar property with ASC/DESC order.
  `groupOrder` selects/orders groups; an empty list selects zero groups, and null
  selects missing values. Keys are unique scalar values. Group sorting precedes
  row sorting.
- **Limits:** a nonnegative integer `limit` applies after filtering, group order
  and sorting. It bounds returned rows; cache scan/evaluation cost depends on the
  input. Group ranges and summaries describe the returned rows.
- **Labels:** `properties.*.displayName` supplies column headings. `columnSize`
  accepts pixel metadata; `max_width` supplies the viewer's terminal-cell budget.
  The supported semantic view fields are validated by the query planner.

## Functions and methods

The interpreter exposes this explicit callable set:

- Globals: `if(condition, yes, no?)`, `list`, `number`, `min`, `max`, `date`,
  `duration`, `now`, `today`, `link`, `file`, `escapeHTML`.
- Any value: `isTruthy`, `isType`, `isEmpty`, `toString`.
- Strings: `contains`, `containsAll`, `containsAny`, `startsWith`, `endsWith`,
  `lower`, `upper`, `trim`, `title`, literal `replace`, `repeat`, `reverse`,
  `slice`, literal `split`; `.length`.
- Numbers: `abs`, `ceil`, `floor`, `round`, `toFixed`.
- Lists: `contains`, `containsAll`, `containsAny`, `join`, `flat`, `unique`,
  `reverse`, `slice`, `sort`, `map`, `filter`, `reduce`; `.length`.
  Numeric `sum`, `mean`, `min`, `max`, `median` and population `stddev` also support
  custom summaries. Operations return new list values.
- Objects: `keys` and `values` in deterministic key order.
- Dates: `date`, `format` with the existing Moment-style formatter, `time`;
  year/month/day/hour/minute/second/millisecond fields.
- Files: `inFolder`, `hasTag` including child tags, `hasProperty`, `hasLink`,
  `asLink`; name/basename/path/folder/ext/size/properties/tags/links/mtime/ctime.
- Links: `asFile`, `linksTo`.

Examples:

```text
tags.contains("work")
file.hasTag("work")
items.filter(value > 0).map(value * 2)
items.reduce(acc + value, 0)
note["due-date"]
file.mtime > now() - "7d"
date(due).format("YYYY-MM-DD")
```

## Dates, links and summaries

### Dates and durations

`date()` accepts ISO `YYYY-MM-DD`, optionally with `HH:mm:ss`, fractional seconds
and a `Z` or numeric offset. Unzoned values, date fields and formatting use the
host's local timezone. Invalid calendar values and nonexistent local times return
errors. Fixed durations support seconds, minutes, hours, days and weeks.

Add or subtract durations from dates, subtract dates to obtain a duration, and
multiply or divide a duration by a number. A day is 86400 seconds across DST.
`number(date(...))` returns Unix milliseconds. File timestamps are explicit date
values; ctime prefers cached filesystem birthtime. Cache indexer v8 reparses older
rows for creation-time and YAML key handling.

Raw frontmatter dates and wikilinks retain their string representation. Use
`date(property)` or `link(property)` to construct typed values explicitly.
Date/duration/link/file projections carry `_bases_type` plus their data; the
interpreter constructs these typed values within its own value model. Arbitrary
frontmatter maps remain property data.

### File and link resolution

`file()` and `asFile()` resolve exact vault-relative cached note paths, with an
optional `.md` extension. `hasLink` compares stored targets after normalizing wiki
wrappers, anchors, display aliases and `.md`. Fragments remain navigation
metadata; file equality compares paths. Use exact cached paths for explicit link
resolution and note-like extensions. Name and basename use the cache's
extension-free note name. The file model covers cached notes; attachment and
Desktop property-type/alias registries are separate compatibility surfaces.

### Column summaries

Built-ins are Average, Sum, Min, Max, Range, Median, Stddev, Checked, Unchecked,
Empty, Filled, Unique, Earliest and Latest. Numeric summaries consume numeric
cells; Earliest/Latest consume explicit dates. Empty numeric input returns null,
with Sum returning 0.

Custom top-level `summaries` define expressions with a `values` list. A view's
`summaries` mapping references these definitions by name and targets projected
columns. Summaries cover returned rows after `groupOrder` and `limit` across all
groups/pages. Per-group aggregation is an extension area.

## Compatibility and extension scope

The supported core is a text-based, read-only table view over cached note data,
with a fixed interpreted expression/function set. String operations use literal
matching and Unicode code points; title casing is basic and numeric operations
follow floating-point arithmetic. The shared obsidian.nvim YAML parser owns YAML
syntax, including dotted/path-shaped property keys.

Further extensions have distinct contracts:

- Desktop-wide coercion, UTF-16 indexing and Unicode equivalence.
- Calendar month/year arithmetic, locale calendars and relative date parsing.
- JavaScript regular expressions, captures and replacement syntax.
- Desktop property typing, ambiguous basename aliases and attachment objects.
- User-defined functions and rich HTML/image/icon/URL value objects.
- Cards, kanban/maps, nested or multi-value groups and per-group summaries.
- Inline mixed-text embeds and Base fences inside blockquotes or lists.
- Typed cell/property writes, checkbox editing and note creation/deletion.
- Interactive column sorting, filter builders, resizing, reordering and mouse
  hit testing; saved YAML views provide the current configuration path.
- Frozen headings/columns, viewport virtualization and background query workers;
  the current viewer uses paged output and synchronous evaluation.
- Full YAML 1.2 and Desktop layout equivalence, with parser and semantic coverage
  tracked independently.

The reference documents are [Bases syntax](https://obsidian.md/help/bases/syntax)
and [functions](https://obsidian.md/help/bases/functions). This guide describes
the implemented subset and its tested behavior.

## Resource bounds

| Budget | Limit |
| --- | --- |
| YAML input | 1 MiB |
| Expression | 16 KiB, 2048 tokens, depth 64 |
| Filter nesting | 64 |
| Per-row AST/collection work | 100000 units |
| Expanded value | 100000 nodes, 1 MiB strings, depth 64 |
| Query projection copies | 1000000 nodes, 16 MiB strings |

Expanded-size accounting includes shared subtrees and their heights. Literal
replacement and HTML escaping check growth before producing output; list/object,
map and split builders enforce bounds as they accumulate values. Concatenation,
repeat, join and recursive flattening share output bounds. Numeric aggregation
overflow returns a typed error. Expensive unique operations can exhaust the work
budget on otherwise valid collections.

These budgets bound evaluation work and output. Queries run on Neovim's main
thread, so wall-clock latency and process memory also depend on vault size, host
load and host-supplied Lua records. Plan large queries with those costs in mind.

## Cache freshness

obsidian.nvim owns note parsing, cache readiness, watcher events and persistence.
Queries borrow cached row references, then return detached projections. Cache
replacement advances the generation, and query completion checks that the same
ready generation is still active.

Unsaved note contents belong to the editor buffer. The renderer uses those
contents for `this` context and loaded Base definitions; disk-cache row data
follows the cache's indexing events.

Source/reference text or write events and cache watcher events refresh reading
views with a 100ms coalescing interval. Paging reuses the displayed query snapshot
while cache generation, source changedtick and referenced-definition content
match. Explicit `r` refresh reruns the query. Closing a viewer disposes its
handlers and pending timers.

Each process receives its own create/update/delete/rename/save/external watcher
events. Refresh, reindex or startup validation recovers missed external changes.
JSON persistence uses last-writer replacement; process-local cache generations
and event delivery define the freshness scope. Cross-process transaction/merge
isolation is an extension area.

## Development and benchmarks

Follow [Contributing](../../CONTRIBUTING.md) for MiniTest, style, lint and type checks.
Runtime queries additionally need Penlight 1.15.0 on Lua 5.1 paths. The native
suite includes the modular parser/evaluator, cache freshness, independent
instances, rendered buffers/extmarks, paging, saved references, navigation and
source preservation. Penlight and LuaFileSystem use MIT/X11 licensing; retain
notices if distributing their code. Native Bases remains Apache-2.0.

The timings below describe historical standalone fixture runs; native integration
checks cover correctness.

Warm runs use a ready in-memory cache, three warmups and 20 measured repetitions
at 1k/10k/50k/100k notes. They measure the full API, an equivalent plain Lua
baseline, adaptation/copying, grouping/formulas, serialization, Lua heap and
scheduled callback delay. The timed region covers the API and omits process
startup, real indexing and YAML decoding for pre-parsed definitions.

Cold runs index 1k/10k/50k real files seven times with fresh memory caches and warm
OS caches. Process startup remains outside the timed region. Assess medians,
tail latency and event-loop blocking together. These measurements characterize
the tested API/fixtures; Desktop-equivalence and other workloads require their
own validation.

## Native source map

- `lua/obsidian/bases/init.lua`: parsing, view plan, note-cache adaptation and detached results.
- `lua/obsidian/bases/expression/`: modular tokenizer/parser/evaluator with bounded interpreted expressions.
- `lua/obsidian/bases/functions.lua` and `summary.lua`: allowed operations and aggregation.
- `lua/obsidian/bases/render.lua`, `table.lua` and `auto.lua`: reading rows, captured-root navigation, refresh and opt-in source transitions.
- `lua/obsidian/commands/bases.lua` and native `bases` config: command dispatch and validated viewer options.

The engine originates from standalone modular root `4b246292`; native integration
is based on the non-Sync port `c5dfb2d4`. Queries use the ready note cache;
generic regular files are outside the query domain. No external standalone
Bases plugin or Snacks is required at runtime.

The timezone narrowing correction in `functions.lua` keeps date conversion inside
the expression-evaluation boundary shown above. An explicit nil guard precedes
offset parsing; invalid dates and offsets still fail, and explicit offsets remain
independent of local daylight-saving rules. It changes no cache ownership,
projection, navigation or source/view transition.

Native resolved paths are normalized before vault-boundary checks and embedded
definition tracking. This preserves Windows navigation and refresh while retaining
the captured-root boundary shown in the reading-view lifecycle.
