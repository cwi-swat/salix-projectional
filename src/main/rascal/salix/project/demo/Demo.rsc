@synopsis{Run the projectional editor on the demo language.}
@description{
From a Rascal REPL:
```rascal
import salix::project::demo::Demo;
s = demo();      // serves at http://localhost:9077
s.stop();
```
Or headless: `java -cp rascal.jar:salix-core.jar org.rascalmpl.shell.RascalShell salix::project::demo::Demo`.
}
module salix::project::demo::Demo

import salix::project::demo::Lang;
import salix::project::Project;
import ParseTree;
import IO;
import util::Webserver;
import salix::App;

str example =
  "x = 1;
  'print x + 2 * f(x, \"two\");
  'if x \< 3 then
  '  y = x * (x + 1);
  'fi
  '";

tuple[void () serve, void () stop] demo(loc host = |http://localhost:9077|) {
  Config cfg = defaultConfig(#start[Program]);
  s = serveEditor(cfg, parse(#start[Program], example), host, title = "Projectional editor: demo language");
  s.serve();
  return s;
}

@synopsis{An expression-only editor, starting from a hole: try typing `a*b+c*d` or `(a+b)*c`.}
tuple[void () serve, void () stop] expDemo(loc host = |http://localhost:9078|) {
  Config cfg = defaultConfig(#Exp);
  s = serveEditor(cfg, emptyTree(cfg, sort("Exp")), host, title = "Projectional editor: expressions");
  s.serve();
  return s;
}

@synopsis{Headless entry point: serves the demo at http://localhost:9077 until the process is killed.}
int main(list[str] _) {
  loc host = |http://localhost:9077|;
  util::Webserver::serve(host, projectionalWebApp(defaultConfig(#start[Program]), parse(#start[Program], example),
    title = "Projectional editor: demo language").callback, asDaemon = false);
  println("Serving the demo editor at <host>");
  return 0;
}
