@synopsis{Modeless structure editing operations (Sufrin & de Moor, §4–7) over Rascal parse trees.}
@description{
The editor state `Ed` is a `Focus` (a tree with a selection), a token buffer
holding the characters typed so far, and a message for the user.

User interface events are mapped to `EditOp`s by a configurable keymap. Each
`EditOp` is interpreted by `apply`, which can be customized in the `Config`:

* `custom` intercepts any operation before the default interpretation;
* `postEdit` sees (and may veto or transform) the result of every operation;
* typed tokens are interpreted by two configurable lists of _token rules_:
  `placeholderRules` when the selection is a placeholder, and `nodeRules` otherwise.
  The default rules implement the design of the paper:
  - templates for productions that start with a literal (`"if" ...`), and lexical
    tokens (identifiers, numbers), are inserted at holes (§4);
  - after inserting a template, the selection moves to its first placeholder (`enter`, §5);
  - infix and postfix operators are inserted _losslessly_ above the selection after
    _reducing_ it using operator precedence and associativity (`entry`, §6);
  - typing a literal that the grammar expects next (a closing bracket, `then`, `;`, a
    list separator) moves past it; this generalizes the bracket partitions of §7,
    since every production that ends in a literal acts as a bracket.
* flags such as `usePrecedence`, `lossless` and `advanceAfterAtom` select between the
  successive designs of the paper.
}
module salix::project::Edit

import salix::project::Grammar;
import salix::project::Zipper;
import ParseTree;
import util::Maybe;
import List;
import String;
import Set;
import Node;

alias Ed = tuple[Focus focus, str buffer, str msg];

@synopsis{The initial editor state. Source locations are removed: they are invalidated by editing.}
Ed initEd(Tree t) = <canon(root(unsetRec(t))), "", "">;

Tree current(Ed e) = host(e.focus);

data EditOp
  = typeChar(str c)            // a typed character, accumulated into tokens
  | commitBuffer()             // interpret the token buffer now
  | enterToken(str w)          // interpret a whole token
  | newElement()               // commit, or start a new list element (e.g. a new statement)
  | backspace()
  | deleteSel()
  | promoteSel()
  | moveLeft() | moveRight() | moveUp() | moveDown()
  | nextNode() | prevNode()
  | nextPlaceholder() | prevPlaceholder()
  | selectRoot()
  | selectPath(list[int] path)
  | insertProd(Production prod)
  | pasteText(str text)
  | cutSel()
  | escape()
  | undo() | redo()            // interpreted by the application (history)
  ;

data Config(
    // UI -> edit operations
    Maybe[EditOp] (str) keymap = defaultKeymap,

    // edit operations -> tree updates
    list[Maybe[Ed] (Config, str, Ed)] placeholderRules = [consumeRule, prefixRule, jumpRule, lexicalRule, leadingRule, infixAtHoleRule],
    list[Maybe[Ed] (Config, str, Ed)] nodeRules = [infixRule, jumpRule, advanceRule, appendRule, wrapRule],
    bool usePrecedence = true,        // §6: reduce before inserting infix operators
    bool lossless = true,             // §4: insertion at a non-hole keeps the selection as first child
    bool advanceAfterAtom = false,    // §5: move to the next hole after entering an atom
    bool lenientTokens = true,        // keep tokens that do not fit as error tokens instead of refusing them
    bool eagerOperators = true,       // commit operator tokens as soon as they are unambiguous
    bool (Config, Production, Production) producable = defaultProducable,
    Tree (Config, Production) template = defaultTemplate,
    Maybe[Ed] (Config, EditOp, Ed) custom = noCustom,
    Ed (Config, EditOp, Ed, Ed) postEdit = noPostEdit,
    bool (Config, Tree) readonly = noReadonly,

    // rendering
    bool (Config, Symbol) isBlock = defaultIsBlock,
    bool (Config, str, str) spaceBetween = defaultSpaceBetween,
    str (Config, Tree) nodeClass = noNodeClass
  )
  = config(GrammarInfo g);

Config defaultConfig(type[Tree] grammar) = config(analyze(grammar));

/*
 * Defaults for the configurable hooks
 */

Maybe[EditOp] defaultKeymap(str key) {
  switch (key) {
    case "Enter": return just(newElement());
    case "Tab": return just(nextPlaceholder());
    case "S-Tab": return just(prevPlaceholder());
    case "ArrowLeft": return just(moveLeft());
    case "ArrowRight": return just(moveRight());
    case "ArrowUp": return just(moveUp());
    case "ArrowDown": return just(moveDown());
    case "M-ArrowRight": return just(nextNode());
    case "M-ArrowLeft": return just(prevNode());
    case "M-ArrowUp": return just(promoteSel());
    case "C-ArrowUp": return just(promoteSel());
    case "Backspace": return just(backspace());
    case "Delete": return just(deleteSel());
    case "Escape": return just(escape());
    case "Home": return just(selectRoot());
    case "C-z": return just(undo());
    case "C-Z": return just(redo());
    case "C-y": return just(redo());
  }
  if (size(key) == 1) return just(typeChar(key));
  return nothing();
}

