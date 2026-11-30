# AI Comment Spec (v2)

Applies to every `.gd` under `res://scripts/`. Comments are machine metadata, not prose.
Every file header MUST reference this document: `# @AI:SPEC res://docs/AI_COMMENT_SPEC.md`

Read comments first instead of all the sources, reducing unnecessary context occupation.

Keep a file's lines less than 1500
 
## 0. Header layout (mandatory, 2 fixed lines + optional invariants)

```
# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=<id>|deps=<a,b>|callers=<file:sym,...>|risk=<1-5>
#@ai:tags=<tag,tag,tag>                   (mandatory, see 7.1)
# @AI:INVARIANT <one fact per line>       (0..n)
# @AI:CONSTRAINT <hard prohibition>       (0..n)
```

- `role` short id; `deps` upstream files/symbols; `callers` downstream consumers (mirror of their `deps`)
- `risk` 1=leaf util .. 5=geometry/interaction core
- `tags` search anchors, see 7.1; mandatory and lowercase
- no `test=` field unless real tests exist

## 1. Scope annotation: `#@ai:key=value|key=value|...`

Source: ai-commenting protocol (`/*@ai:...*/`); GDScript has no block comment, so use `#@ai:`.

Hard rules: ASCII only; `|` separates fields; no spaces around `=`; exactly one per scope.

Placement: file header (line 2) or directly above a high-risk function/region.

Fields: `role` `deps` `callers` `risk` `intent` `boundary` `sidefx` `rollback` `chain`

## 2. Region marks: `#@!begin <tag> (...)` / `#@!end <tag>`

Source: Agent Annotation Standard. Tags: `critical` `experimental` `refactor` `frozen`.

Rules: opening key must equal closing key; wrap a multi-line zone, not a single line.
Use only where a reviewer must not "fix" the code casually, e.g. z-fight offsets.

## 3. Line tags: `# @AI:TAG payload`

Source: VS Code AI Tags. One tag per line, directly above its target.

Core: `CONTEXT`(why the code exists) `CONSTRAINT`(must not do) `BOUNDARY`(where validation lives)
`INVARIANT`(always true) `FROZEN`(do not edit) `CRITICAL`(high-risk zone) `SYNC`(cross-file path)

Project extensions:
`WHY` non-obvious rationale only · `VAR` variable-group meaning · `FN` function index
`HAZARD` known trap (replaces old `!` mark) · `SPARE` exported but currently unused
`BLOCK` region index (see 7.2) · `SCHEMA` dictionary record schema (see 8)
`SIG` signal wiring index, same line as the declaration (see 9)

`VAR` annotates a var/const/param group only. Return records and stored dictionaries use
`SCHEMA`; never describe a function result with `VAR`.

### 3.1 SYNC (bidirectional)

Format: `# @AI:SYNC <file>.gd:<symbol>`

Declare on BOTH ends: provider lists its consumer, consumer lists its provider.
Use `# <file>.gd:<symbol>` for a symbol, `<file>.gd:Lnn` for a line.

### 3.2 FN index syntax

```
# @AI:FN <=file.sym ; <=file.sym    this file calls them
# @AI:FN =>file.sym                  they call this file's symbol
```

## 4. Symbol legend

| sym | meaning |
|---|---|
| `=>` | exported: other files consume this |
| `<=` | imported: this file consumes it |
| `@`  | invariant |
| `!`  | hazard (legacy, prefer `HAZARD`) |
| `;`  | same-line reference separator |
| `|`  | field separator in `#@ai:` |

## 5. Budget rules

- English only. UI strings stay Chinese; comments never do.
- One fact per line. No decorations (`====`, `----`). No restating the code's "what".
- Annotate every function and every non-obvious block with why/constraint/dependency.
- Skip a line tag when the code is self-evident; density must buy information, not noise.

## 6. Compression protocol (symbolic, low-token, AI-first)

Goal: maximum signal per token. A reader (human or model) must reconstruct the intent
without re-reading the body. Density beats grammar.

### 6.1 Rewrite order

1. Declare the fact, not the mechanics: `width is road width` not `var width stores the width`.
2. Use symbols: `<=` `=>` `@` `!` `;` `|` `->` `>=` `<=>`; drop articles (`the`, `a`) and
   copulas (`is`, `are`) when the arrow carries the meaning.
