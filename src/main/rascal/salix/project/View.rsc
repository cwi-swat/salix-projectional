@synopsis{Generic Salix projection of Rascal parse trees.}
@description{
Every node of the parse tree is rendered as a (clickable) element, determined only by its production:
* productions become spans containing their children; literals (keywords, operators) are read-only text;
* layout is ignored, white space between tokens is decided by `Config.spaceBetween`;
* lexicals are rendered as their text; holes as `‹Sort›`; error tokens as underlined text;
* lists are inline, separated by their literal separators, or blocks (one element per line,
  indented when nested) if `Config.isBlock` says so.

Nodes are identified by their raw path, i.e. the structural indices from the root.

When analyses are hooked up (see `salix::project::Analysis`), nodes with messages are underlined
(with the messages as tooltip), the definitions and uses related to the selection are highlighted,
and side panels show what is known about the selection, the problems, and the outline.
}
module salix::project::View

import salix::project::Grammar;
import salix::project::Zipper;
import salix::project::Edit;
import salix::project::Analysis;

import salix::HTML;
import salix::Node;
import salix::Core;

import ParseTree;
import util::Maybe;
import List;
import Set;
import String;
import Message;

data Msg
  = keyMsg(str key)
  | clickMsg(list[int] path)
  | pasteMsg(str text)
  | cutMsg()
  | paletteMsg(Production prod)
  ;

/*
 * Custom events (see projectional.js)
 */

Attr onProjKey(Msg(str) f) = event("keydown", handler("projKey", encode(f)));
Attr onProjClick(Msg m) = event("click", handler("projClick", encode(m)));
Attr onProjPaste(Msg(str) f) = event("paste", handler("projPaste", encode(f)));
Attr onProjCut(Msg m) = event("cut", handler("projCut", encode(m)));
Attr onProjCopy(Msg m) = event("copy", handler("projCopy", encode(m)));

alias RCtx = tuple[list[int] sel, str buffer, Ide ide, set[Span] related];

@synopsis{Render the tree of the editor state.}
void renderEd(Config cfg, Ed e, Ide ideInfo = ide(), SelInfo sel = selInfo()) {
  renderTree(cfg, <rawPath(e.focus), e.buffer, ideInfo, sel.related>, current(e), [], false);
}

@synopsis{Classes and attributes showing analysis results on the node at `path`.}
tuple[str, list[Attr]] decoration(RCtx ctx, list[int] path) {
  Ide i = ctx.ide;
  if (!i.active || path notin i.spans) return <"", []>;
  Span s = i.spans[path];
  if (i.paths[s] != path) return <"", []>; // decorate only the outermost node of a chain
  str cls = "";
  list[Attr] attrs = [];
  if (just(str k) := severityAt(i, s)) {
    cls += " diag diag-<k>";
    attrs += [title(intercalate("\n", [ m.msg | Message m <- sort(toList(i.messages[s])) ]))];
  }
  if (s in ctx.related) cls += " related";
  return <cls, attrs>;
}

@synopsis{The text at the left (`first`) or right edge of a tree, used to decide on spacing.}
str edgeText(Tree t, bool first) {
  if (isHoleLike(t) || isLexical(t) || isLiteral(t)) return yieldWithHoles(t);
  list[Tree] as = [ a | Tree a <- argsOf(t), !isLayout(a) ];
  if (as == []) return "";
  return edgeText(first ? as[0] : as[-1], first);
}

str litClass(str x) = /^[a-zA-Z_]/ := x ? "kw" : "op";

str sortClass(Symbol s) = "sort-<escapeClass(symName(s))>";

str escapeClass(str s) = visit (s) { case /[^a-zA-Z0-9_\-]/ => "_" };

void space(Config cfg, str prev, str next) {
  if (prev != "" && next != "" && cfg.spaceBetween(cfg, prev, next)) {
    text(" ");
  }
}

void caret() = span(class("caret"));

