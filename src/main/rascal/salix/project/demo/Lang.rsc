@synopsis{A small demo language: the expressions of Sufrin & de Moor's paper plus statements.}
module salix::project::demo::Lang

layout Layout = [\ \t\n\r]* !>> [\ \t\n\r];

lexical Id = ([a-z][a-zA-Z0-9]* !>> [a-zA-Z0-9]) \ Keywords;
lexical Num = [0-9]+ !>> [0-9];
lexical Str = [\"] ![\"]* [\"];

keyword Keywords = "if" | "then" | "else" | "fi" | "while" | "do" | "od" | "print" | "true" | "false";

start syntax Program = Stat* stats;

syntax Stat
  = assign: Id var "=" Exp val ";"
  | print: "print" {Exp ","}* args ";"
  | ifThen: "if" Exp cond "then" Stat* body "fi"
  | ifThenElse: "if" Exp cond "then" Stat* body "else" Stat* orElse "fi"
  | whileDo: "while" Exp cond "do" Stat* body "od"
  ;

syntax Exp
  = var: Id
  | nat: Num
  | string: Str
  | \true: "true"
  | \false: "false"
  | bracket "(" Exp ")"
  | call: Exp fun "(" {Exp ","}* args ")"
  > neg: "-" Exp
  > left (mul: Exp "*" Exp | div: Exp "/" Exp)
  > left (add: Exp "+" Exp | sub: Exp "-" Exp)
  > non-assoc (lt: Exp "\<" Exp | eq: Exp "==" Exp)
  > cond: "if" Exp "then" Exp "else" Exp
  > lambda: "\\" Id "." Exp
  ;
