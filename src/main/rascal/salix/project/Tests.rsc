@synopsis{Tests for the projectional editing model: typing text token by token must yield
the same tree as parsing it, and the algebraic laws of Sufrin & de Moor must hold.}
module salix::project::Tests

import salix::project::Grammar;
import salix::project::Zipper;
import salix::project::Edit;
import salix::project::demo::Lang;
import ParseTree;
import util::Maybe;
import List;
import String;
import IO;
import Node;

bool shapeIs(Ed e, str want) {
  str got = shape(current(e));
  if (got != want) println("  got:  <got>\n  want: <want>\n  msg:  <e.msg> buffer: <e.buffer>");
  return got == want;
}

Config expCfg = defaultConfig(#Exp);
Config progCfg = defaultConfig(#start[Program]);

Ed typeText(Config cfg, Ed e, str text) {
  for (int c <- chars(text)) {
    e = apply(cfg, typeChar(stringChar(c)), e);
  }
  return apply(cfg, commitBuffer(), e);
}

Ed typeExp(str text) = typeText(expCfg, initEd(hole(sort("Exp"))), text);

Ed typeProg(str text) = typeText(progCfg, initEd(parse(#start[Program], "")), text);

bool sameAsParsed(Ed e, Tree parsed) {
  str got = shape(current(e));
  str want = shape(parsed);
  if (got != want) {
    println("  got:  <got>\n  want: <want>\n  text: <yieldWithHoles(current(e))>\n  msg:  <e.msg>");
  }
  return got == want;
}

bool expTyping(str text) = sameAsParsed(typeExp(text), parse(#Exp, text));
bool progTyping(str text) = sameAsParsed(typeProg(text), parse(#start[Program], text));

// §6: precedence parsing, entered left to right without navigation
test bool infixPrecedence() = expTyping("a*b+c*d");
test bool leftAssoc() = expTyping("a-b-c+d");
test bool mixed() = expTyping("a+b*c-d/e*f");
test bool prefixOp() = expTyping("-a*b+c");
test bool comparison() = expTyping("a+1\<b*2");
// §7: brackets
test bool brackets() = expTyping("(a+b)*(c+d)");
test bool nestedBrackets() = expTyping("((a))*((b+c)*d)");
// conditionals extend to the right (low priority), lambdas too
test bool conditionalExp() = expTyping("if a then b else b+a");
test bool lambda() = expTyping("\\a.b+c*d");
test bool lambdaPrefix() = expTyping("\\a.b+c*d");
// postfix: function calls with argument lists
test bool calls() = expTyping("f(a,b+c)*g()");
test bool callChain() = expTyping("f(a)(b)");
test bool strings() = expTyping("f(\"hello world\",x)");
test bool keywordsAtoms() = expTyping("true==false");

// statements, lists and keywords
test bool assignments() = progTyping("x = 1 + 2; y = x * 3;");
test bool printList() = progTyping("print a, b+c, f(d);");
test bool ifThen() = progTyping("if x \< 3 then y = 1; fi");
test bool ifThenElse() = progTyping("if x \< 3 then y = 1; else y = 2; z = 3; fi print y;");
test bool whileLoop() = progTyping("while i \< 10 do i = i + 1; print i; od");

// prefix entry, as in §5: operators first
test bool prefixEntry() = shapeIs(typeExp("+a b"), "add(var(a),var(b))");

// pasting text that parses is inserted as a whole
test bool pasteParses() {
  Ed e = apply(expCfg, pasteText("a + b * c"), initEd(hole(sort("Exp"))));
  return sameAsParsed(e, parse(#Exp, "a+b*c"));
}

// pasting text that does not parse as a whole is entered as typed
test bool pasteTyped() {
  Ed e = typeExp("a*b");
  e = apply(expCfg, pasteText("+c"), e);
  return sameAsParsed(e, parse(#Exp, "a*b+c"));
}

// tokens that do not fit become error tokens instead of being lost
test bool errorTokens() {
  Ed e = typeExp("f(#)");
  return /appl(skipped(_), [_, *_]) := current(e);
}

// backspace is the inverse of entry
test bool backspaceUndoesInfix() {
  Ed e = typeExp("a+");
  e = apply(expCfg, backspace(), e);
  return shapeIs(e, "var(a)");
}

test bool backspaceIntoBuffer() {
  Ed e = typeExp("abc");
  e = apply(expCfg, backspace(), e);
  return e.buffer == "ab" && isHole(current(e));
}

test bool backspaceThenRetype() {
  Ed e = typeExp("a+bc");
  e = apply(expCfg, backspace(), e);
  e = typeText(expCfg, e, "d*e");
  return sameAsParsed(e, parse(#Exp, "a+bd*e"));
}

test bool deleteListElement() {
  Ed e = typeProg("print a, b;");
  // select b, kill it, then remove the hole from the list
  e.focus = canon(focusAt(current(e), [0, 0, 0, 0, 1]));
  e = apply(progCfg, deleteSel(), e);
  e = apply(progCfg, deleteSel(), e);
  return sameAsParsed(e, parse(#start[Program], "print a;"));
}

test bool enterNewStatement() {
  Ed e = typeProg("x = 1;");
  e = apply(progCfg, newElement(), e);
  e = typeText(progCfg, e, "y = 2;");
  return sameAsParsed(e, parse(#start[Program], "x = 1; y = 2;"));
}

// inserting a production at a complete node is lossless (§4): the node becomes its first child.
// (Typing `(` here would be a call `(a+b)(...)`, since postfix operators take precedence.)
test bool wrapInBrackets() {
  Ed e = typeExp("a+b");
  e = apply(expCfg, selectRoot(), e);
  Production br = [ p | Production p <- expCfg.g.prefixProds["("] ][0];
  e = apply(expCfg, insertProd(br), e);
  e = typeText(expCfg, e, "*c");
  return sameAsParsed(e, parse(#Exp, "(a+b)*c"));
}

// configuration: without precedence (the paper's design of §5), operators apply to the selection
test bool noPrecedence() {
  Config c = expCfg;
  c.usePrecedence = false;
  Ed e = typeText(c, initEd(hole(sort("Exp"))), "a*b+c");
  return shape(current(e)) == "mul(var(a),add(var(b),var(c)))";
}

// configuration: a custom operation overrides the default interpretation
test bool customOp() {
  Config c = expCfg;
  c.custom = Maybe[Ed] (Config cfg, EditOp op, Ed e) {
    if (typeChar("x") := op) return just(apply(cfg, typeChar("y"), e));
    return nothing();
  };
  return shape(current(typeText(c, initEd(hole(sort("Exp"))), "x+x"))) == "add(var(y),var(y))";
}

// configuration: the example from doc/README.md, `;` also starts a new statement
test bool customSemicolon() {
  Config c = progCfg;
  c.custom = Maybe[Ed] (Config c2, EditOp op, Ed e) {
    if (typeChar(";") := op) return just(apply(c2, newElement(), defaultApply(c2, op, e)));
    return nothing();
  };
  Ed e = typeText(c, initEd(parse(#start[Program], "")), "x = 1;y = 2;");
  return shapeIs(e, "[assign(x,nat(1)),assign(y,nat(2)),?]") && isHole(e.focus.sel);
}

// configuration: postEdit can veto edits
test bool postEditVeto() {
  Config c = expCfg;
  c.postEdit = Ed (Config _, EditOp _, Ed old, Ed new) { return /prod(label("div", _), _, _) := current(new) ? old : new; };
  return shape(current(typeText(c, initEd(hole(sort("Exp"))), "a/b"))) != "div(var(a),var(b))";
}

/*
 * The laws of navigation (§3) and deletion (§4)
 */

list[Focus] allFoci(Tree t) {
  list[Focus] result = [];
  Focus f = canon(root(t));
  result += [f];
  f = next(f);
  while (!topmost(f) && size(result) < 1000) {
    result += [f];
    f = next(f);
  }
  return result;
}

Tree sample = unsetRec(parse(#start[Program], "x = f(a, b * c) + 1; if x \< 2 then print x, y; fi"));

test bool hostInvariant() = all(Focus f <- allFoci(sample), host(f) == sample);
test bool leftRight() = all(Focus f <- allFoci(sample), rightmost(f) ? true : goLeft(goRight(f)) == f);
test bool rightLeft() = all(Focus f <- allFoci(sample), leftmost(f) ? true : goRight(goLeft(f)) == f);
test bool upDown() = all(Focus f <- allFoci(sample), bottommost(f) ? true : goUp(goDown(f)) == f);
test bool downUp() = all(Focus f <- allFoci(sample), (canonTopmost(f) || !leftmost(f)) ? true : goDown(goUp(f)) == f);
test bool killReplace() = all(Focus f <- allFoci(sample), replace(f.sel, kill(f)) == f);
test bool prevNext() = all(Focus f <- allFoci(sample), canonTopmost(next(f)) ? true : prev(next(f)) == f);
test bool rawPathRoundTrip() = all(Focus f <- allFoci(sample), canon(focusAt(sample, rawPath(f))) == f);

int main(list[str] _) {
  lrel[str, value] tests = [
    <"infixPrecedence", infixPrecedence>, <"leftAssoc", leftAssoc>, <"mixed", mixed>,
    <"prefixOp", prefixOp>, <"comparison", comparison>, <"brackets", brackets>,
    <"nestedBrackets", nestedBrackets>, <"conditionalExp", conditionalExp>, <"lambda", lambda>,
    <"calls", calls>, <"callChain", callChain>, <"strings", strings>, <"keywordsAtoms", keywordsAtoms>,
    <"assignments", assignments>, <"printList", printList>, <"ifThen", ifThen>,
    <"ifThenElse", ifThenElse>, <"whileLoop", whileLoop>, <"prefixEntry", prefixEntry>,
    <"pasteParses", pasteParses>, <"pasteTyped", pasteTyped>, <"errorTokens", errorTokens>,
    <"backspaceUndoesInfix", backspaceUndoesInfix>, <"backspaceIntoBuffer", backspaceIntoBuffer>,
    <"backspaceThenRetype", backspaceThenRetype>, <"deleteListElement", deleteListElement>,
    <"enterNewStatement", enterNewStatement>, <"wrapInBrackets", wrapInBrackets>,
    <"noPrecedence", noPrecedence>, <"customOp", customOp>, <"customSemicolon", customSemicolon>, <"postEditVeto", postEditVeto>,
    <"hostInvariant", hostInvariant>, <"leftRight", leftRight>, <"rightLeft", rightLeft>,
    <"upDown", upDown>, <"downUp", downUp>, <"killReplace", killReplace>, <"prevNext", prevNext>,
    <"rawPathRoundTrip", rawPathRoundTrip>
  ];
  int failed = 0;
  for (<str name, value t> <- tests) {
    bool ok = false;
    try {
      if (bool() tf := t) ok = tf();
    }
    catch value ex: {
      println("  exception: <ex>");
    }
    println("<ok ? "ok  " : "FAIL"> <name>");
    if (!ok) failed += 1;
  }
  println("<size(tests) - failed>/<size(tests)> passed");
  return failed;
}