void renderTree(Config cfg, RCtx ctx, Tree t, list[int] path, bool nested) {
  bool isSel = path == ctx.sel;
  str sel = isSel ? " sel" : "";
  list[Attr] common = [onProjClick(clickMsg(path))] + (isSel ? [attribute("data-text", yieldWithHoles(t))] : []);
  str extra = cfg.nodeClass(cfg, t);
  if (extra != "") extra = " " + extra;
  <dcls, dattrs> = decoration(ctx, path);
  extra += dcls;
  common += dattrs;

  if (isHoleLike(t) || isEmptyContainer(t)) {
    str kind = isErrorToken(t) ? "error" : (isHole(t) ? "hole" : "list empty");
    if (isSel && ctx.buffer != "") {
      span(class("node hole buffer sel"), common, () { text(ctx.buffer); caret(); });
    }
    else if (isErrorToken(t)) {
      span(class("node error<sel><extra>"), common, yieldWithHoles(t));
    }
    else {
      span(class("node <kind> <sortClass(sortOf(t))><sel><extra>"), common, "‹<symName(sortOf(t))>›");
    }
    return;
  }

  if (isLexical(t)) {
    span(class("node lex lex-<escapeClass(symName(sortOf(t)))><sel><extra>"), common, "<t>");
  }
  else if (appl(regular(Symbol r), list[Tree] as) := t, isListSym(r), cfg.isBlock(cfg, r)) {
    div(class("node list block<nested ? " indent" : ""> <sortClass(r)><sel><extra>"), common, () {
      int i = 0;
      for (Tree a <- as, isStructural(a)) {
        div(class("line"), () {
          renderTree(cfg, ctx, a, path + [i], true);
        });
        i += 1;
      }
    });
  }
  else if (appl(Production p, list[Tree] as) := t) {
    str cls = (regular(Symbol r) := p) ? "list <sortClass(r)>" : "prod-<escapeClass(prodLabel(p))> <sortClass(prodSort(p))>";
    bool nested2 = nested || !isChainProd(p);
    span(class("node <cls><sel><extra>"), common, () {
      int i = 0;
      str prev = "";
      for (Tree a <- as, !isLayout(a)) {
        if (isLiteral(a)) {
          str x = "<a>";
          space(cfg, prev, x);
          span(class("lit <litClass(x)>"), x);
          prev = x;
        }
        else if (isStructural(a)) {
          space(cfg, prev, edgeText(a, true));
          renderTree(cfg, ctx, a, path + [i], nested2);
          prev = edgeText(a, false);
          i += 1;
        }
      }
    });
  }
  else {
    span(class("node<sel>"), common, yieldWithHoles(t));
  }

  if (isSel && ctx.buffer != "") {
    text(" ");
    span(class("buffer"), () { text(ctx.buffer); caret(); });
  }
}

/*
 * Side panel: what can be inserted here
 */

list[Production] sortedProds(set[Production] ps)
  = sort(toList(ps), bool (Production a, Production b) { return prodSyntax(a) < prodSyntax(b); });

@synopsis{Productions that can be inserted at a non-placeholder selection, taking it as first child.}
set[Production] wrappers(Config cfg, Focus f) {
  Symbol slot = slotSort(f);
  return { p | Symbol s <- cfg.g.prods, Production p <- cfg.g.prods[s], !isChainProd(p),
               fitsSort(cfg.g, slot, prodSort(p)),
               [Symbol first, *_] := [ x | x <- nonLayout(p), !isLitSym(x) ],
               fitsSort(cfg.g, strip(first), sortOf(f.sel)) };
}

void palette(Config cfg, Ed e) {
  Focus f = e.focus;
  Symbol slot = slotSort(f);
  div(class("proj-palette"), () {
    if (atPlaceholder(f)) {
      h2("Insert ‹<symName(slot)>›");
      for (Symbol t <- sort(toList(tokenSorts(cfg.g, slot)))) {
        div(class("hint"), "type a <symName(t)>");
      }
      for (Production p <- sortedProds(fillers(cfg.g, slot))) {
        button(onClick(paletteMsg(p)), title(prodLabel(p)), prodSyntax(p));
      }
    }
    else {
      h2("Wrap ‹<symName(sortOf(f.sel))>›");
      for (Production p <- sortedProds(wrappers(cfg, f))) {
        button(onClick(paletteMsg(p)), title(prodLabel(p)), prodSyntax(p));
      }
    }
  });
}

void keyHelp(bool analysis = false) {
  div(class("proj-keys"), () {
    h2("Keys");
    for (<str k, str d> <- [
        <"type", "enter tokens, as text">,
        <"Tab / ⇧Tab", "next / previous hole">,
        <"← →", "previous / next sibling">,
        <"↑ ↓", "parent / first child">,
        <"⌥← ⌥→", "previous / next node">,
        <"Enter", "new list element">,
        <"⌫", "delete backwards">,
        <"Del", "delete selection">,
        <"⌥↑", "promote selection">,
        <"Esc", "clear buffer">,
        <"Home", "select all">,
        <"⌘Z / ⌘⇧Z", "undo / redo">,
        <"⌘C ⌘X ⌘V", "copy, cut, paste text">]
        + (analysis ? [<"F12", "go to definition">, <"F8 / ⇧F8", "next / previous problem">] : [])) {
      div(() { kbd(k); text(" <d>"); });
    }
  });
}

/*
 * Header and bottom panels
 */

list[str] breadcrumbs(Focus f) {
  list[str] result = [];
  while (true) {
    Tree t = f.sel;
    str l = (appl(Production p, _) := t && prodLabel(p) != "") ? prodLabel(p) : symName(sortOf(t));
    result = [l] + result;
    if (canonTopmost(f)) break;
    f = goUp(f);
  }
  return result;
}

void header(str title, Ed e) {
  div(class("proj-header"), () {
    h1(title);
    div(class("proj-crumbs"), () {
      for (str c <- breadcrumbs(e.focus)) span(c);
    });
    if (e.msg != "") span(class("proj-msg"), e.msg);
  });
}

