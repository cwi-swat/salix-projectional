@synopsis{The tiny-ql IDE services (cf. tiny-ql's IDE.rsc), as LSP language services for the projectional editor.}
@description{
The summary uses tiny-ql's unchanged `check` (type checker) and `resolve` (name resolver): messages,
use-to-definition links, and the type of every use as documentation. The outline lists the questions.
}
module salix::project::demo::ql::Services

import salix::project::demo::ql::Syntax;
import salix::project::demo::ql::Check;
import salix::project::demo::ql::Resolve;

import util::LanguageServer;
import ParseTree;
import Message;

Summary qlSummary(loc origin, Tree input) {
  if (start[Form] form := input, form has top, form.top has questions) {
    RefGraph g = resolve(form);
    TEnv env = collect(form.top);
    return summary(origin,
      messages = { <m.at, m> | Message m <- check(form) },
      definitions = g.useDef,
      documentation = { <u, "<x>: <t>"> | <loc u, str x> <- g.uses, <x, Type t> <- env });
  }
  return summary(origin);
}

list[DocumentSymbol] qlOutline(Tree input) {
  if (start[Form] form := input, form has top, form.top has questions) {
    return [ symbol("<form.top.title>"[1..-1], \module(), form.src,
        children = [ symbol("<q.name>: <q.\type>", \class(), q.src, selection = q.name.src) | /Question q := form, q has prompt ]) ];
  }
  return [];
}

set[LanguageService] qlServices() = {
  analysis(qlSummary, providesImplementations = false),
  documentSymbol(qlOutline)
};
