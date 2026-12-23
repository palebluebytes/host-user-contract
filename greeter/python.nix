# The greeter's Python programs, packaged one way: each a file of its own, so the Python linter
# reads it, standard library only plus the modules they share, which ride in the interpreter they
# run under: greetd's framing (./greetd_framing.py), the line a person reads while a home arrives
# (./progress.py), the reader of Nix's log behind it (./nix_log.py) and what tells the broker of it
# (./reporter.py). Used for the broker and the servers of the greeter's sockets (./broker.nix), and
# for the tests' bind client (../conformance/bind-client.nix).
{ pkgs }:
let
  modules = pkgs.python3.pkgs.toPythonModule (
    pkgs.runCommand "contract-greeter-modules" { } ''
      site=$out/${pkgs.python3.sitePackages}
      install -Dm644 ${./greetd_framing.py} $site/greetd_framing.py
      install -Dm644 ${./nix_log.py} $site/nix_log.py
      install -Dm644 ${./progress.py} $site/progress.py
      install -Dm644 ${./reporter.py} $site/reporter.py
    ''
  );
  python = pkgs.python3.withPackages (_: [ modules ]);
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
