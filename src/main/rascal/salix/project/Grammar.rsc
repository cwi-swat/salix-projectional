@synopsis{Grammar analysis for projectional editing.}
@description{
This module derives everything the editor needs to know about a language
from a reified Rascal context-free grammar (`type[Tree]`, e.g. `#start[Prog]`):

* which productions can fill a slot of a given sort (via _chain_ productions
  such as `Exp = var: Id`, and via regular symbols such as `Stat*`);
* the lexical sorts that act as tokens (identifiers, numbers, ...);
* the literals that start a production (_prefix_ productions such as `"if" ...`)
  or follow its leading nonterminal (_infix/postfix_ productions such as `Exp "+" Exp`);
* operator precedence and associativity, read off Rascal's `>` and `left`/`right`
  declarations;
* _templates_: unfilled trees for every production (cf. Sufrin & de Moor, §4),
  where nonterminal slots become holes.

Holes are represented as `appl(skipped(Symbol sort), [])`, i.e. using the
error-recovery representation of Rascal parse trees, so that a tree with holes is still
an ordinary `Tree` whose yield is the text without the holes.
Tokens that could not be parsed are kept as `appl(skipped(sort), chars)`.
}
module salix::project::Grammar

import ParseTree;
import util::Maybe;
import List;
import Set;
import String;

/*
 * Symbol utilities
 */

Symbol strip(label(_, Symbol s)) = strip(s);
Symbol strip(conditional(Symbol s, _)) = strip(s);
default Symbol strip(Symbol s) = s;

@synopsis{Layout, and empty sequences `()` (used for follow restrictions), are present in trees but not edited.}
bool isLayoutSym(Symbol s) = layouts(_) := strip(s) || \empty() := strip(s);

bool isLitSym(Symbol s) = lit(_) := strip(s) || cilit(_) := strip(s);

str litText(Symbol s) {
  switch (strip(s)) {
    case lit(str x): return x;
    case cilit(str x): return x;
  }
  return "";
}

bool isLexSym(Symbol s) = lex(_) := strip(s) || \parameterized-lex(_, _) := strip(s);

bool isListSym(Symbol s) {
  switch (strip(s)) {
    case \iter(_): return true;
    case \iter-star(_): return true;
    case \iter-seps(_, _): return true;
    case \iter-star-seps(_, _): return true;
  }
  return false;
}

@synopsis{Regular symbols that behave as variadic containers: lists and optionals.}
bool isContainerSym(Symbol s) = isListSym(s) || opt(_) := strip(s);

@synopsis{Containers that may be empty.}
bool allowsEmpty(Symbol s) {
  switch (strip(s)) {
    case \iter-star(_): return true;
    case \iter-star-seps(_, _): return true;
    case opt(_): return true;
  }
  return false;
}

int maxElems(Symbol s) = opt(_) := strip(s) ? 1 : 1000000;

Symbol elemSym(Symbol s) {
  switch (strip(s)) {
    case \iter(Symbol e): return strip(e);
    case \iter-star(Symbol e): return strip(e);
    case \iter-seps(Symbol e, _): return strip(e);
    case \iter-star-seps(Symbol e, _): return strip(e);
    case opt(Symbol e): return strip(e);
  }
  return s;
}

list[Symbol] sepSyms(Symbol s) {
  switch (strip(s)) {
    case \iter-seps(_, list[Symbol] seps): return seps;
    case \iter-star-seps(_, list[Symbol] seps): return seps;
  }
  return [];
}

@synopsis{The literal separators of a list symbol, e.g. `[","]` for `{Exp ","}*`.}
list[str] sepLits(Symbol s) = [ litText(x) | Symbol x <- sepSyms(s), isLitSym(x) ];

@synopsis{Human readable rendering of a symbol, used for hole labels.}
str symName(Symbol s) {
  switch (strip(s)) {
    case sort(str n): return n;
    case lex(str n): return n;
    case layouts(str n): return n;
    case keywords(str n): return n;
    case \parameterized-sort(str n, list[Symbol] ps): return "<n>[<intercalate(",", [symName(p) | p <- ps])>]";
    case \parameterized-lex(str n, list[Symbol] ps): return "<n>[<intercalate(",", [symName(p) | p <- ps])>]";
    case \start(Symbol x): return symName(x);
    case lit(str x): return "\"<x>\"";
    case cilit(str x): return "\'<x>\'";
    case \iter(Symbol e): return "<symName(e)>+";
    case \iter-star(Symbol e): return "<symName(e)>*";
    case \iter-seps(Symbol e, _): return "<symName(e)>+";
    case \iter-star-seps(Symbol e, _): return "<symName(e)>*";
    case opt(Symbol e): return "<symName(e)>?";
    case alt(set[Symbol] as): return intercalate("|", [symName(a) | a <- as]);
    case seq(list[Symbol] ss): return "(<intercalate(" ", [symName(x) | x <- ss])>)";
    case \empty(): return "()";
  }
  return "<s>";
}

