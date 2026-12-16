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
}
module salix::project::Editor

import salix::project::Edit;
import salix::project::Grammar;
import salix::project::Zipper;
import salix::project::View;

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

@synopsis{The editor state, with histories for undo and redo.}
alias Model = tuple[Ed ed, list[Ed] past, list[Ed] future];

Model initModel(Tree t) = <initEd(t), [], []>;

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

Model update(Config cfg, Msg msg, Model m, void(Tree) onChange) {
  if (just(EditOp op) := toEditOp(cfg, msg)) {
    Model n = step(cfg, op, m);
    if (current(n.ed) != current(m.ed)) {
      onChange(current(n.ed));
    }
    return n;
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
    str title = "Projectional editor", void(Tree) onChange = void(Tree _) { return; }) {
  Model init() = initModel(initial);
  void view(Model m) = projIndex(title, appId, () { editorView(cfg, title, m.ed); });
  Model upd(Msg msg, Model m) = update(cfg, msg, m, onChange);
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
    str title = "Projectional editor", void(Tree) onChange = void(Tree _) { return; }) {
  SalixApp[Model] app = projectionalApp(cfg, initial, appId = appId, title = title, onChange = onChange);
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
    str title = "Projectional editor", void(Tree) onChange = void(Tree _) { return; })
  = standalone(host, projectionalWebApp(cfg, initial, title = title, onChange = onChange));

@synopsis{The tree to start editing a symbol with: the parse of the empty string if possible, otherwise a hole.}
Tree emptyTree(Config cfg, Symbol s) = (just(Tree t) := cfg.g.parseAs(s, "")) ? t : hole(s);

@synopsis{Edit a file projectionally. The file is written back whenever the tree is complete (has no holes).}
tuple[void () serve, void () stop] editFile(type[&T<:Tree] grammar, loc file, loc host, Config cfg = defaultConfig(grammar)) {
  Tree initial = exists(file) ? parse(grammar, file) : emptyTree(cfg, grammar.symbol);
  void save(Tree t) {
    if (!hasHoles(t)) {
      writeFile(file, "<t>");
    }
  }
  return serveEditor(cfg, initial, host, title = file.file, onChange = save);
}
