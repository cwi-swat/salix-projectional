@synopsis{Salix applications for projectional editing of any Rascal context-free language.}
@description{
Typical use, for a grammar with start symbol `Program`:

```rascal
import salix::project::Editor;
cfg = defaultConfig(#start[Program]);
// optionally customize how edits are mapped to tree updates, e.g.:
// cfg.usePrecedence = false;
// cfg.postEdit = Ed (Config c, EditOp op, Ed old, Ed new) { ... };
s = serveEditor(cfg, parse(#start[Program], "x = 1;"), |http://localhost:9050|);
s.serve();
```

Import `salix::project::Edit` as well to customize the `Config`.

Or edit a file in place: `editFile(#start[Program], |project://my/prog.txt|, |http://localhost:9050|)`.
The file is written whenever the edited tree has no holes.

Type checkers, name resolvers etc. are hooked up as Rascal LSP language services
(see `salix::project::Analysis`): `serveEditor(cfg, t, host, an = analyses(services = {...}))`,
or `editFile(..., services = {...})`.
}
module salix::project::Editor

import salix::project::Edit;
import salix::project::Grammar;
import salix::project::Zipper;
import salix::project::View;
import salix::project::Analysis;

import salix::App;
import salix::Core;
import salix::HTML;
import salix::Node;

import ParseTree;
import util::Maybe;
import List;
import IO;
import String;
import util::Webserver;
import Content;

@synopsis{The editor state, with histories for undo and redo, and what the analyses found.}
alias Model = tuple[Ed ed, list[Ed] past, list[Ed] future, Ide ide, SelInfo sel];

@synopsis{How the editor runs language analyses (see `salix::project::Analysis`).}
data Analyses = analyses(
  Services services = {},                     // LSP language services: checkers, resolvers, outliners, ...
  loc origin = |projectional:///editor|,       // the location analyses see as the source of the tree
  bool atHoles = true,                         // report messages about holes
  Maybe[IdeOp] (str) keymap = defaultIdeKeymap
);

Model initModel(Tree t, Analyses an = analyses()) = analyzeModel(an, <initEd(t), [], [], ide(), selInfo()>);

@synopsis{Rerun the analyses on the tree, and update what is known about the selection.}
Model analyzeModel(Analyses an, Model m) {
  m.ide = analyze(an.services, current(m.ed), origin = an.origin, atHoles = an.atHoles);
  return selectionModel(an, m);
}

Model selectionModel(Analyses an, Model m) {
  m.sel = selectionInfo(an.services, m.ide, rawPath(m.ed.focus));
  return m;
}

@synopsis{Map a message from the UI to an edit operation, using the configured keymap.}
Maybe[EditOp] toEditOp(Config cfg, Msg msg) {
  switch (msg) {
    case keyMsg(str k): return cfg.keymap(k);
    case clickMsg(list[int] p): return just(selectPath(p));
    case pasteMsg(str s): return just(pasteText(s));
    case cutMsg(): return just(cutSel());
    case paletteMsg(Production p): return just(insertProd(p));
  }
  return nothing();
}

@synopsis{Perform an edit operation, maintaining the undo history.}
Model step(Config cfg, EditOp op, Model m) {
  switch (op) {
    case undo(): {
      if (m.past == []) return m;
      m.future = [m.ed] + m.future;
      m.ed = m.past[0];
      m.past = m.past[1..];
      return m;
    }
    case redo(): {
      if (m.future == []) return m;
      m.past = [m.ed] + m.past;
      m.ed = m.future[0];
      m.future = m.future[1..];
      return m;
    }
  }
  Ed n = apply(cfg, op, m.ed);
  if (current(n) != current(m.ed)) {
    m.past = [m.ed] + take(200, m.past);
    m.future = [];
  }
  m.ed = n;
  return m;
}

Model update(Config cfg, Msg msg, Model m, void(Tree) onChange, Analyses an = analyses()) {
  if (keyMsg(str k) := msg, an.services != {}, just(IdeOp op) := an.keymap(k)) {
    if (just(list[int] p) := ideTarget(op, m.ide, m.sel, rawPath(m.ed.focus))) {
      msg = clickMsg(p);
    }
    else {
      return m;
    }
  }
  if (just(EditOp op) := toEditOp(cfg, msg)) {
    Model n = step(cfg, op, m);
    if (current(n.ed) != current(m.ed)) {
      onChange(current(n.ed));
      return analyzeModel(an, n);
    }
    return selectionModel(an, n);
  }
  return m;
}

