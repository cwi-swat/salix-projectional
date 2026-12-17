@synopsis{Tests of the analysis hookup, with tiny-ql's checker and resolver.}
module salix::project::demo::ql::TestsQL

import salix::project::demo::ql::Syntax;
import salix::project::demo::ql::Services;
import salix::project::Project;
import salix::project::Analysis;
import salix::project::Grammar;
import salix::project::Zipper;
import salix::project::View;

import salix::Core;
import salix::Node;
import util::LanguageServer;
import ParseTree;
import Message;
import util::Maybe;
import IO;
import String;
import List;
import Set;

str sample = "form \"Tax\" { \"Bought?\" hasBought: boolean \"Price?\" price: integer = 3 * y if (hasBought) { \"Debt?\" debt: integer = price + hasBought } else \"Q\" q: string }";

Config qlCfg() = defaultConfig(#start[Form]);

Analyses qlAn() = analyses(services = qlServices());

void noChange(Tree _) { return; }

Model send(Model m, list[Msg] msgs) {
  for (Msg msg <- msgs) m = update(qlCfg(), msg, m, noChange, an = qlAn());
  return m;
}

list[Msg] keys(str s) = [ keyMsg(stringChar(c)) | int c <- chars(s) ];

@synopsis{The model after typing `src` into an empty form.}
Model typed(str src) = send(initModel(hole(\start(sort("Form"))), an = qlAn()), keys(src) + [keyMsg(" ")]);

@synopsis{Raw paths of the (outermost) nodes whose text is `x`, in text order.}
list[list[int]] pathsOf(Ide i, str x)
  = [ i.paths[s] | Span s <- sort(toList(i.paths<0>)), yieldWithHoles(nodeAt(i, i.paths[s])) == x ];

bool report(bool ok, str what) {
  if (!ok) println("  <what>");
  return ok;
}

test bool qlTyping() {
  Model m = typed(sample);
  return report(shape(current(m.ed)) == shape(parse(#start[Form], sample)),
    "got <shape(current(m.ed))>");
}

test bool messagesPlaced() {
  Ide i = typed(sample).ide;
  set[str] atY = { m.msg | Message m <- i.messages[i.spans[pathsOf(i, "y")[0]]] };
  set[str] atHasBought = { m.msg | list[int] p <- pathsOf(i, "hasBought"), Message m <- i.messages[i.spans[p]] };
  return report(atY == {"undefined question", "invalid operand"}, "at y: <atY>")
    && report(atHasBought == {"invalid operand"}, "at hasBought: <atHasBought>")
    && report(i.unplaced == [], "unplaced: <i.unplaced>");
}

test bool sameMessagesAsParsed() {
  Ide i = typed(sample).ide;
  Ide j = analyze(qlServices(), parse(#start[Form], sample));
  return report({ m.msg | <_, m> <- i.messages } == { m.msg | <_, m> <- j.messages }, "<i.messages> vs <j.messages>");
}

test bool definitionsAndUses() {
  Ide i = typed(sample).ide;
  list[list[int]] hb = pathsOf(i, "hasBought"); // the definition, then two uses
  set[Span] uses = { i.spans[p] | p <- hb[1..] };
  return report(size(hb) == 3, "hasBought at <hb>")
    && report({ d | Span u <- uses, Span d <- i.definitions[u] } == {i.spans[hb[0]]}, "definitions <i.definitions>")
    && report(i.references[i.spans[hb[0]]] == uses, "references <i.references>");
}

test bool selectionInfoOfUse() {
  Model m = typed(sample);
  list[list[int]] hb = pathsOf(m.ide, "hasBought");
  m = send(m, [clickMsg(hb[2])]);
  return report(m.sel.hovers == {"hasBought: boolean"}, "hovers <m.sel.hovers>")
    && report(m.sel.related == { m.ide.spans[p] | p <- hb }, "related <m.sel.related>")
    && report([ x.msg | x <- m.sel.messages ] == ["invalid operand"], "messages <m.sel.messages>");
}

test bool gotoDefinitionKey() {
  Model m = typed(sample);
  list[list[int]] hb = pathsOf(m.ide, "hasBought");
  m = send(m, [clickMsg(hb[1]), keyMsg("F12")]);
  return report(m.ide.spans[rawPath(m.ed.focus)] == m.ide.spans[hb[0]], "selected <rawPath(m.ed.focus)>, want <hb[0]>");
}

test bool nextProblemKeys() {
  Model m = typed(sample);
  list[int] y = pathsOf(m.ide, "y")[0];
  list[int] hb = pathsOf(m.ide, "hasBought")[2];
  m = send(m, [keyMsg("Home"), keyMsg("F8")]);
  bool first = m.ide.spans[rawPath(m.ed.focus)] == m.ide.spans[y];
  m = send(m, [keyMsg("F8")]);
  bool second = m.ide.spans[rawPath(m.ed.focus)] == m.ide.spans[hb];
  m = send(m, [keyMsg("S-F8")]);
  bool back = m.ide.spans[rawPath(m.ed.focus)] == m.ide.spans[y];
  return report(first && second && back, "<first> <second> <back>");
}

test bool fixingRemovesMessage() {
  Model m = typed(sample);
  list[int] y = pathsOf(m.ide, "y")[0];
  m = send(m, [clickMsg(y), keyMsg("Delete")] + keys("4 "));
  return report({ x.msg | <_, x> <- m.ide.messages } == {"invalid operand"}, "<m.ide.messages>");
}

test bool outline() {
  list[OutlineItem] items = typed(sample).ide.outline;
  if ([item("Tax", "module", _, just(_), [item("hasBought: boolean", _, _, just(_), _), _, _, _])] := items) return true;
  return report(false, "<items>");
}

test bool incompleteForms() {
  // analyses run on trees with holes, and on a form that is a hole
  Model m = send(initModel(hole(\start(sort("Form"))), an = qlAn()), keys("form \"F\" { \"A\" a: integer = b + "));
  Ide h = analyze(qlServices(), hole(\start(sort("Form"))));
  return report(m.ide.active && m.ide.unplaced == [], "unplaced <m.ide.unplaced>")
    && report("undefined question" in { x.msg | <_, x> <- m.ide.messages }, "<m.ide.messages>")
    && report(h.messages == {} && h.unplaced == [], "hole form <h>");
}

test bool failingServiceReported() {
  Services svcs = { checker(set[Message] (Tree _) { throw "boom"; }) };
  Ide i = analyze(svcs, parse(#start[Form], sample));
  if ([error(/boom/, _)] := i.unplaced) return true;
  return report(false, "<i.unplaced>");
}

test bool messagesAtHolesOptional() {
  Tree t = current(typed("form \"F\" { \"A\" a: integer = ").ed);
  Services svcs = { checker(set[Message] (Tree x) { return { warning("hole", h.src) | /Tree h := x, isHole(h) }; }) };
  return report(analyze(svcs, t).messages != {}, "with")
    && report(analyze(svcs, t, atHoles = false).messages == {}, "without");
}

test bool focusServices() {
  // Focus-based services see the selected node first, then its ancestors
  Services svcs = qlServices() + {
    hover(set[str] (list[Tree] f) { return {"<size(f)> deep, <f[0]>"}; }),
    definition(set[loc] (list[Tree] f) { return { q.name.src | /Question q := f[-1], q has prompt, "<q.name>" == "debt" }; })
  };
  Model m = typed(sample);
  list[int] y = pathsOf(m.ide, "y")[0];
  SelInfo s = selectionInfo(svcs, m.ide, y);
  return report("<size(y) + 1> deep, y" in s.hovers, "<s.hovers>")
    && report({ yieldWithHoles(nodeAt(m.ide, m.ide.paths[d])) | d <- s.definitions } == {"debt"}, "<s.definitions>");
}

test bool viewShowsDiagnostics() {
  Model m = typed(sample);
  m = send(m, [clickMsg(pathsOf(m.ide, "hasBought")[1])]);
  Node v = render(m, void(Model x) { editorView(qlCfg(), "", x.ed, ideInfo = x.ide, sel = x.sel); });
  list[str] classes = [ h.attrs["class"] | /Node h:hnode(element()) := v, "class" in h.attrs ];
  bool diag = any(str c <- classes, contains(c, "diag-error"));
  int related = size([ c | str c <- classes, contains(c, "related") ]);
  bool panels = any(str c <- classes, c == "proj-problems") && any(str c <- classes, c == "proj-outline");
  return report(diag && related == 3 && panels, "diag <diag>, related <related>, panels <panels>");
}

int main(list[str] _) {
  int passed = 0;
  list[tuple[str, bool ()]] tests = [
    <"qlTyping", qlTyping>, <"messagesPlaced", messagesPlaced>, <"sameMessagesAsParsed", sameMessagesAsParsed>,
    <"definitionsAndUses", definitionsAndUses>, <"selectionInfoOfUse", selectionInfoOfUse>,
    <"gotoDefinitionKey", gotoDefinitionKey>, <"nextProblemKeys", nextProblemKeys>,
    <"fixingRemovesMessage", fixingRemovesMessage>, <"outline", outline>, <"incompleteForms", incompleteForms>,
    <"failingServiceReported", failingServiceReported>, <"messagesAtHolesOptional", messagesAtHolesOptional>,
    <"focusServices", focusServices>, <"viewShowsDiagnostics", viewShowsDiagnostics>];
  for (<str name, bool () t> <- tests) {
    bool ok = false;
    try ok = t();
    catch value x: println("  exception: <x>");
    println("<ok ? "ok  " : "FAIL"> <name>");
    if (ok) passed += 1;
  }
  println("<passed>/<size(tests)> passed");
  return passed == size(tests) ? 0 : 1;
}