@synopsis{The constructor label of a production, or "" if it has none.}
str prodLabel(prod(label(str l, _), _, _)) = l;
default str prodLabel(Production _) = "";

Symbol prodSort(prod(Symbol d, _, _)) = strip(d);
Symbol prodSort(regular(Symbol d)) = strip(d);
default Symbol prodSort(Production p) = \empty();

@synopsis{The symbols of a production, without layout.}
list[Symbol] nonLayout(Production p) = [ s | Symbol s <- p.symbols, !isLayoutSym(s) ];

@synopsis{Chain productions only wrap a single nonterminal without adding any literal,
e.g. `Exp = var: Id` or `start[Prog] = Prog`. The editor treats them as transparent.}
bool isChainProd(Production p) {
  if (prod(Symbol d, list[Symbol] syms, _) := p, !isLexSym(d)) {
    list[Symbol] nl = [ s | s <- syms, !isLayoutSym(s) ];
    return size(nl) == 1 && !isLitSym(nl[0]) && \empty() !:= strip(nl[0]);
  }
  return regular(alt(_)) := p;
}

/*
 * Tree utilities
 */

Tree hole(Symbol s) = appl(skipped(strip(s)), []);

@synopsis{A token that could not be entered: kept as text, like an error-recovery tree.}
Tree errorToken(Symbol s, str text) = appl(skipped(strip(s)), [ char(c) | int c <- chars(text) ]);

bool isHole(Tree t) = appl(skipped(_), []) := t;
bool isErrorToken(Tree t) = appl(skipped(_), [_, *_]) := t;
bool isHoleLike(Tree t) = appl(skipped(_), _) := t;

bool isEmptyContainer(Tree t) = appl(regular(Symbol s), []) := t && allowsEmpty(s);

@synopsis{Placeholders are the positions the user still has to fill in: holes, error tokens,
and empty lists or optionals.}
bool isPlaceholder(Tree t) = isHoleLike(t) || isEmptyContainer(t);

Symbol sortOf(appl(prod(Symbol d, _, _), _)) = strip(d);
Symbol sortOf(appl(regular(Symbol d), _)) = strip(d);
Symbol sortOf(appl(skipped(Symbol d), _)) = strip(d);
Symbol sortOf(appl(error(Symbol d, _, _), _)) = strip(d);
Symbol sortOf(amb({Tree a, *_})) = sortOf(a);
default Symbol sortOf(Tree t) = \empty();

bool isLexical(Tree t) = appl(prod(Symbol d, _, _), _) := t && isLexSym(d);
bool isLayout(Tree t) {
  if (appl(regular(\empty()), _) := t) return true;
  return appl(prod(Symbol d, _, _), _) := t && isLayoutSym(d);
}
bool isLiteral(Tree t) = appl(prod(Symbol d, _, _), _) := t && isLitSym(d);

@synopsis{Structural arguments are what the editor navigates: everything but layout, literals and characters.}
bool isStructural(Tree t) {
  if (char(_) := t || appl(regular(\empty()), _) := t) return false;
  if (appl(prod(Symbol d, _, _), _) := t) {
    return !isLayoutSym(d) && !isLitSym(d) && \empty() !:= strip(d);
  }
  return true;
}

@synopsis{Nodes whose structural arguments are navigable children (lexicals and holes are atomic).}
bool hasChildren(Tree t) = appl(prod(Symbol d, _, _), _) := t ? !isLexSym(d) : (appl(regular(_), _) := t);

list[Tree] kids(Tree t) = hasChildren(t) ? [ a | Tree a <- argsOf(t), isStructural(a) ] : [];

list[int] kidIndices(Tree t) = hasChildren(t) ? [ i | int i <- index(argsOf(t)), isStructural(argsOf(t)[i]) ] : [];