3. One line = one fact. Split compound sentences at `;` or into two tags.
4. Cap at ~12 words per line. If longer, the fact is two facts.
5. Name the contract, not the implementation: `@ lane_index in [0, size)` beats
   `supposed to be a valid index inside the lanes array`.

### 6.2 Shorthand tags (preferred over prose)

| tag | payload shape | use |
|---|---|---|
| `@AI:WHY` | `cause -> effect` | non-obvious decision only |
| `@AI:VAR` | `group: members` | variable block meaning |
| `@AI:FN` | `<=provider.sym ; <=provider.sym` | inbound calls |
| `@AI:FN` | `=>consumer.sym` | outbound calls |
| `@AI:HAZARD` | `trap -> consequence` | known failure mode |
| `@AI:INVARIANT` | `always-true assertion` | model guarantee |
| `@AI:CONSTRAINT` | `must not / must always` | hard rule |
| `@AI:SYNC` | `file.gd:symbol` | bidirectional link |
| `@AI:BLOCK` | `tags=a,b` | region index (see 7.2) |
| `@AI:SCHEMA` | `name: field:type ; ...` | dictionary record (see 8) |

### 6.3 Naming rules (code and comments move together)

- Units live in the name: `_width_slider`, `ARM_SLIDE_LIMIT`, `stop_solid` (metres).
- Booleans read as predicates: `is_active()`, `has_node()`, `show_crosswalks`.
- Loops carry the element noun: `for arm in node.arms`, `for eid in graph.edges`.
- Enum members are bare and singular: `Lane.Kind.MOTOR`, not `MOTOR_LANE_TYPE`.
- Never encode type in the name (`width_float`); encode meaning (`half_width`).
- When a name changes, its `@AI:` tags change in the same edit. Stale tags are defects.
- In a split chain, `<=`/`=>`/`SYNC` name the concrete part file that defines the symbol
  (`paint/road_mesh_crosswalk.gd:_build_traffic`), never the entry class.

### 6.4 Anti-patterns (do not write)

- Narrating control flow: `// loop over all edges` when `for eid in graph.edges` says it.
- Repeating the signature in prose: `// takes a float and returns a bool`.
- Vague quantifiers: `some`, `various`, `several`, `etc`.
- Decorative banners or ASCII boxes.
- Comments that restate a constant's value: `// 3.5` next to `DEFAULT_WIDTH := 3.5`.

## 7. Search tags + split protocol (locate code without reading it)

Goal: an agent finds the single block it needs with one grep, then reads < 300 lines.

### 7.1 File tags (mandatory)

```
#@ai:tags=mesh,marking,stop.line,dash,solid
```

- one line, after `role`; 3..8 tags; lowercase; `a-z0-9.` only; comma separated, no spaces.
- tag = domain + optional qualifier: `marking`, `marking.stop`, `pick`, `hud.lane`.
- use synonyms a searcher would type: `dash` and `marking`, `gizmo` and `arm`.
- file tags describe the whole file; they are the coarse index.

### 7.2 Block tags (mandatory for groups > 60 lines)

```
# @AI:BLOCK tags=marking.stop,solid,stop-line
```

- placed above the comment block of the first function in the group.
- one tag line per group; no nesting; no line numbers (they rot).
- block tags are the fine index; they must contain at least one tag not in 7.1
  unless the block is the file's only region.
- `BLOCK` is the normal index. `#@!begin frozen` / `CRITICAL` stay reserved for
  do-not-edit zones; do not use them as a region index.

### 7.3 Search recipes

| need | query |
|---|---|
| a feature area | `grep -rn '#@ai:tags=.*dash' scripts` |
| a logic block | `grep -rn '# @AI:BLOCK tags=.*stop' scripts` |
| a symbol | `grep -rn 'func _paint_marking' scripts` |
| part chain | `grep -rn '#@ai:chain=' scripts` |
| split parts | `grep -rn '#@ai:split=' scripts` |

Tags never replace names: a tag line must sit above a named, searchable function.

### 7.4 Long-file split protocol

A file over ~1000 lines must be split by inheritance, never by copy:

