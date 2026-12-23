# The greeter's Python programs, packaged one way: each a file of its own, so the Python linter
# reads it, standard library only plus the framing module they share (./greetd_framing.py), which
# rides in the interpreter they run under. Used for the broker and the bind socket's server
# (./broker.nix), and for the tests' bind client (../conformance/bind-client.nix).
{ pkgs }:
let
  framing = pkgs.python3.pkgs.toPythonModule (
    pkgs.runCommand "contract-greetd-framing" { } ''
      install -Dm644 ${./greetd_framing.py} $out/${pkgs.python3.sitePackages}/greetd_framing.py
    ''
  );
  python = pkgs.python3.withPackages (_: [ framing ]);
in
{
  inherit (python) interpreter;

  # program <name> <file> <replacements>: `<file>` as `bin/<name>`, each placeholder in
  # `replacements` (`{ "@x@" = value; }`) written over with its value.
  program =
    name: file: replacements:
    pkgs.writeTextFile {
      inherit name;
      destination = "/bin/${name}";
      executable = true;
      text =
        "#!${python.interpreter}\n"
        + builtins.replaceStrings (builtins.attrNames replacements) (builtins.attrValues replacements) (
          builtins.readFile file
        );
      meta.mainProgram = name;
    };
}