Tree litTree(str x) = appl(prod(lit(x), [ \char-class([range(c, c)]) | int c <- chars(x) ], {}), [ char(c) | int c <- chars(x) ]);

Tree cilitTree(str x) {
  list[Symbol] ccs = [];
  for (int c <- chars(x)) {
    int u = charAt(toUpperCase(stringChar(c)), 0);
    int l = charAt(toLowerCase(stringChar(c)), 0);
    ccs += [\char-class(u == l ? [range(c, c)] : [range(u, u), range(l, l)])];
  }
  return appl(prod(cilit(x), ccs, {}), [ char(c) | int c <- chars(x) ]);
}

@synopsis{The text of a tree, rendering holes with their sort name.}
str yieldWithHoles(Tree t) {
  if (appl(skipped(Symbol s), []) := t) return "‹<symName(s)>›";
  if (appl(skipped(_), list[Tree] cs) := t) return "<for (Tree c <- cs) {><c><}>";
  if (char(int c) := t) return stringChar(c);
  if (isLexical(t) || isLayout(t) || isLiteral(t)) return "<t>";
  if (appl(_, list[Tree] as) := t) return ("" | it + yieldWithHoles(a) | Tree a <- as);
  if (amb({Tree a, *_}) := t) return yieldWithHoles(a);
  return "<t>";
}

bool hasHoles(Tree t) = /appl(skipped(_), _) := t;

/*
 * Grammar information
 */

@synopsis{One step in a chain from a slot sort to the sort of what is put in it.}
data ChainStep
  = viaProd(Production prod)    // a chain production, e.g. Exp = var: Id
  | viaRegular(Symbol reg)      // a singleton list/optional/alternative
  ;

data GrammarInfo = grammarInfo(
  type[Tree] grammar,
  map[Symbol, Production] defs,
  map[Symbol, set[Production]] prods,              // all syntax productions per sort
  rel[Symbol from, ChainStep step, Symbol to] chains,
  set[Symbol] tokens,                              // lexical sorts used in syntax productions
  set[str] literals,                               // all literals of syntax productions (incl. separators)
  set[str] delimiters,                            // opening characters of delimited tokens (e.g. quotes of strings)
  map[str, set[Production]] prefixProds,           // productions starting with a literal
  map[str, set[Production]] infixProds,            // productions with a leading nonterminal followed by a literal
  map[Symbol, set[Production]] leadingProds,       // productions starting with a nonterminal (non-chain)
  map[Production, int] prec,                       // precedence levels; higher binds tighter
  rel[Production, Production] leftAssoc,           // pairs of productions that associate to the left
  map[Symbol, Tree] layoutTrees,                   // default layout per layout symbol
  Maybe[Tree] (Symbol, str) parseAs                // parse a string as a given symbol
);

private set[Symbol] structuralSyms(Symbol s) {
  Symbol x = strip(s);
  if (isLayoutSym(x) || isLitSym(x) || \empty() := x) return {};
  set[Symbol] result = {x};
  switch (x) {
    case alt(set[Symbol] as): result += { *structuralSyms(a) | a <- as };
    case seq(list[Symbol] ss): result += { *structuralSyms(a) | a <- ss };
    default: if (isContainerSym(x)) result += structuralSyms(elemSym(x)) + { *structuralSyms(y) | y <- sepSyms(x) };
  }
  return result;
}

