@synopsis{Projectional (structure) editors for Rascal context-free grammars, in Salix.}
@description{
Import this module to get the whole public API:

* `defaultConfig(#start[Program])` analyzes a grammar and returns a `Config`, whose fields
  determine how UI events map to edit operations (`keymap`) and how edit operations map to
  parse tree updates (`placeholderRules`, `nodeRules`, `usePrecedence`, `lossless`,
  `advanceAfterAtom`, `lenientTokens`, `producable`, `template`, `custom`, `postEdit`, `readonly`)
  as well as rendering (`isBlock`, `spaceBetween`, `nodeClass`);
* `serveEditor(cfg, tree, |http://localhost:9077|)` serves an editor for a parse tree;
* `editFile(#start[Program], file, host)` edits a file, writing it back whenever it is complete;
* `projectionalApp` / `projectionalWebApp` give the Salix app to embed elsewhere;
* `initEd`, `apply`, and `current` run the editing model without a UI.

See `doc/README.md` for the design, and `salix::project::demo::Demo` for an example.
}
module salix::project::Project

extend salix::project::Edit;
extend salix::project::Editor;
