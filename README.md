# salix-projectional

Projectional (structure) editors for any Rascal context-free grammar, rendered with Salix.
The editor works directly on Rascal parse trees: every edit in the UI is an update of a
`Tree`, and the result is always available as an ordinary parse tree (possibly with holes).

The design follows Sufrin & de Moor, *Modeless Structure Editing* (`doc/modeless-structure-editing.pdf`).

## Quick start

```rascal
import salix::project::Project;
import salix::project::demo::Lang;   // or your own grammar
import ParseTree;

cfg = defaultConfig(#start[Program]);
s = serveEditor(cfg, parse(#start[Program], "x = 1;"), |http://localhost:9077|);
s.serve();   // open http://localhost:9077, s.stop() when done
```

Or edit a file in place (written back whenever it has no holes):
`editFile(#start[Program], |file:///tmp/prog.txt|, |http://localhost:9077|)`.

The demo (`salix::project::demo::Demo`) can be started with `demo()` from a REPL, or headless with
`java -cp rascal-0.43.0.jar:salix-core-0.3.0.jar org.rascalmpl.shell.RascalShell salix::project::demo::Demo`
from the project root.

Tests: run `salix::project::Tests` (39 tests of the editing model) and `salix::project::TestsApp`
(the Salix app, driven by messages as `salix.js` sends them) in the same way.

## Modules

| Module | Role |
|---|---|
| `Grammar` | Analysis of a reified grammar: chains, tokens, prefix/infix productions, precedence, templates |
| `Zipper` | Trees with a selection (the paper's `SubTree`), navigation, `kill`, `promote` |
| `Edit` | Editor state `Ed`, `EditOp`s, the `Config`, token rules (insert, enter, reduce, brackets) |
| `View` | Generic Salix rendering of parse trees, palette, panels |
| `Editor` | The Salix app: model with undo/redo, update, page, web app, `serveEditor`, `editFile` |
| `Project` | Facade: the whole public API |
| `projectional.js/.css` | Client-side event decoders (keys, clicks, clipboard) and styles |

## From the paper to Rascal parse trees

**Trees and holes (§2).** The paper's `Fork Label [Tree]` is a Rascal `appl(Production, args)`.
Layout and literal arguments are kept in the tree but are not *structural*: navigation skips
them, and literals (keywords, operators) are read-only. A hole is `appl(skipped(Sort), [])`, the
representation Rascal uses for error recovery, so a tree with holes is still a `Tree` and its
yield is the text without the holes. A token that does not fit is kept as
`appl(skipped(Sort), chars)` (an *error token*) rather than lost.

**Selections (§2–3).** A `Focus` is the paper's `SubTree`: the selected tree and a path of
`Layer`s (parent production, raw arguments left and right). `host` rebuilds the tree with its
original layout. The paper's laws (`left (right st) = st` unless rightmost, `up (down st) = st`,
`replace (selected st) (kill st) = st`, the prefix-order `next`/`prev`, ...) are tested.

*Chain productions* (one nonterminal, no literals, e.g. `Exp = var: Id` or `start[P] = P`) are
transparent: the selection is always the outermost node of a chain, so the user never sees
these invisible levels. Grammars with layered sorts (`Exp = Term`, `Term = Factor`) work for the
same reason: trees are wrapped in chains automatically when they are put into a slot.

**Templates and insertion (§4).** Every production has a template whose nonterminal slots are
holes (lists start empty, or with one hole for `+`-lists). Insertion at a non-hole is
*lossless*: the selection becomes the template's first child. Backspace is the inverse of entry:
it undoes a template insertion (`promote`), or returns an atom's text to the token buffer.

**Insertion without navigation (§5).** After inserting a template, the selection moves to its
first placeholder (holes, empty lists). Atoms typed at a complete node go to the next
placeholder within the current list element, or start a new list element (juxtaposition).

**Precedence (§6).** `prec` and `assl` are read off the grammar's `>` priorities and
`left`/`right` groups. An infix or postfix operator is inserted after `reduce`: moving up the
right spine while the parent production can become the operator's first child. Typing
`a*b+c*d` yields `(a*b)+(c*d)`, exactly as the parser would.

