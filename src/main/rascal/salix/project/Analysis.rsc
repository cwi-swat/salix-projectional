@synopsis{Hooking up language analyses (type checkers, name resolvers, outliners, ...) to projectional editors.}
@description{
Analyses are given as the `LanguageService`s of Rascal's language-parametric LSP support
(`util::LanguageServer`), so the services written for a textual IDE can be reused as is:

* `analysis` and `build` produce a `Summary`: messages (errors, warnings), hovers or documentation,
  definitions, references;
* `documentSymbol` produces the outline;
* `hover`, `definition` and `references` are asked about the selection (as an LSP `Focus`).

Other services are ignored. `checker`, `resolver`, `documenter` and `outliner` build services from
plain functions.

The edited tree changes all the time and has no source locations, while analyses report locations.
So before analysis, every node gets a synthetic `src` location in a virtual source text (the yield,
with holes shown as `‹Sort›`). Reported locations are mapped back to the node with exactly that
location (the outermost one, if a chain of nodes shares it), or else to the smallest node that
encloses it. Locations elsewhere (other files) are kept, but not placed in the tree.

Analyses run on incomplete trees: patterns over holes simply do not match. Exceptions are
caught and reported as messages.
}
module salix::project::Analysis

import salix::project::Grammar;

import util::LanguageServer;
import ParseTree;
import Message;
import util::Maybe;
import List;
import Set;
import Map;
import Node;
import String;

@synopsis{The analyses of a language, as LSP language services.}
alias Services = set[LanguageService];

@synopsis{A node of the edited tree, identified by its (offset, length) in the virtual source text.}
alias Span = tuple[int off, int len];

data OutlineItem = item(str name, str kind, str detail, Maybe[Span] at, list[OutlineItem] children);

@synopsis{What the analyses found, with all locations mapped to spans.}
data Ide = ide(
  Tree annotated = char(0),            // the tree with synthetic source locations
  loc origin = |unknown:///|,
  map[list[int], Span] spans = (),     // raw path to span
  map[Span, list[int]] paths = (),     // span to raw path of the outermost node with that span
  rel[Span, Message] messages = {},
  list[Message] unplaced = [],         // messages about other files, or failing analyses
  rel[Span, str] hovers = {},
  rel[Span, Span] definitions = {},    // use to definition
  rel[Span, Span] references = {},     // definition to use
  set[loc] external = {},              // definitions in other files
  list[OutlineItem] outline = [],
  bool active = false                  // were there any services?
);

@synopsis{What is known about the selected node.}
data SelInfo = selInfo(
  list[Message] messages = [],
  set[str] hovers = {},
  set[Span] definitions = {},
  set[Span] references = {},
  set[Span] related = {}               // definitions, and all uses of those
);

/*
 * Building services from plain functions
 */

@synopsis{A type checker: messages about the tree.}
LanguageService checker(set[Message] (Tree) check)
  = analysis(Summary (loc origin, Tree t) { return summary(origin, messages = { <m.at, m> | Message m <- check(t) }); });

@synopsis{A name resolver: uses to definitions.}
LanguageService resolver(rel[loc use, loc def] (Tree) resolve)
  = analysis(Summary (loc origin, Tree t) { return summary(origin, definitions = resolve(t)); });

@synopsis{Documentation shown when a node is selected (types of expressions, ...).}
LanguageService documenter(rel[loc, str] (Tree) doc)
  = analysis(Summary (loc origin, Tree t) { return summary(origin, documentation = doc(t)); });

@synopsis{An outline.}
LanguageService outliner(list[DocumentSymbol] (Tree) outline) = documentSymbol(outline);

/*
 * Synthetic source locations
 */

alias Pos = tuple[int off, int line, int col];

Pos advance(Pos p, str s) {
  for (int c <- chars(s)) {
    if (c == 10) {
      p.line += 1;
      p.col = 0;
    }
    else {
      p.col += 1;
    }
  }
  p.off += size(s);
  return p;
}

loc locBetween(loc origin, Pos from, Pos to) = origin(from.off, to.off - from.off, <from.line, from.col>, <to.line, to.col>);

