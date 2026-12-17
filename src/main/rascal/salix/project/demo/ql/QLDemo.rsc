@synopsis{A projectional editor for tiny-ql, with its type checker and name resolver hooked up.}
@description{
The language services of `Services` (tiny-ql's `check` and `resolve`, unchanged) run on every edit:
errors and warnings are underlined and listed under Problems (F8 goes to the next one), the
selected question name or variable shows its type and highlights its definition and uses,
F12 goes to the definition, and the outline lists the questions.

From a Rascal REPL:
```rascal
import salix::project::demo::ql::QLDemo;
s = qlDemo();      // serves at http://localhost:9079
s.stop();
```
Or headless: `java -cp rascal.jar:salix-core.jar:rascal-lsp.jar org.rascalmpl.shell.RascalShell salix::project::demo::ql::QLDemo`.
}
module salix::project::demo::ql::QLDemo

// Only the syntax is imported here (not extended by Check), so the editor's grammar does not
// contain the type checker's internal `*unknown*` type.
import salix::project::demo::ql::Syntax;
import salix::project::demo::ql::Services;
import salix::project::Project;

import ParseTree;
import IO;
import util::Webserver;

loc example = |project://salix-projectional/src/main/rascal/salix/project/demo/ql/tax.myql|;

Analyses qlAnalyses(loc origin = example) = analyses(services = qlServices(), origin = origin);

Config qlConfig() = defaultConfig(#start[Form]);

tuple[void () serve, void () stop] qlDemo(loc host = |http://localhost:9079|) {
  s = serveEditor(qlConfig(), parse(#start[Form], example), host, title = "Projectional editor: tiny-ql", an = qlAnalyses());
  s.serve();
  return s;
}

@synopsis{Edit a QL file in place, with the analyses.}
tuple[void () serve, void () stop] editQL(loc file, loc host = |http://localhost:9079|) {
  s = editFile(#start[Form], file, host, cfg = qlConfig(), services = qlServices());
  s.serve();
  return s;
}

@synopsis{Headless entry point: serves the demo at http://localhost:9079 until the process is killed.}
int main(list[str] _) {
  loc host = |http://localhost:9079|;
  println("Serving the tiny-ql editor at <host>");
  util::Webserver::serve(host, projectionalWebApp(qlConfig(), parse(#start[Form], example),
    title = "Projectional editor: tiny-ql", an = qlAnalyses()).callback, asDaemon = false);
  return 0;
}
