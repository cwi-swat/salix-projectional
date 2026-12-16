@synopsis{End-to-end test of the Salix application: messages are sent exactly as salix.js sends them.}
module salix::project::TestsApp

import salix::project::demo::Lang;
import salix::project::Editor;
import salix::project::Edit;
import salix::project::View;
import salix::project::Grammar;
import salix::App;
import salix::Core;
import salix::Node;
import ParseTree;
import IO;
import String;
import List;

private str latestShape = "";

private int findHandle(Node n, str event, str cls) {
  for (/Node h:hnode(element()) := n, contains(h.attrs["class"] ? "", cls), event in h.events) {
    return h.events[event].handle.id;
  }
  return -1;
}

test bool appRoundTrip() {
  Config cfg = defaultConfig(#start[Program]);
  Tree initial = parse(#start[Program], "x = 1; if x \< 2 then print \"\<b\>\"; fi");
  str appId = "testApp";
  app = projectionalApp(cfg, initial, appId = appId, onChange = void(Tree t) { latestShape = shape(t); });

  // the first page escapes the program text
  str page = escapedHtml(app.rr(boot()).doc);
  if (!contains(page, "x &lt; 2") || !contains(page, "&quot;&lt;b&gt;&quot;")) {
    println("  page not escaped");
    return false;
  }
  app.rr(begin());

  // find the handle of the keydown event of the editor, as salix.js would
  switchTo(appId);
  Node v = render(<initEd(initial), [], []>, void(Model m) { editorView(cfg, "", m.ed); });
  switchFrom(appId);
  int keyId = findHandle(v, "keydown", "proj-editor");

  for (str k <- ["Enter", *[ stringChar(c) | int c <- chars("y = x*(x+1); ") ], "Enter", *[ stringChar(c) | int c <- chars("print \"a b\",y;") ]]) {
    app.rr(message(("type": "string", "id": keyId, "value": k)));
  }
  str want = shape(parse(#start[Program], "x = 1; if x \< 2 then print \"\<b\>\"; fi y = x*(x+1); print \"a b\", y;"));
  bool typed = latestShape == want;
  if (!typed) println("  got:  <latestShape>\n  want: <want>");

  // undo the last edit: the closing `;` of print
  app.rr(message(("type": "string", "id": keyId, "value": "C-z")));
  return typed && latestShape != want && contains(latestShape, "print");
}

int main(list[str] _) {
  bool ok = appRoundTrip();
  println("<ok ? "ok  " : "FAIL"> appRoundTrip");
  return ok ? 0 : 1;
}