@synopsis{Give every node (but literals and layout) a `src` location in the yield of `t`.}
Tree annotate(Tree t, loc origin) = annotate(t, origin, <0, 1, 0>)[0];

tuple[Tree, Pos] annotate(Tree t, loc origin, Pos p) {
  if (char(_) := t) return <t, advance(p, yieldWithHoles(t))>;
  if (isLiteral(t) || isLayout(t)) return <t, advance(p, yieldWithHoles(t))>;
  if (isHoleLike(t) || isLexical(t)) {
    Pos q = advance(p, yieldWithHoles(t));
    return <t[src = locBetween(origin, p, q)], q>;
  }
  if (appl(Production prod, list[Tree] as) := t) {
    list[Tree] bs = [];
    Pos q = p;
    for (Tree a <- as) {
      tuple[Tree, Pos] r = annotate(a, origin, q);
      q = r[1];
      bs += [r[0]];
    }
    return <appl(prod, bs, src = locBetween(origin, p, q)), q>;
  }
  return <t, advance(p, "<t>")>;
}

Span spanOf(loc l) = <l.offset, l.length>;

@synopsis{The span of each node, by raw path.}
map[list[int], Span] spansOf(Tree t) {
  map[list[int], Span] result = ();
  void walk(Tree n, list[int] path) {
    if (n.src?) result[path] = spanOf(n.src);
    int i = 0;
    for (Tree k <- kids(n)) {
      walk(k, path + [i]);
      i += 1;
    }
  }
  walk(t, []);
  return result;
}

@synopsis{The span of the node at (exactly) location `l`, or of the smallest node enclosing it.}
Maybe[Span] place(Ide i, loc l) {
  if (!l.offset? || l.top != i.origin.top) return nothing();
  Span s = spanOf(l);
  if (s in i.paths) return just(s);
  list[Span] encl = [ x | Span x <- i.paths, x.off <= s.off, x.off + x.len >= s.off + s.len ];
  if (encl == []) return nothing();
  return just(sort(encl, bool (Span a, Span b) { return a.len < b.len; })[0]);
}

/*
 * Running the services
 */

@synopsis{Run the analyses on the tree.}
Ide analyze(Services services, Tree t, loc origin = |projectional:///editor|, bool atHoles = true) {
  if (services == {}) return ide();
  Tree a = annotate(t, origin);
  map[list[int], Span] spans = spansOf(a);
  map[Span, list[int]] paths = ();
  for (list[int] p <- spans, spans[p] notin paths || size(p) < size(paths[spans[p]])) {
    paths[spans[p]] = p;
  }
  Ide i = ide(annotated = a, origin = origin, spans = spans, paths = paths, active = true);

  void report(Message m, loc at) {
    if (just(Span s) := place(i, at)) {
      if (!atHoles && isHoleLike(nodeAt(i, i.paths[s]))) return;
      i.messages += {<s, m>};
    }
    else {
      i.unplaced += [m];
    }
  }
  void failed(str what, value x) {
    i.unplaced += [error("<what> failed: <x>", origin)];
  }
  void addSummary(Summary sm) {
    for (<loc l, Message m> <- sm.messages) report(m, l);
    for (<loc l, str h> <- sm.hovers, just(Span s) := place(i, l)) i.hovers += {<s, h>};
    for (<loc u, loc d> <- sm.definitions, just(Span su) := place(i, u)) {
      if (just(Span sd) := place(i, d)) {
        i.definitions += {<su, sd>};
      }
      else {
        i.external += {d};
      }
    }
    for (<loc d, loc u> <- sm.references, just(Span sd) := place(i, d), just(Span su) := place(i, u)) {
      i.references += {<sd, su>};
    }
  }

  for (LanguageService svc <- services) {
    try {
      switch (svc) {
        case analysis(Summary (loc, Tree) f): addSummary(f(origin, a));
        case build(Summary (loc, Tree) f): addSummary(f(origin, a));
        case documentSymbol(list[DocumentSymbol] (Tree) f): i.outline += [ outlineItem(i, d) | DocumentSymbol d <- f(a) ];
      }
    }
    catch value x: failed(getName(svc), x);
  }
  i.references += i.definitions<1, 0>;
  return i;
}