**Brackets (§7), generalized.** Instead of partitioning the path, any production whose child is
followed by a literal blocks `reduce` (the child is not on the right spine), so every production
ending in a literal acts as a bracket. Typing a literal the grammar expects next moves past it:
`)` closes a bracket or call, `then` moves to the then-branch, `;` completes a statement, a list
separator such as `,` starts a new element. If an alternative production of the same sort expects
the typed literal at that point, the node switches production: `else` turns `if ... then ... fi`
into `if ... then ... else ... fi`.

**Tokens.** Typing is modeless: characters accumulate in a buffer until the next character
cannot extend a token (a literal or a lexical of the grammar), then the token is interpreted.
Unambiguous operators are entered immediately. Delimited lexicals such as strings (whose first
and last characters are the same quote) may contain spaces.

## Configuring how edits map to tree updates

`defaultConfig(grammar)` returns a `Config` whose keyword fields can be changed:

| Field | Default | Purpose |
|---|---|---|
| `keymap` | `defaultKeymap` | UI key name (`"a"`, `"Tab"`, `"C-z"`, `"M-ArrowUp"`) → `EditOp` |
| `placeholderRules` | consume, prefix, jump, lexical, leading, infixAtHole | Interpretation of a token at a placeholder |
| `nodeRules` | infix, jump, advance, append, wrap | Interpretation of a token at a complete node |
| `usePrecedence` | `true` | §6 `reduce` before inserting operators; `false` gives the editor of §5 |
| `lossless` | `true` | §4 lossless insertion; `false` replaces the selection (first `treeinsert`) |
| `advanceAfterAtom` | `false` | §5 `enter` after atoms too (better for prefix-order entry) |
| `lenientTokens` | `true` | Keep tokens that do not fit as error tokens (else refuse them) |
| `eagerOperators` | `true` | Enter unambiguous operators as soon as typed |
| `producable` | from priorities | Can a new production take the parent as first child? |
| `template` | holes, empty lists | Unfilled tree for a production |
| `custom` | none | Intercept any `EditOp` before the default interpretation |
| `postEdit` | identity | Inspect, transform or veto the result of every edit |
| `readonly` | nothing | Nodes that may not be deleted or retyped |
| `isBlock`, `spaceBetween`, `nodeClass` | | Rendering: vertical lists, token spacing, CSS classes |

Token rules have type `Maybe[Ed] (Config, str token, Ed)`; the first that applies wins, so rules
can be reordered, removed, or added. For example:

```rascal
cfg = defaultConfig(#start[Program]);
cfg.usePrecedence = false;                        // operators apply to the selection
cfg.postEdit = Ed (Config c, EditOp op, Ed old, Ed new) {
  return /appl(skipped(_), [_, *_]) := current(new) ? old : new;   // refuse error tokens
};
cfg.custom = Maybe[Ed] (Config c, EditOp op, Ed e) {
  if (typeChar(";") := op) return just(apply(c, newElement(), defaultApply(c, op, e)));
  return nothing();                               // `;` also starts a new statement
};
```

The editing model runs without any UI: `apply(cfg, op, initEd(tree))`, and `current(ed)` is the
edited parse tree.

## Keys

Typing enters tokens; Tab/Shift-Tab next/previous hole; arrows: siblings (←→), parent/first child
(↑↓); Alt-←/→ previous/next node; Enter new list element; Backspace delete backwards; Delete
delete selection; Alt-↑ promote; Escape clear buffer; Home select all; Cmd/Ctrl-Z undo,
Cmd/Ctrl-Shift-Z redo; Cmd/Ctrl-C/X/V copy, cut and paste text (pasted text that parses as the
expected sort is inserted as a tree; otherwise it is entered as if typed). The palette on the
right lists the productions that can be inserted at (or wrapped around) the selection.

## Limitations and notes

- The initial tree must be unambiguous; layout is ignored for rendering. Original layout is
  kept for untouched parts of the tree; new nodes get a single space.
- Typing a token at a hole that several productions could start (e.g. `x` in a statement hole)
  picks the shortest; others are available from the palette.
- Every keystroke is a round trip to the Rascal interpreter that re-renders the whole tree; fine
  for small programs.
- The first page is served with HTML escaping by the editor itself, because
  `salix::Node::toHtml` does not escape text or attribute values.
- Rascal interpreter pitfalls met along the way: `t.args` on a tree of a concrete list type skips
  separators (use pattern matching, see `argsOf`); `||` inside `all(...)` backtracks over both
  disjuncts; `node`, `all`, `num` are reserved words.