```
# scripts/mesh/road/road_mesh_base.gd                    class_name RoadMeshBase extends Node3D
# scripts/mesh/road/paint/road_mesh_edge_paint.gd        class_name RoadMeshEdgePaint extends RoadMeshBase
# scripts/mesh/road/paint/road_mesh_median.gd            class_name RoadMeshMedian extends RoadMeshEdgePaint
# scripts/mesh/road/paint/road_mesh_transition_paint.gd  class_name RoadMeshTransitionPaint extends RoadMeshMedian
# scripts/mesh/road/paint/road_mesh_anchor_store.gd      class_name RoadMeshAnchorStore extends RoadMeshTransitionPaint
# scripts/mesh/road/paint/road_mesh_crosswalk.gd         class_name RoadMeshCrosswalk extends RoadMeshAnchorStore
# scripts/mesh/road/paint/road_mesh_custom_paint.gd      class_name RoadMeshCustomPaint extends RoadMeshCrosswalk
# scripts/mesh/road/road_mesh_junction.gd                class_name RoadMeshJunction extends RoadMeshCustomPaint
# scripts/mesh/road/road_mesh_builder.gd                 class_name RoadMeshBuilder extends RoadMeshJunction
```

- state (constants + vars) lives in the first part only; later parts inherit it.
- call direction is one-way: a later part may call earlier parts; never upward.
- the mesh chain is not numbered: the last part carries
  `#@ai:chain=road_mesh_base.gd,paint/road_mesh_edge_paint.gd,...,road_mesh_builder.gd`.
- the scene chain (`main.gd`) and the HUD panel chain (`hud.gd`) still number their parts: each
  header carries `#@ai:split=partN/M|next=<file>.gd` and `tags`. Never add numbered parts to the mesh chain.
- keep `class_name` of the former public type on the last part; callers do not change.
- new parts stay below ~900 lines; re-split at the next natural layer (edge paint -> median ->
  transition paint -> anchor store -> crosswalk -> custom paint -> junction -> builder).

## 8. Typing policy (comments + code)

- Prefer a `class_name` record over a string-keyed `Dictionary` when the data
  crosses two or more functions or a module boundary: `MarkingRow`, `SlotGeometry`,
  `JunctionMarkingEntry`, `SeamSpec`, `PaintMark`.
- When many parameters always travel together, bundle them into a context class
  (`EdgePaintContext`) instead of a Dictionary or an ever-growing signature.
- Enum-valued fields are `int`; collections are `Array[T]`; maps are `Dictionary[K,V]`.
- A tagged union must be a class + `enum Kind`; never `dict["kind"] == "custom"`.
- `Dictionary` is allowed only for: (a) a fixed-literal lookup table in a hot paint
  path (`{"white":..,"yellow":..}`), or (b) a plain record with a frozen schema that
  is stored, not reasoned about (`graph.custom_markings`). Such a var MUST carry a schema:
  `# @AI:SCHEMA key:type ; key:type`.
- Tradeoff test: a class costs one file + one allocation, and buys grep-able fields,
  static checking, and safe renaming. Convert when a key is read twice or more.
- Never annotate a `Dictionary` variable with `Variant` values when the schema is known.

## 9. Signal wiring index (`@AI:SIG`, mandatory)

Every `signal` declaration carries one `# @AI:SIG` comment **on the same line**, after the
declaration, so the definition and its wiring never drift apart.

```
signal transition_median_toggled(on: bool)  # @AI:SIG emit=hud_junction_panel.gd:_on_transition_median_toggled ; connect=main.gd:_connect_hud
signal picked(snapshot)  # @AI:SIG emit=_capture ; connect=none
```

Rules:
- `emit=` every place that fires the signal; `connect=` every place that connects it.
- Locations are `file.gd:function`. Omit `file.gd:` when the emitter lives in the
  declaring file; omit it for a connector only when the connector is the declaring file.
- One function emitting/connecting N times is `file.gd:func xN`; never repeat the same
  location twice.
- Comma separates locations, `;` separates `emit=` from `connect=`, `none` marks an empty
  side. Signals are never renamed without updating this comment in the same edit.
- **Sync duty**: adding, moving or deleting an `emit` / `connect` requires editing the
  matching `@AI:SIG` line in the same change. A stale `@AI:SIG` is a defect, exactly like
  a stale `@AI:SYNC`.
- `@AI:SIG` replaces the per-emitter `# @AI:FN =>` prose for signals; `@AI:FN` keeps
  indexing plain function calls only.
- Verify with one grep: `grep -rn '@AI:SIG' scripts` lists the whole wiring map;
  `grep -rn '\.emit(\|\.connect(' scripts` must reconcile with it.