void bottom(Config cfg, Ed e, Ide ideInfo = ide()) {
  Tree t = current(e);
  str src = yieldWithHoles(t);
  div(class("proj-bottom"), () {
    if (ideInfo.active) problemsPanel(ideInfo);
    div(() {
      div(class("proj-status"), () {
        text("Text ");
        if (hasHoles(t)) {
          int n = size([ 1 | /appl(skipped(_), _) := t ]);
          span(class("bad"), "· <n> hole<n == 1 ? "" : "s"> or error<n == 1 ? "" : "s">");
        }
        else if (just(_) := cfg.g.parseAs(sortOf(t), src)) {
          span(class("ok"), "· complete, parses as <symName(sortOf(t))>");
        }
        else {
          span(class("bad"), "· does not reparse");
        }
      });
      pre(src);
    });
    div(() {
      div(class("proj-status"), "Parse tree (abstracted)");
      pre(shape(t));
    });
  });
}

/*
 * Analysis panels
 */

str snippet(Ide i, list[int] path) {
  str x = yieldWithHoles(nodeAt(i, path));
  return size(x) > 40 ? x[..37] + "..." : x;
}

str position(Ide i, list[int] path) {
  Tree n = nodeAt(i, path);
  return n.src? ? "<n.src.begin.line>:<n.src.begin.column + 1>" : "";
}

void messageLine(Message m) {
  div(class("msg msg-<severity(m)>"), () {
    span(class("sev"), severity(m));
    text(" <m.msg>");
  });
}

void gotoButton(Ide i, Span s, str label) {
  if (s in i.paths) {
    list[int] p = i.paths[s];
    button(onClick(clickMsg(p)), title(position(i, p)), () {
      text(label);
      code(snippet(i, p));
    });
  }
}

void infoPanel(Ide i, SelInfo sel) {
  div(class("proj-info"), () {
    h2("Selection");
    for (Message m <- sel.messages) messageLine(m);
    for (str h <- sort(toList(sel.hovers))) pre(class("hover"), h);
    for (Span d <- sort(toList(sel.definitions))) gotoButton(i, d, "definition (F12) ");
    for (Span r <- sort(toList(sel.references))) gotoButton(i, r, "use ");
    if (sel.messages == [] && sel.hovers == {} && sel.definitions == {} && sel.references == {}) {
      div(class("hint"), "no information");
    }
  });
}

void problemsPanel(Ide i) {
  list[list[int]] ps = problemPaths(i);
  int n = size(i.messages) + size(i.unplaced);
  div(class("proj-problems"), () {
    div(class("proj-status"), () {
      text("Problems ");
      if (n == 0) span(class("ok"), "· none");
      else span(class("bad"), "· <n> (F8 / ⇧F8)");
    });
    div(class("list"), () {
      for (list[int] p <- ps, Message m <- sort(toList(i.messages[i.spans[p]]))) {
        div(class("problem msg-<severity(m)>"), onClick(clickMsg(p)), () {
          span(class("pos"), position(i, p));
          span(class("sev"), severity(m));
          text(" <m.msg> ");
          code(snippet(i, p));
        });
      }
      for (Message m <- i.unplaced) {
        div(class("problem msg-<severity(m)>"), () {
          span(class("sev"), severity(m));
          text(" <m.msg>");
        });
      }
    });
  });
}

void outlinePanel(Ide i) {
  void items(list[OutlineItem] its) {
    ul(() {
      for (OutlineItem oi <- its) {
        li(() {
          if (just(Span s) := oi.at, s in i.paths) {
            button(class("outline-<oi.kind>"), onClick(clickMsg(i.paths[s])), oi.name);
          }
          else {
            span(class("outline-<oi.kind>"), oi.name);
          }
          if (oi.detail != "") small(" <oi.detail>");
          if (oi.children != []) items(oi.children);
        });
      }
    });
  }
  div(class("proj-outline"), () {
    h2("Outline");
    items(i.outline);
  });
}

void editorView(Config cfg, str title, Ed e, Ide ideInfo = ide(), SelInfo sel = selInfo()) {
  div(class("proj<ideInfo.active ? " with-analysis" : "">"), () {
    header(title, e);
    div(class("proj-editor"), tabindex(0),
        onProjKey(keyMsg), onProjPaste(pasteMsg), onProjCut(cutMsg()), onProjCopy(cutMsg()), () {
      renderEd(cfg, e, ideInfo = ideInfo, sel = sel);
    });
    div(class("proj-side"), () {
      if (ideInfo.active) infoPanel(ideInfo, sel);
      palette(cfg, e);
      if (ideInfo.outline != []) outlinePanel(ideInfo);
      keyHelp(analysis = ideInfo.active);
    });
    bottom(cfg, e, ideInfo = ideInfo);
  });
}