@synopsis{Analyze a reified grammar.}
GrammarInfo analyze(type[Tree] g, str layoutText = " ") {
  map[Symbol, Production] defs = g.definitions;

  ps = parsers(g);
  Maybe[Tree] parseAs(Symbol s, str src) {
    if (type[Tree] t := type(s, defs)) {
      try {
        return just(ps(t, src, |unknown:///|));
      }
      catch: {
        return nothing();
      }
    }
    return nothing();
  }

  map[Symbol, set[Production]] prods = ();
  for (Symbol s <- defs, !isLexSym(s), !isLayoutSym(s), !isLitSym(s), keywords(_) !:= s, \empty() !:= s) {
    prods[strip(s)] = (prods[strip(s)] ? {}) + { p | /Production p:prod(_, _, _) := defs[s] };
  }
  set[Production] allProds = { *prods[s] | Symbol s <- prods };

  set[Symbol] used = { *structuralSyms(x) | Production p <- allProds, Symbol x <- p.symbols };

  rel[Symbol, ChainStep, Symbol] chains
    = { <prodSort(p), viaProd(p), strip(nonLayout(p)[0])> | Production p <- allProds, isChainProd(p) }
    + { <r, viaRegular(r), elemSym(r)> | Symbol r <- used, isContainerSym(r) }
    + { <r, viaRegular(r), strip(a)> | Symbol r:alt(set[Symbol] as) <- used, Symbol a <- as };

  set[Symbol] tokens = { x | Symbol x <- used, isLexSym(x) };

  set[str] literals = { litText(x) | Production p <- allProds, Symbol x <- p.symbols, isLitSym(x) }
    + { *sepLits(x) | Symbol x <- used, isListSym(x) };

  map[str, set[Production]] prefixProds = ();
  map[str, set[Production]] infixProds = ();
  map[Symbol, set[Production]] leadingProds = ();
  for (Production p <- allProds, !isChainProd(p)) {
    list[Symbol] nl = nonLayout(p);
    if (nl == []) continue;
    if (isLitSym(nl[0])) {
      str w = litText(nl[0]);
      prefixProds[w] = (prefixProds[w] ? {}) + {p};
    }
    else {
      leadingProds[prodSort(p)] = (leadingProds[prodSort(p)] ? {}) + {p};
      if (size(nl) > 1, isLitSym(nl[1])) {
        str w = litText(nl[1]);
        infixProds[w] = (infixProds[w] ? {}) + {p};
      }
    }
  }

  map[Production, int] prec = ();
  rel[Production, Production] leftAssoc = {};
  visit (defs) {
    case priority(_, list[Production] choices): {
      int n = size(choices);
      for (int i <- [0..n], /Production q:prod(_, _, _) := choices[i]) {
        prec[q] = n - i;
      }
    }
    case associativity(_, left(), set[Production] alts): {
      set[Production] grp = { q | /Production q:prod(_, _, _) := alts };
      leftAssoc += grp * grp;
    }
  }
  leftAssoc += { <q, q> | Production q <- allProds, \assoc(left()) in q.attributes };

  map[Symbol, Tree] layoutTrees = ();
  for (Symbol s <- defs, layouts(_) := s) {
    if (just(Tree t) := parseAs(s, layoutText)) {
      layoutTrees[s] = t;
    }
    else if (just(Tree t) := parseAs(s, "")) {
      layoutTrees[s] = t;
    }
  }

  // delimited tokens start and end with the same single character, like strings
  set[str] delimiters = {};
  for (Symbol t <- tokens, t in defs, /prod(_, list[Symbol] syms, _) := defs[t], size(syms) >= 2,
       \char-class([range(int a, a)]) := strip(syms[0]), \char-class([range(a, a)]) := strip(syms[-1])) {
    delimiters += {stringChar(a)};
  }

  return grammarInfo(g, defs, prods, chains, tokens, literals, delimiters, prefixProds,
    infixProds, leadingProds, prec, leftAssoc, layoutTrees, parseAs);
}

/*
 * Chains: how to fit a tree of one sort into a slot of another sort.
 */

@synopsis{The shortest chain of steps that injects `to` into slot sort `from`, if any.}
Maybe[list[ChainStep]] chainPath(GrammarInfo g, Symbol from, Symbol to) {
  from = strip(from);
  to = strip(to);
  if (from == to) return just([]);
  // breadth-first search
  list[tuple[Symbol, list[ChainStep]]] todo = [<from, []>];
  set[Symbol] seen = {from};
  while (todo != []) {
    Symbol cur = todo[0][0];
    list[ChainStep] steps = todo[0][1];
    todo = todo[1..];
    for (<ChainStep st, Symbol nxt> <- g.chains[cur], nxt notin seen) {
      if (nxt == to) return just(steps + [st]);
      seen += {nxt};
      todo += [<nxt, steps + [st]>];
    }
  }
  return nothing();
}

bool fitsSort(GrammarInfo g, Symbol slot, Symbol s) = just(_) := chainPath(g, slot, s);

@synopsis{All symbols reachable from `s` via chains (including `s` itself).}
set[Symbol] chainReach(GrammarInfo g, Symbol s) = {strip(s)} + (g.chains<0, 2>+)[strip(s)];

@synopsis{Wrap a tree in the chain productions leading from `slot` to the tree's sort.}
Tree wrapChain(GrammarInfo g, list[ChainStep] steps, Tree t) {
  for (ChainStep st <- reverse(steps)) {
    switch (st) {
      case viaProd(Production p):
        t = appl(p, [ isLayoutSym(s) ? layoutTree(g, s) : t | Symbol s <- p.symbols ]);
      case viaRegular(Symbol r):
        t = appl(regular(r), [t]);
    }
  }
  return t;
}

Maybe[Tree] fitInto(GrammarInfo g, Symbol slot, Tree t) {
  if (just(list[ChainStep] steps) := chainPath(g, slot, sortOf(t))) {
    return just(wrapChain(g, steps, t));
  }
  return nothing();
}

/*
 * Templates (Sufrin & de Moor, §4): unfilled trees for productions.
 */

Tree layoutTree(GrammarInfo g, Symbol s) {
  Symbol l = strip(s);
  if (l in g.layoutTrees) return g.layoutTrees[l];
  return appl(prod(l, [], {}), []);
}

Tree argTemplate(GrammarInfo g, Symbol s0) {
  Symbol s = strip(s0);
  switch (s) {
    case layouts(_): return layoutTree(g, s);
    case \empty(): return appl(regular(\empty()), []);
    case lit(str x): return litTree(x);
    case cilit(str x): return cilitTree(x);
    case seq(list[Symbol] ss): return appl(regular(s), [ argTemplate(g, x) | Symbol x <- ss ]);
  }
  if (isContainerSym(s)) {
    return allowsEmpty(s) ? appl(regular(s), []) : appl(regular(s), [hole(elemSym(s))]);
  }
  return hole(s);
}

Tree template(GrammarInfo g, Production p) = appl(p, [ argTemplate(g, s) | Symbol s <- p.symbols ]);

@synopsis{The separator trees between two list elements.}
list[Tree] separatorTrees(GrammarInfo g, Symbol listSym) = [ argTemplate(g, s) | Symbol s <- sepSyms(listSym) ];

@synopsis{All non-chain productions that can be used to fill a slot of sort `slot`.}
set[Production] fillers(GrammarInfo g, Symbol slot)
  = { p | Symbol s <- chainReach(g, slot), Production p <- g.prods[s] ? {}, !isChainProd(p) };

@synopsis{The lexical (token) sorts that can fill a slot of sort `slot`.}
set[Symbol] tokenSorts(GrammarInfo g, Symbol slot)
  = { s | Symbol s <- chainReach(g, slot), s in g.tokens };

@synopsis{Precedence of a production; productions outside any priority chain bind tightest.}
int precOf(GrammarInfo g, Production p) = g.prec[p] ? 1000;

@synopsis{Human readable rendering of a production, used in the palette.}
str prodSyntax(Production p) {
  list[str] parts = [];
  for (Symbol s <- nonLayout(p)) {
    parts += [isLitSym(s) ? litText(s) : "‹<symName(s)>›"];
  }
  return intercalate(" ", parts);
}

@synopsis{The raw arguments of a tree, including layout, literals and separators.}
@description{NB: the field `t.args` is not used, since on trees of a concrete list type the interpreter
gives it concrete-list semantics, skipping separators.}
list[Tree] argsOf(Tree t) = (appl(_, list[Tree] as) := t) ? as : [];

@synopsis{An abstract, layout-free rendering of a tree's structure, using constructor labels:
e.g. `add(var(a),mul(var(b),?))`. Chain productions without label are transparent, holes are `?`.}
str shape(Tree t) {
  if (isHole(t)) return "?";
  if (isErrorToken(t)) return "!<yieldWithHoles(t)>";
  if (isLexical(t)) return "<t>";
  if (appl(regular(_), _) := t) return "[<intercalate(",", [ shape(k) | k <- kids(t) ])>]";
  if (appl(Production p, _) := t) {
    list[Tree] ks = kids(t);
    str l = prodLabel(p);
    if (l == "") {
      if (size(ks) == 1) return shape(ks[0]);
      if (ks == []) return yieldWithHoles(t);
      return "<symName(prodSort(p))>(<intercalate(",", [ shape(k) | k <- ks ])>)";
    }
    return "<l>(<intercalate(",", [ shape(k) | k <- ks ])>)";
  }
  return "<t>";
}