OutlineItem outlineItem(Ide i, DocumentSymbol d)
  = item(d.name, getName(d.kind), d.detail, place(i, d.selection), [ outlineItem(i, c) | DocumentSymbol c <- d.children ]);

@synopsis{The (annotated) node at a raw path.}
Tree nodeAt(Ide i, list[int] path) = ( i.annotated | kids(it)[n] | int n <- path );

@synopsis{The LSP focus of a raw path: the node and all its ancestors, innermost first.}
list[Tree] lspFocus(Ide i, list[int] path) {
  list[Tree] result = [i.annotated];
  for (int n <- path) {
    result = [kids(result[0])[n]] + result;
  }
  return result;
}

@synopsis{What the analyses know about the node at a raw path.}
SelInfo selectionInfo(Services services, Ide i, list[int] path) {
  if (!i.active || path notin i.spans) return selInfo();
  Span s = i.spans[path];
  SelInfo r = selInfo(
    messages = sort(toList(i.messages[s])),
    hovers = i.hovers[s],
    definitions = i.definitions[s],
    references = i.references[s]);

  list[Tree] focus = lspFocus(i, path);
  set[Span] placed(set[loc] ls) = { x | loc l <- ls, just(Span x) := place(i, l) };
  for (LanguageService svc <- services) {
    try {
      switch (svc) {
        case hover(set[str] (list[Tree]) f): r.hovers += f(focus);
        case definition(set[loc] (list[Tree]) f): r.definitions += placed(f(focus));
        case references(set[loc] (list[Tree]) f): r.references += placed(f(focus));
      }
    }
    catch value x: r.messages += [error("<getName(svc)> failed: <x>", i.origin)];
  }
  r.related = r.definitions + r.references + i.references[r.definitions];
  return r;
}

@synopsis{The raw paths of the nodes with problems, in text order.}
list[list[int]] problemPaths(Ide i)
  = [ i.paths[s] | Span s <- sort(toList(i.messages<0>), bool (Span a, Span b) { return a.off < b.off || (a.off == b.off && a.len > b.len); }) ];

str severity(Message m) = getName(m);

@synopsis{The most severe message kind at a span, if any.}
Maybe[str] severityAt(Ide i, Span s) {
  set[str] ks = { severity(m) | Message m <- i.messages[s] };
  for (str k <- ["error", "warning", "info"], k in ks) return just(k);
  return nothing();
}

/*
 * Navigation by analysis results
 */

data IdeOp
  = gotoDefinition()
  | nextProblem()
  | prevProblem()
  ;

@synopsis{Default keys: F12 goes to the definition, F8 and shift-F8 to the next and previous problem.}
Maybe[IdeOp] defaultIdeKeymap(str key) {
  switch (key) {
    case "F12": return just(gotoDefinition());
    case "F8": return just(nextProblem());
    case "S-F8": return just(prevProblem());
  }
  return nothing();
}

@synopsis{The raw path to select for `op`, if any, given the path of the current selection.}
Maybe[list[int]] ideTarget(IdeOp op, Ide i, SelInfo s, list[int] cur) {
  switch (op) {
    case gotoDefinition(): {
      for (Span d <- sort(toList(s.definitions)), d in i.paths) return just(i.paths[d]);
    }
    case nextProblem(): {
      list[list[int]] ps = problemPaths(i);
      if (ps == []) return nothing();
      int here = (cur in i.spans) ? i.spans[cur].off : -1;
      for (list[int] p <- ps, i.spans[p].off > here) return just(p);
      return just(ps[0]);
    }
    case prevProblem(): {
      list[list[int]] ps = reverse(problemPaths(i));
      if (ps == []) return nothing();
      int here = (cur in i.spans) ? i.spans[cur].off : 1000000000;
      for (list[int] p <- ps, i.spans[p].off < here) return just(p);
      return just(ps[0]);
    }
  }
  return nothing();
}