@synopsis{§6: can a node of production `new` take a `parent` node as its first child?}
bool defaultProducable(Config cfg, Production new, Production parent) {
  if (prodSort(new) != prodSort(parent)) return false;
  int pn = precOf(cfg.g, new);
  int pp = precOf(cfg.g, parent);
  return pp > pn || (pp == pn && <parent, new> in cfg.g.leftAssoc);
}

Tree defaultTemplate(Config cfg, Production p) = template(cfg.g, p);

Maybe[Ed] noCustom(Config _, EditOp _, Ed _) = nothing();

Ed noPostEdit(Config _, EditOp _, Ed _, Ed new) = new;

bool noReadonly(Config _, Tree _) = false;

str noNodeClass(Config _, Tree _) = "";

@synopsis{Lists without literal separators of non-lexical elements (e.g. statements) are laid out vertically.}
bool defaultIsBlock(Config _, Symbol s) = isListSym(s) && sepLits(s) == [] && !isLexSym(elemSym(s));

@synopsis{No space inside brackets, before punctuation, and between a name and a call's opening bracket.}
bool defaultSpaceBetween(Config cfg, str prev, str next) {
  if (prev in {"(", "[", "{"} || next in {")", "]", "}", ",", ";", ":"}) return false;
  if (next in {"(", "["} && /[a-zA-Z0-9_]$/ := prev && prev notin cfg.g.literals) return false;
  return true;
}

/*
 * Interpreting edit operations
 */

Ed apply(Config cfg, EditOp op, Ed e) {
  Ed old = e;
  e.msg = "";
  Ed new = (just(Ed r) := cfg.custom(cfg, op, e)) ? r : defaultApply(cfg, op, e);
  return cfg.postEdit(cfg, op, old, new);
}

Ed defaultApply(Config cfg, EditOp op, Ed e) {
  switch (op) {
    case typeChar(str c): return typeCharOp(cfg, c, e);
    case commitBuffer(): return commit(cfg, e, true);
    case enterToken(str w): {
      e = commit(cfg, e, true);
      return enterOrReport(cfg, w, e);
    }
    case newElement(): return newElementOp(cfg, e);
    case backspace(): return backspaceOp(cfg, e);
    case deleteSel(): return deleteOp(cfg, e);
    case cutSel(): return deleteOp(cfg, commit(cfg, e, false));
    case promoteSel(): return nav(cfg, e, Focus(Focus f) { return promote(cfg.g, f); });
    case moveLeft(): return nav(cfg, e, goLeft);
    case moveRight(): return nav(cfg, e, goRight);
    case moveUp(): return nav(cfg, e, goUp);
    case moveDown(): return nav(cfg, e, goDown);
    case nextNode(): return nav(cfg, e, next);
    case prevNode(): return nav(cfg, e, prev);
    case nextPlaceholder(): return nav(cfg, e, nextPlaceholderWrap);
    case prevPlaceholder(): return nav(cfg, e, prevPlaceholderWrap);
    case selectRoot(): return nav(cfg, e, Focus(Focus f) { return canon(root(host(f))); });
    case selectPath(list[int] p): return nav(cfg, e, Focus(Focus f) { return canon(focusAt(host(f), p)); });
    case insertProd(Production p): return insertProdOp(cfg, p, commit(cfg, e, false));
    case pasteText(str s): return pasteOp(cfg, s, commit(cfg, e, true));
    case escape(): return <e.focus, "", "">;
  }
  return e;
}

Ed nav(Config cfg, Ed e, Focus(Focus) move) {
  e = commit(cfg, e, false);
  e.focus = move(e.focus);
  return e;
}

Focus nextPlaceholderWrap(Focus f) {
  Focus n = nextSuchThat(atPlaceholder, f);
  if (n != f) return n;
  Focus r = canon(root(host(f)));
  Focus w = firstPlaceholderWithin(r);
  return atPlaceholder(w) ? w : f;
}

Focus prevPlaceholderWrap(Focus f) = prevSuchThat(atPlaceholder, f);

/*
 * The token buffer: characters are accumulated into tokens
 */

@synopsis{Is `s` (a prefix of) a token: a literal or a lexical of the grammar?}
bool viable(Config cfg, str s) = any(str l <- cfg.g.literals, startsWith(l, s)) || isLexToken(cfg, s);

bool isLexToken(Config cfg, str s) = any(Symbol t <- cfg.g.tokens, just(_) := cfg.g.parseAs(t, s));

bool complete(Config cfg, str s) = s in cfg.g.literals || isLexToken(cfg, s);

@synopsis{Operators (non-alphanumeric literals) that cannot be extended can be entered immediately.}
bool eager(Config cfg, str s)
  = cfg.eagerOperators && s in cfg.g.literals && /[a-zA-Z0-9_]/ !:= s
  && !any(str l <- cfg.g.literals, l != s, startsWith(l, s))
  && !isLexToken(cfg, s);

@synopsis{Is the buffer an unfinished delimited token, like a string without its closing quote?}
bool inDelimited(Config cfg, str buf)
  = buf != "" && any(str d <- cfg.g.delimiters, startsWith(buf, d)) && !complete(cfg, buf);

@synopsis{Characters are accumulated in the buffer as long as it can still become a token.
When the next character cannot extend it, the buffer is committed and the character starts a new token.}
Ed typeCharOp(Config cfg, str c, Ed e) {
  if (inDelimited(cfg, e.buffer)) {
    e.buffer += c;
    return e;
  }
  if (/^\s$/ := c) {
    return commit(cfg, e, true);
  }
  str b = e.buffer + c;
  if (e.buffer == "" || viable(cfg, b)) {
    e.buffer = b;
    return eager(cfg, b) ? commit(cfg, e, true) : e;
  }
  Ed e2 = commit(cfg, e, true);
  if (e2.buffer == "") {
    return typeCharOp(cfg, c, e2);
  }
  e2.buffer = b;
  return e2;
}

@synopsis{Interpret the buffer as a token. If it does not fit, it is kept as an error token
at a placeholder (when `lenientTokens`), kept in the buffer (when `keep`), or dropped.}
Ed commit(Config cfg, Ed e, bool keep) {
  if (e.buffer == "") return e;
  str w = e.buffer;
  e.buffer = "";
  if (just(Ed r) := enterTokenRules(cfg, w, e)) {
    return r;
  }
  if (cfg.lenientTokens && atPlaceholder(e.focus)) {
    e.focus = replace(errorToken(slotSort(e.focus), w), e.focus);
    e.msg = "‘<w>’ does not fit a <symName(slotSort(e.focus))> here";
    return e;
  }
  if (keep) {
    e.buffer = w;
    e.msg = "‘<w>’ cannot be entered here";
  }
  else {
    e.msg = "discarded ‘<w>’";
  }
  return e;
}

Ed enterOrReport(Config cfg, str w, Ed e) {
  if (just(Ed r) := enterTokenRules(cfg, w, e)) return r;
  e.msg = "‘<w>’ cannot be entered here";
  return e;
}

Maybe[Ed] enterTokenRules(Config cfg, str w, Ed e) {
  for (Maybe[Ed] (Config, str, Ed) rule <- (atPlaceholder(e.focus) ? cfg.placeholderRules : cfg.nodeRules)) {
    if (just(Ed r) := rule(cfg, w, e)) {
      return just(r);
    }
  }
  return nothing();
}

/*
 * Token rules at placeholders
 */

bool litMatches(Tree t, str w) {
  if (appl(prod(lit(str x), _, _), _) := t) return x == w;
  if (appl(prod(cilit(str x), _, _), _) := t) return toLowerCase(x) == toLowerCase(w);
  return false;
}

@synopsis{A literal that was skipped by `enter` is consumed when typed anyway: typing `if x then`
after the template for `if` moved the selection past `then` already.}
Maybe[Ed] consumeRule(Config _, str w, Ed e) {
  Focus f = e.focus;
  if (topmost(f)) return nothing();
  list[Tree] before = [ t | Tree t <- f.path[0].left, !isLayout(t) ];
  // a leading literal is not consumed: typing `((` must nest brackets
  if (size(before) > 1, litMatches(before[-1], w)) {
    return just(e);
  }
  return nothing();
}

int chainLength(Config cfg, Symbol slot, Symbol s) = (just(list[ChainStep] st) := chainPath(cfg.g, slot, s)) ? size(st) : 1000;

@synopsis{Order candidate productions: shortest chain first, then shortest production.}
bool lessProd(Config cfg, Symbol slot, Production a, Production b) {
  int ca = chainLength(cfg, slot, prodSort(a));
  int cb = chainLength(cfg, slot, prodSort(b));
  if (ca != cb) return ca < cb;
  if (size(a.symbols) != size(b.symbols)) return size(a.symbols) < size(b.symbols);
  return prodSyntax(a) < prodSyntax(b);
}

@synopsis{§4: insert the template of a production starting with literal `w`, then move to its first hole (§5).}
Maybe[Ed] prefixRule(Config cfg, str w, Ed e) {
  Symbol slot = slotSort(e.focus);
  list[Production] ps = sort([ p | Production p <- cfg.g.prefixProds[w] ? {}, fitsSort(cfg.g, slot, prodSort(p)) ],
    bool (Production a, Production b) { return lessProd(cfg, slot, a, b); });
  for (Production p <- ps, just(Tree t) := fitInto(cfg.g, slot, cfg.template(cfg, p))) {
    Focus f = canon(replace(t, e.focus));
    e.focus = firstPlaceholderWithin(f);
    return just(e);
  }
  return nothing();
}

@synopsis{Enter a lexical token (identifier, number, ...) at a placeholder.}
Maybe[Ed] lexicalRule(Config cfg, str w, Ed e) {
  Symbol slot = slotSort(e.focus);
  if (just(<Tree t, list[int] p>) := lexicalSeed(cfg, slot, w)) {
    e.focus = afterAtom(cfg, descend(replace(t, e.focus), p));
    return just(e);
  }
  return nothing();
}

alias Seed = tuple[Tree tree, list[int] path];

Maybe[Seed] lexicalSeed(Config cfg, Symbol slot, str w) {
  // First parse the token as a sort that fits the slot, so the grammar's disambiguation decides
  // (e.g. `true` is a `Bool` and not an `Id` when `var: Id \ "true"` rejects it).
  list[Symbol] sorts = sort([ s | Symbol s <- chainReach(cfg.g, slot), sort(_) := s || \parameterized-sort(_, _) := s ],
    bool (Symbol a, Symbol b) { return chainLength(cfg, slot, a) < chainLength(cfg, slot, b); });
  for (Symbol s <- sorts, just(Tree t) := cfg.g.parseAs(s, w), isTokenTree(t), just(list[ChainStep] steps) := chainPath(cfg.g, slot, sortOf(t))) {
    return just(<wrapChain(cfg.g, steps, t), [ 0 | _ <- steps ]>);
  }
  list[Symbol] ts = sort(toList(tokenSorts(cfg.g, slot)),
    bool (Symbol a, Symbol b) { return chainLength(cfg, slot, a) < chainLength(cfg, slot, b); });
  for (Symbol ts0 <- ts, just(Tree lt) := cfg.g.parseAs(ts0, w), just(list[ChainStep] steps) := chainPath(cfg.g, slot, ts0)) {
    return just(<wrapChain(cfg.g, steps, lt), [ 0 | _ <- steps ]>);
  }
  return nothing();
}

@synopsis{A single token: (chains around) a lexical or a production of only literals.}
bool isTokenTree(Tree t) {
  while (appl(Production p, _) := t, isChainProd(p), [Tree k] := kids(t)) {
    t = k;
  }
  return kids(t) == [];
}

Focus descend(Focus f, list[int] path) = canon(( f | rawChild(it, n) | int n <- path ));

Focus afterAtom(Config cfg, Focus f) = cfg.advanceAfterAtom ? nextSuchThat(atPlaceholder, f) : f;

@synopsis{Fill a placeholder with a production that starts with a nonterminal that accepts `w`,
e.g. typing `x` in a statement hole inserts `x = ‹Exp› ;`.}
Maybe[Ed] leadingRule(Config cfg, str w, Ed e) {
  Symbol slot = slotSort(e.focus);
  if (just(<Tree t, list[int] p>) := leadingSeed(cfg, slot, w, {}, 0)) {
    e.focus = afterAtom(cfg, descend(replace(t, e.focus), p));
    return just(e);
  }
  return nothing();
}

Maybe[Seed] leadingSeed(Config cfg, Symbol slot, str w, set[Symbol] visited, int depth) {
  if (depth > 4) return nothing();
  list[tuple[int, Seed]] found = [];
  for (Symbol s <- chainReach(cfg.g, slot), s notin visited, Production p <- sort(toList(cfg.g.leadingProds[s] ? {}), bool (Production a, Production b) { return prodSyntax(a) < prodSyntax(b); })) {
    Symbol first = strip(nonLayout(p)[0]);
    if (first in visited || first == s) continue;
    Maybe[Seed] sub = lexicalSeed(cfg, first, w);
    if (sub == nothing()) {
      sub = prefixSeed(cfg, first, w);
    }
    int d = 0;
    if (sub == nothing()) {
      sub = leadingSeed(cfg, first, w, visited + {s, slot}, depth + 1);
      d = 1;
    }
    if (just(<Tree st, list[int] sp>) := sub, just(list[ChainStep] steps) := chainPath(cfg.g, slot, s)) {
      Tree t = fillFirst(cfg, p, st);
      // prefer short chains, then the shortest production: switchProd grows it when more is typed
      found += [<(d + size(steps)) * 1000 + size(nonLayout(p)), <wrapChain(cfg.g, steps, t), [ 0 | _ <- steps ] + [0] + sp>>];
    }
  }
  if (found == []) return nothing();
  return just(sort(found, bool (tuple[int, Seed] a, tuple[int, Seed] b) { return a[0] < b[0]; })[0][1]);
}

Maybe[Seed] prefixSeed(Config cfg, Symbol slot, str w) {
  for (Production p <- cfg.g.prefixProds[w] ? {}, just(Tree t) := fitInto(cfg.g, slot, cfg.template(cfg, p))) {
    return just(<t, []>);
  }
  return nothing();
}

@synopsis{The template of `p` with its first structural argument replaced by `t`.}
Tree fillFirst(Config cfg, Production p, Tree t) {
  Tree tmpl = cfg.template(cfg, p);
  list[int] ks = kidIndices(tmpl);
  list[Tree] as = argsOf(tmpl);
  Symbol slot = strip(nonLayout(p)[0]);
  if (just(Tree ft) := fitInto(cfg.g, slot, t)) {
    as[ks[0]] = ft;
  }
  return appl(p, as);
}

@synopsis{§4: an infix operator typed at a hole replaces it by the operator's template.}
Maybe[Ed] infixAtHoleRule(Config cfg, str w, Ed e) {
  Symbol slot = slotSort(e.focus);
  for (Production p <- cfg.g.infixProds[w] ? {}, just(Tree t) := fitInto(cfg.g, slot, cfg.template(cfg, p))) {
    e.focus = firstPlaceholderWithin(canon(replace(t, e.focus)));
    return just(e);
  }
  return nothing();
}

/*
 * Token rules at (non-placeholder) nodes
 */

@synopsis{Is a production `p` insertable at `f`, with the selection becoming its first child?}
bool fitsAt(Config cfg, Production p, Focus f)
  = fitsSort(cfg.g, slotSort(f), prodSort(p)) && fitsSort(cfg.g, strip(nonLayout(p)[0]), sortOf(f.sel));

@synopsis{Is the selection on the right spine of its parent, i.e. not followed by anything but layout?
Nodes inside lists or followed by a literal (like a closing bracket) are not.}
bool onRightSpine(Focus f) {
  if (topmost(f)) return false;
  if (regular(Symbol r) := parentProd(f), isContainerSym(r)) return false;
  return [ t | Tree t <- f.path[0].right, !isLayout(t) ] == [];
}

@synopsis{§6: move up the right spine while the grammar's precedence allows the new production
to take the parent as its child. Returns the position where to insert, if any.}
Maybe[Focus] reduce(Config cfg, Production p, Focus f) {
  Maybe[Focus] lastFit = nothing();
  Focus cur = f;
  while (true) {
    bool fits = fitsAt(cfg, p, cur);
    if (fits) lastFit = just(cur);
    if (topmost(cur) || !onRightSpine(cur)) break;
    Production par = parentProd(cur);
    if (fits && !cfg.usePrecedence) break;
    if (fits && !isChainProd(par) && !cfg.producable(cfg, p, par)) break;
    cur = rawUp(cur);
  }
  return lastFit;
}

@synopsis{§4: lossless insertion: the template of `p` takes the place of the selection,
which becomes its first child. The selection moves to the next placeholder in the new node.}
Focus treeinsert(Config cfg, Production p, Focus pos) {
  Tree t = fillFirst(cfg, p, pos.sel);
  list[ChainStep] steps = (just(list[ChainStep] st) := chainPath(cfg.g, slotSort(pos), prodSort(p))) ? st : [];
  Focus nf = ( replace(wrapChain(cfg.g, steps, t), pos) | rawChild(it, 0) | _ <- steps );
  return placeholderAfterFirst(nf);
}

@synopsis{The first placeholder after the first child of the selected node, or the node itself.}
Focus placeholderAfterFirst(Focus nd) {
  Focus c = rawChild(nd, 0);
  while (!rightmost(c)) {
    c = goRight(c);
    Focus ph = firstPlaceholderWithin(c);
    if (atPlaceholder(ph)) return ph;
  }
  return canon(nd);
}

@synopsis{§6 `entry`: an infix or postfix operator is inserted after reducing the selection.}
Maybe[Ed] infixRule(Config cfg, str w, Ed e) {
  list[tuple[Production, Focus]] cands = [];
  for (Production p <- cfg.g.infixProds[w] ? {}, just(Focus pos) := reduce(cfg, p, e.focus)) {
    cands += [<p, pos>];
  }
  if (cands == []) return nothing();
  // prefer the most local interpretation
  cands = sort(cands, bool (tuple[Production, Focus] a, tuple[Production, Focus] b) { return size(a[1].path) > size(b[1].path); });
  e.focus = treeinsert(cfg, cands[0][0], cands[0][1]);
  return just(e);
}

@synopsis{§7 generalized: typing a literal the grammar expects next (closing brackets, keywords like
`then`, terminators like `;`) moves past it. A list separator starts a new list element. A literal
that an alternative production expects at this point (`else` instead of `fi` in `if ... then ...`)
switches to that production.}
Maybe[Ed] jumpRule(Config cfg, str w, Ed e) {
  Focus f = e.focus;
  while (!topmost(f)) {
    Layer l = f.path[0];
    if (regular(Symbol r) := l.prod, isListSym(r)) {
      if (w in sepLits(r)) {
        e.focus = insertAfter(cfg, f);
        return just(e);
      }
      if ([ t | Tree t <- l.right, isStructural(t) ] != []) return nothing();
      f = rawUp(f);
      continue;
    }
    Focus pf = rawUp(f);
    list[Tree] as = argsOf(pf.sel);
    int k = size(l.left) + 1;
    int i = k;
    while (i < size(as) && (isLayout(as[i]) || isEmptyContainer(as[i]))) i += 1;
    if (i < size(as), litMatches(as[i], w)) {
      for (int j <- [i+1..size(as)], isStructural(as[j])) {
        e.focus = rawDownTo(pf, j);
        return just(e);
      }
      e.focus = canon(pf);
      return just(e);
    }
    if (just(Focus x) := switchProd(cfg, w, pf, k)) {
      e.focus = x;
      return just(e);
    }
    if (i < size(as)) return nothing();
    f = pf;
  }
  return nothing();
}

@synopsis{Replace the selected node by an alternative production of the same sort that agrees with it
on the first `k` arguments and expects literal `w` next, e.g. `if-then-fi` to `if-then-else-fi`.
Only placeholders are lost in the switch.}
Maybe[Focus] switchProd(Config cfg, str w, Focus pf, int k) {
  if (appl(Production p:prod(_, list[Symbol] syms, _), list[Tree] as) := pf.sel) {
    if (any(Tree t <- as[k..], isStructural(t) && !isPlaceholder(t))) return nothing();
    list[Symbol] pre = [ strip(s) | Symbol s <- syms[..k] ];
    for (Production q <- cfg.g.prods[prodSort(p)] ? {}, q != p, size(q.symbols) > k, [ strip(s) | Symbol s <- q.symbols[..k] ] == pre) {
      list[Symbol] rest = q.symbols[k..];
      list[Symbol] restNL = [ s | s <- rest, !isLayoutSym(s) ];
      if (restNL != [], isLitSym(restNL[0]), litText(restNL[0]) == w) {
        Tree t = appl(q, as[..k] + [ argTemplate(cfg.g, s) | Symbol s <- rest ]);
        Focus nf = replace(t, pf);
        int litIdx = k + indexOf(rest, restNL[0]);
        for (int j <- [litIdx+1..size(argsOf(t))], isStructural(argsOf(t)[j])) {
          return just(rawDownTo(nf, j));
        }
        return just(canon(nf));
      }
    }
  }
  return nothing();
}


@synopsis{Insert a hole after the selected list element.}
Focus insertAfter(Config cfg, Focus f) {
  Layer l = f.path[0];
  if (regular(Symbol r) := l.prod) {
    list[Tree] seps = separatorTrees(cfg.g, r);
    Tree h = hole(elemSym(r));
    return <[<l.prod, l.left + [f.sel] + seps, (l.right == [] ? [] : seps + dropSeps(l.right, size(seps)))>] + f.path[1..], h>;
  }
  return f;
}

// the right context of a list element starts with the separators before the next element
private list[Tree] dropSeps(list[Tree] right, int n) = right[n..];

bool isAtomOrPrefix(Config cfg, str w) = w in cfg.g.prefixProds || isLexToken(cfg, w);

@synopsis{§5: an atom typed at a complete node is entered at the next placeholder
(within the current list element).}
Maybe[Ed] advanceRule(Config cfg, str w, Ed e) {
  if (!isAtomOrPrefix(cfg, w)) return nothing();
  Focus t = nextSuchThat(atPlaceholder, e.focus, elementDepth(e.focus));
  if (t != e.focus) {
    Ed e2 = e;
    e2.focus = t;
    return enterAt(cfg, w, e2);
  }
  return nothing();
}

Maybe[Ed] enterAt(Config cfg, str w, Ed e) {
  for (Maybe[Ed] (Config, str, Ed) rule <- cfg.placeholderRules) {
    if (just(Ed r) := rule(cfg, w, e)) return just(r);
  }
  return nothing();
}

@synopsis{The raw depth of the nearest enclosing list element, or -1.}
int elementDepth(Focus f) {
  for (int k <- index(f.path), regular(Symbol r) := f.path[k].prod, isListSym(r)) {
    return size(f.path) - k;
  }
  return -1;
}

@synopsis{Juxtaposition: an atom typed at a complete list element starts a new element after it.}
Maybe[Ed] appendRule(Config cfg, str w, Ed e) {
  if (!isAtomOrPrefix(cfg, w)) return nothing();
  if (just(Focus h) := newElementAfter(cfg, e.focus, false)) {
    Ed e2 = e;
    e2.focus = h;
    return enterAt(cfg, w, e2);
  }
  return nothing();
}

Maybe[Focus] newElementAfter(Config cfg, Focus f, bool preferBlock) {
  list[Focus] cands = [];
  Focus g = f;
  while (!topmost(g)) {
    if (regular(Symbol r) := parentProd(g), isListSym(r)) {
      cands += [g];
    }
    g = rawUp(g);
  }
  if (preferBlock) {
    for (Focus c <- cands, regular(Symbol r) := parentProd(c), cfg.isBlock(cfg, r)) {
      return just(insertAfter(cfg, c));
    }
  }
  if (cands != []) return just(insertAfter(cfg, cands[0]));
  return appendToInner(cfg, f);
}

@synopsis{If the selection is (a chain around) a list, add a new element at its end.}
Maybe[Focus] appendToInner(Config cfg, Focus f) {
  Focus g = innermost(f);
  if (appl(regular(Symbol r), _) := g.sel, isListSym(r)) {
    list[int] ks = kidIndices(g.sel);
    if (ks == []) {
      return just(rawChild(replace(appl(regular(r), [hole(elemSym(r))]), g), 0));
    }
    return just(insertAfter(cfg, rawChild(g, size(ks) - 1)));
  }
  return nothing();
}

@synopsis{§4: lossless insertion of a prefix template at a non-hole: the selection becomes its first child
(e.g. selecting `a + b` and typing `(` gives `(a + b)`).}
Maybe[Ed] wrapRule(Config cfg, str w, Ed e) {
  for (Production p <- cfg.g.prefixProds[w] ? {}) {
    if (just(Ed r) := insertProdAt(cfg, p, e)) return just(r);
  }
  return nothing();
}

Maybe[Ed] insertProdAt(Config cfg, Production p, Ed e) {
  Focus f = e.focus;
  if (atPlaceholder(f)) {
    if (just(Tree t) := fitInto(cfg.g, slotSort(f), cfg.template(cfg, p))) {
      e.focus = firstPlaceholderWithin(canon(replace(t, f)));
      return just(e);
    }
    return nothing();
  }
  if (!fitsSort(cfg.g, slotSort(f), prodSort(p))) return nothing();
  list[Symbol] slots = [ s | Symbol s <- nonLayout(p), !isLitSym(s) ];
  if (cfg.lossless) {
    if (slots != [], fitsSort(cfg.g, strip(slots[0]), sortOf(f.sel))) {
      Tree t = cfg.template(cfg, p);
      list[int] ks = kidIndices(t);
      list[Tree] as = argsOf(t);
      if (just(Tree ft) := fitInto(cfg.g, strip(slots[0]), f.sel)) {
        as[ks[0]] = ft;
      }
      list[ChainStep] steps = (just(list[ChainStep] st) := chainPath(cfg.g, slotSort(f), prodSort(p))) ? st : [];
      Focus nf = ( replace(wrapChain(cfg.g, steps, appl(p, as)), f) | rawChild(it, 0) | _ <- steps );
      e.focus = placeholderAfterFirst(nf);
      return just(e);
    }
    return nothing();
  }
  // destructive insertion (the paper's first approximation of treeinsert)
  if (just(Tree t) := fitInto(cfg.g, slotSort(f), cfg.template(cfg, p))) {
    e.focus = firstPlaceholderWithin(canon(replace(t, f)));
    return just(e);
  }
  return nothing();
}

Ed insertProdOp(Config cfg, Production p, Ed e) {
  if (just(Ed r) := insertProdAt(cfg, p, e)) return r;
  e.msg = "cannot insert <prodSyntax(p)> here";
  return e;
}

/*
 * Deletion
 */

@synopsis{Atoms are nodes without children: lexicals and productions of only literals (like `true`).}
bool isAtom(Focus f) {
  Tree t = innermost(f).sel;
  return !isPlaceholder(t) && kidIndices(t) == [] && !isHoleLike(t);
}

str dropLast(str s) = size(s) <= 1 ? "" : substring(s, 0, size(s) - 1);

@synopsis{Backspace is the inverse of entry:
- in the buffer, it deletes the last character;
- on an atom or error token, it returns its text but the last character to the buffer;
- on a hole in a list, it removes the list element;
- on a hole whose siblings are all placeholders, it undoes the template insertion, promoting the
  first child if the node was inserted losslessly (§4: `promote (treeinsert t st) = st`);
- on another hole, it moves to the previous node;
- on a compound node, it replaces it by a hole (`kill`).}
Ed backspaceOp(Config cfg, Ed e) {
  Focus f = e.focus;
  if (e.buffer != "") {
    e.buffer = dropLast(e.buffer);
    return e;
  }
  if (cfg.readonly(cfg, f.sel)) {
    e.msg = "read-only";
    return e;
  }
  if (isErrorToken(f.sel) || isAtom(f)) {
    str text = yieldWithHoles(f.sel);
    e.focus = kill(f);
    e.buffer = dropLast(text);
    return e;
  }
  if (atPlaceholder(f)) {
    if (topmost(f)) return e;
    if (isHoleLike(f.sel), inContainer(f), just(Focus g) := removeElement(cfg, f)) {
      e.focus = g;
      return e;
    }
    Focus pf = rawUp(f);
    list[int] ks = kidIndices(pf.sel);
    int me = childIndex(f);
    // NB: no `||` inside `all(...)`: there it backtracks over both disjuncts
    bool othersEmpty = allPlaceholdersExcept(pf.sel, ks, me);
    if (othersEmpty && !(regular(_) := pf.sel.prod)) {
      Focus up = canon(pf);
      Tree first = argsOf(pf.sel)[ks[0]];
      if (me != 0, !isPlaceholder(first), just(Tree t) := fitInto(cfg.g, slotSort(up), first)) {
        e.focus = canon(replace(t, up));
      }
      else {
        e.focus = kill(up);
      }
      return e;
    }
    e.focus = prev(f);
    return e;
  }
  e.focus = kill(f);
  return e;
}

Ed deleteOp(Config cfg, Ed e) {
  Focus f = e.focus;
  if (e.buffer != "") {
    e.buffer = "";
    return e;
  }
  if (cfg.readonly(cfg, f.sel)) {
    e.msg = "read-only";
    return e;
  }
  if (isHoleLike(f.sel), inContainer(f), just(Focus g) := removeElement(cfg, f)) {
    e.focus = g;
    return e;
  }
  if (!isHole(f.sel)) {
    e.focus = kill(f);
  }
  return e;
}

@synopsis{Remove the selected element from its list, selecting the previous (or next) element,
or the list itself if it becomes empty.}
Maybe[Focus] removeElement(Config cfg, Focus f) {
  Layer l = f.path[0];
  if (regular(Symbol r) := l.prod, isContainerSym(r)) {
    int n = size(sepSyms(r));
    list[Tree] elems = [ t | Tree t <- l.left + l.right, isStructural(t) ];
    if (elems == [] && !allowsEmpty(r)) return nothing();
    list[Tree] args = [];
    if (l.left != []) {
      args = l.left[..size(l.left) - n] + l.right;
    }
    else {
      args = l.right == [] ? [] : l.right[n..];
    }
    Focus lf = <f.path[1..], appl(l.prod, args)>;
    list[int] ks = kidIndices(lf.sel);
    if (ks == []) return just(canon(lf));
    int me = childIndex(f);
    return just(rawChild(lf, me > 0 ? me - 1 : 0));
  }
  return nothing();
}

/*
 * Other compound operations
 */

@synopsis{Enter commits the buffer; with an empty buffer it starts a new element in the nearest
(block) list, e.g. a new statement.}
Ed newElementOp(Config cfg, Ed e) {
  if (e.buffer != "") {
    return commit(cfg, e, true);
  }
  if (just(Focus h) := newElementAfter(cfg, e.focus, true)) {
    e.focus = h;
  }
  else {
    e.msg = "not in a list";
  }
  return e;
}

@synopsis{Pasted text replaces a placeholder (or the selection) if it parses as the expected sort;
otherwise it is entered as if typed.}
Ed pasteOp(Config cfg, str s, Ed e) {
  str src = trim(s);
  Symbol slot = slotSort(e.focus);
  for (Symbol x <- chainReach(cfg.g, slot), !isContainerSym(x), alt(_) !:= x, just(Tree t) := cfg.g.parseAs(x, src), just(Tree ft) := fitInto(cfg.g, slot, t)) {
    e.focus = canon(replace(ft, e.focus));
    return e;
  }
  for (int c <- chars(src)) {
    e = typeCharOp(cfg, stringChar(c), e);
  }
  return commit(cfg, e, true);
}

@synopsis{Are all structural children of `t` but the first and the `me`-th placeholders?}
bool allPlaceholdersExcept(Tree t, list[int] ks, int me) {
  list[Tree] as = argsOf(t);
  for (int k <- index(ks)) {
    if (k != 0 && k != me && !isPlaceholder(as[ks[k]])) return false;
  }
  return true;
}