@synopsis{The HTML page around the editor; it loads and installs the client-side support.}
void projIndex(str myTitle, str appId, void() block) {
  html(() {
    head(() {
      title_(myTitle);
      link(\rel("stylesheet"), href("/salix/project/projectional.css"));
      script(\type("text/javascript"), src("/salix/salix.js"));
      script(\type("text/javascript"), src("/salix/project/projectional.js"));
      script("document.addEventListener(\"DOMContentLoaded\", function() {
             '  window.$salix = new Salix(\"<appId>\");
             '  installProjectional(window.$salix);
             '  $salix.start();
             '});");
    });
    body(block);
  });
}

@synopsis{A Salix app editing `initial` according to the configuration.}
SalixApp[Model] projectionalApp(Config cfg, Tree initial, str appId = "projectional",
    str title = "Projectional editor", void(Tree) onChange = void(Tree _) { return; }, Analyses an = analyses()) {
  Model init() = initModel(initial, an = an);
  void view(Model m) = projIndex(title, appId, () { editorView(cfg, title, m.ed, ideInfo = m.ide, sel = m.sel); });
  Model upd(Msg msg, Model m) = update(cfg, msg, m, onChange, an = an);
  return makeApp(appId, init, view, upd);
}

/*
 * HTML with escaping, for the first page.
 * (salix::Node::toHtml does not escape, but program text can contain `<`, `&` and quotes;
 * later updates are applied through the DOM and need no escaping.)
 */

str escapeHtml(str s) = replaceAll(replaceAll(replaceAll(s, "&", "&amp;"), "\<", "&lt;"), "\>", "&gt;");

str escapeAttr(str s) = replaceAll(escapeHtml(s), "\"", "&quot;");

str escapedHtml(Node n, bool raw = false) {
  switch (n) {
    case hnode(txt()): return raw ? n.contents : escapeHtml(n.contents);
    case hnode(element()): {
      str attrs = ( "" | it + " <a>=\"<escapeAttr(n.attrs[a])>\"" | str a <- n.attrs );
      bool r = n.tagName in {"script", "style"};
      return "\<<n.tagName><attrs>\><for (Node k <- n.kids) {><escapedHtml(k, raw = r)><}>\</<n.tagName>\>";
    }
  }
  return "";
}

@synopsis{The web app: the first page is served with proper escaping, the rest by Salix.}
App[Model] projectionalWebApp(Config cfg, Tree initial, str appId = "projectional",
    str title = "Projectional editor", void(Tree) onChange = void(Tree _) { return; }, Analyses an = analyses()) {
  SalixApp[Model] app = projectionalApp(cfg, initial, appId = appId, title = title, onChange = onChange, an = an);
  App[Model] salixWebApp = webApp(app, |project://salix-projectional/src/main/rascal|);
  Response serveRequest(Request req) {
    if (get("/") := req) {
      return response("\<!DOCTYPE html\>" + escapedHtml(app.rr(boot()).doc));
    }
    return salixWebApp.callback(req);
  }
  return Content::content(app.id, serveRequest);
}


@synopsis{Serve an editor on `host`; returns functions to start and stop serving.}
tuple[void () serve, void () stop] serveEditor(Config cfg, Tree initial, loc host,
    str title = "Projectional editor", void(Tree) onChange = void(Tree _) { return; }, Analyses an = analyses())
  = standalone(host, projectionalWebApp(cfg, initial, title = title, onChange = onChange, an = an));

@synopsis{The tree to start editing a symbol with: the parse of the empty string if possible, otherwise a hole.}
Tree emptyTree(Config cfg, Symbol s) = (just(Tree t) := cfg.g.parseAs(s, "")) ? t : hole(s);

@synopsis{Edit a file projectionally. The file is written back whenever the tree is complete (has no holes).}
tuple[void () serve, void () stop] editFile(type[&T<:Tree] grammar, loc file, loc host, Config cfg = defaultConfig(grammar),
    Services services = {}) {
  Tree initial = exists(file) ? parse(grammar, file) : emptyTree(cfg, grammar.symbol);
  void save(Tree t) {
    if (!hasHoles(t)) {
      writeFile(file, "<t>");
    }
  }
  return serveEditor(cfg, initial, host, title = file.file, onChange = save, an = analyses(services = services, origin = file));
}
