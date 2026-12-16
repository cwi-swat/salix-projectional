@synopsis{Trees with a selection (Sufrin & de Moor, §2–3), over Rascal parse trees.}
@description{
A `Focus` is the paper's `SubTree`: the selected tree paired with the path of
context layers from the selection up to the root. A `Layer` records the production
of the parent and the (raw) arguments left and right of the selected one. Layout and
literal arguments stay inside the layers, so `host` reconstructs the parse tree
including its original layout, but navigation only visits structural arguments.

There are two levels of operations:
* _raw_ operations (`rawUp`, `rawDown`, ...) visit every node, including those
  built from chain productions such as `Exp = var: Id`;
* _canonical_ operations (`goUp`, `goDown`, ...) treat chain productions as transparent:
  the selection is always the outermost node of a stack of chain nodes. This is what
  the user sees.
}
module salix::project::Zipper

import salix::project::Grammar;
import ParseTree;
import List;
import util::Maybe;

alias Layer = tuple[Production prod, list[Tree] left, list[Tree] right];
alias Path = list[Layer]; // innermost layer first
alias Focus = tuple[Path path, Tree sel];

Tree embed(Tree t, Layer l) = appl(l.prod, l.left + [t] + l.right);

Tree host(Focus f) = ( f.sel | embed(it, l) | Layer l <- f.path );

Focus root(Tree t) = <[], t>;

Tree selected(Focus f) = f.sel;

bool topmost(Focus f) = f.path == [];

@synopsis{At a placeholder: a hole, or (a chain around) an empty list or optional.}
bool atPlaceholder(Focus f) = isPlaceholder(innermost(f).sel);

bool atHole(Focus f) = isHoleLike(f.sel);

/*
 * Raw navigation
 */

Focus rawUp(Focus f) = topmost(f) ? f : <f.path[1..], embed(f.sel, f.path[0])>;

Focus rawDown(Focus f) {
  list[int] ks = kidIndices(f.sel);
  if (ks == []) return f;
  return rawDownTo(f, ks[0]);
}

@synopsis{Move down to the raw argument at index `i`.}
Focus rawDownTo(Focus f, int i) {
  list[Tree] as = argsOf(f.sel);
  return <[<f.sel.prod, as[..i], as[i+1..]>] + f.path, as[i]>;
}

@synopsis{Move down to the structural child number `n`.}
Focus rawChild(Focus f, int n) {
  list[int] ks = kidIndices(f.sel);
  if (n < 0 || n >= size(ks)) return f;
  return rawDownTo(f, ks[n]);
}

private int firstStructural(list[Tree] ts) {
  for (int i <- index(ts), isStructural(ts[i])) return i;
  return -1;
}

private int lastStructural(list[Tree] ts) {
  for (int i <- reverse(index(ts)), isStructural(ts[i])) return i;
  return -1;
}

bool rightmost(Focus f) = topmost(f) || firstStructural(f.path[0].right) == -1;

bool leftmost(Focus f) = topmost(f) || lastStructural(f.path[0].left) == -1;

Focus goRight(Focus f) {
  if (rightmost(f)) return f;
  Layer l = f.path[0];
  int j = firstStructural(l.right);
  return <[<l.prod, l.left + [f.sel] + l.right[..j], l.right[j+1..]>] + f.path[1..], l.right[j]>;
}

Focus goLeft(Focus f) {
  if (leftmost(f)) return f;
  Layer l = f.path[0];
  int j = lastStructural(l.left);
  return <[<l.prod, l.left[..j], l.left[j+1..] + [f.sel] + l.right>] + f.path[1..], l.left[j]>;
}

@synopsis{The structural index of the selection among its siblings.}
int childIndex(Focus f) = topmost(f) ? 0 : size([ t | Tree t <- f.path[0].left, isStructural(t) ]);

@synopsis{The raw path (structural indices from the root) of the selection; used as node identity in the view.}
list[int] rawPath(Focus f) = reverse([ size([ t | Tree t <- l.left, isStructural(t) ]) | Layer l <- f.path ]);

Focus focusAt(Tree t, list[int] path) = ( root(t) | rawChild(it, n) | int n <- path );

@synopsis{The sort expected at the position of the selection.}
Symbol slotSort(Focus f) {
  if (topmost(f)) return sortOf(f.sel);
  Layer l = f.path[0];
  int i = size(l.left);
  switch (l.prod) {
    case prod(_, list[Symbol] syms, _): return strip(syms[i]);
    case regular(Symbol r): {
      switch (strip(r)) {
        case seq(list[Symbol] ss): return strip(ss[i]);
        case alt(_): return strip(r);
      }
      return elemSym(r);
    }
  }
  return sortOf(f.sel);
}

Production parentProd(Focus f) = f.path[0].prod;

bool inContainer(Focus f) = !topmost(f) && regular(Symbol r) := f.path[0].prod && isContainerSym(r);

/*
 * Replacement (§4)
 */

Focus replace(Tree t, Focus f) = <f.path, t>;

/*
 * Canonical navigation: chain productions are transparent.
 */

bool isChainNode(Tree t) = appl(Production p, _) := t && isChainProd(p);

bool parentIsChain(Focus f) = !topmost(f) && isChainProd(f.path[0].prod);

@synopsis{Move up to the outermost node of the stack of chain nodes around the selection.}
Focus canon(Focus f) {
  while (parentIsChain(f)) {
    f = rawUp(f);
  }
  return f;
}

@synopsis{Move down through chain nodes to the innermost node of the selection.}
Focus innermost(Focus f) {
  while (isChainNode(f.sel), kidIndices(f.sel) != []) {
    f = rawDown(f);
  }
  return f;
}

Focus goUp(Focus f) = topmost(f) ? f : canon(rawUp(f));

Focus goDown(Focus f) {
  Focus g = innermost(f);
  if (kidIndices(g.sel) == []) return f;
  return rawDown(g);
}

bool canonTopmost(Focus f) = topmost(canon(f));

bool bottommost(Focus f) = kidIndices(innermost(f).sel) == [];

@synopsis{The next node in prefix order (§3), at the canonical level.}
Focus next(Focus f) {
  if (!bottommost(f)) return goDown(f);
  return rightup(f);
}

Focus rightup(Focus f) {
  while (!topmost(f) && rightmost(f)) {
    f = goUp(f);
  }
  return goRight(f);
}

@synopsis{The previous node in prefix order.}
Focus prev(Focus f) {
  if (topmost(f)) return f;
  if (leftmost(f)) return goUp(f);
  f = goLeft(f);
  while (!bottommost(f)) {
    f = goDown(f);
    while (!rightmost(f)) f = goRight(f);
  }
  return f;
}

@synopsis{Search forward in prefix order for a node satisfying `p` (§3). Stays put if there is none.}
Focus nextSuchThat(bool(Focus) p, Focus f) = nextSuchThat(p, f, -1);

@synopsis{As `nextSuchThat` but without leaving the subtree at depth `bound` (raw path length).}
Focus nextSuchThat(bool(Focus) p, Focus f, int bound) {
  Focus s = next(f);
  while (!topmost(s) && size(s.path) > bound && !p(s)) {
    s = next(s);
  }
  return (size(s.path) > bound && p(s) && s != f) ? s : f;
}

Focus prevSuchThat(bool(Focus) p, Focus f) {
  Focus s = prev(f);
  while (!topmost(s) && !p(s)) {
    s = prev(s);
  }
  return (p(s) && s != f) ? s : f;
}

@synopsis{The first placeholder within the selection (including itself), if any.}
Focus firstPlaceholderWithin(Focus f) {
  if (atPlaceholder(f)) return f;
  return nextSuchThat(atPlaceholder, f, size(f.path));
}

/*
 * Deletion (§4)
 */

@synopsis{Replace the selection by a hole of the sort expected at its position.}
Focus kill(Focus f) = replace(hole(slotSort(f)), f);

@synopsis{Promote the selection to replace its parent (§4).}
Focus promote(GrammarInfo g, Focus f) {
  if (canonTopmost(f)) return f;
  Focus p = goUp(f);
  if (just(Tree t) := fitInto(g, slotSort(p), f.sel)) {
    return replace(t, p);
  }
  return f;
}

