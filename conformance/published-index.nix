# Conformance domain: a followed tree's PUBLISHED INDEX, read at runtime through its owner
# (./published.nix). A follow asks the index one question — "does it publish mode M on system S?" —
# and the answer must carry the same version gate the host applies to the pinned index at eval
# time, so a newer signed tree on another compatibility line is a failed follow, not a build.
#
# Two seams, both VM-free: the kernel the reader executes (`whyNoHome`, eval-time claims over
# literal indexes), and the shipped reader itself (`contract-index-publishes`, run in a build over
# the same three indexes) — so the program a follow calls is proven, not only the function behind it.
{
  lib,
  pkgs,
  published,
  contractVersion,
}:
let
  # Literal indexes, not rendered ones: the expected answers come from the files as written.
  index = version: {
    inherit version;
    systems."x86_64-linux" = {
      modes = [
        "cli"
        "gui"
      ];
      modeParams = { };
      excludedModes = [ ];
      homes = [ "cli" ];
    };
  };
  current = index contractVersion;
  # The second question set: a gui user on two systems — one naming a desktop (and a parameter no
  # mode declares), one carrying no parameters at all, as an index baked before they existed.
  twoSystems = version: {
    inherit version;
    systems = {
      "x86_64-linux" = {
        modes = [
          "cli"
          "gui"
        ];
        modeParams.gui = {
          desktop = "sway";
          wallpaper = "mauve";
        };
        excludedModes = [ ];
        homes = [
          "cli"
          "gui"
        ];
      };
      "aarch64-linux" = {
        modes = [ "cli" ];
        excludedModes = [ ];
        homes = [ "cli" ];
      };
    };
  };
  gui = twoSystems contractVersion;
  refused = v: !(builtins.tryEval (builtins.deepSeq v v)).success;
  # Off every line this repo will plausibly reach, as ./contract-package.nix does for a manifest.
  foreign = index "999.0.0";

  ask = published.whyNoHome;
  foreignWhy = ask foreign "x86_64-linux" "cli";

  indexReader = published.mkIndexReader pkgs;
  reader = "${indexReader}/bin/contract-index-publishes";
  paramsReader = "${indexReader}/bin/contract-index-mode-params";
  homesReader = "${indexReader}/bin/contract-index-homes";
  file = name: value: pkgs.writeText "${name}-published.json" (builtins.toJSON value);
  readerProof =
    pkgs.runCommand "contract-index-reader"
      {
        nativeBuildInputs = [ pkgs.nix ];
      }
      ''
        export HOME=$PWD NIX_STATE_DIR=$PWD/nix/var NIX_STORE_DIR=/nix/store

        echo "# a published mode: yes, silently"
        ${reader} ${file "current" current} x86_64-linux cli

        echo "# a mode the index does not publish there: no, saying which"
        if ${reader} ${file "current" current} x86_64-linux gui 2>err; then
          echo "FAIL: an unpublished mode was reported published" >&2; exit 1
        fi
        grep -q "publishes no gui home for x86_64-linux" err || { cat err >&2; exit 1; }

        echo "# a system the index says nothing about: no"
        if ${reader} ${file "current" current} aarch64-linux cli 2>err; then
          echo "FAIL: a mode on an unpublished system was reported published" >&2; exit 1
        fi
        grep -q "publishes no cli home for aarch64-linux" err || { cat err >&2; exit 1; }

        echo "# an index on another compatibility line: refused, naming both versions"
        if ${reader} ${file "foreign" foreign} x86_64-linux cli 2>err; then
          echo "FAIL: an index of an incompatible version was read" >&2; exit 1
        fi
        grep -qF '"999.0.0"' err && grep -qF '"${contractVersion}"' err || { cat err >&2; exit 1; }

        echo "# a mode's parameters: the index's own, as JSON"
        [ "$(${paramsReader} ${file "gui" gui} x86_64-linux gui)" = '{"desktop":"sway"}' ] ||
          { echo "FAIL: wrong gui parameters on x86_64-linux" >&2; exit 1; }

        echo "# a parameter the index does not carry: the registry's default"
        [ "$(${paramsReader} ${file "gui" gui} aarch64-linux gui)" = '{"desktop":""}' ] ||
          { echo "FAIL: the registry default was not filled" >&2; exit 1; }

        echo "# a mode with no parameters: an empty object"
        [ "$(${paramsReader} ${file "gui" gui} x86_64-linux cli)" = '{}' ] ||
          { echo "FAIL: cli carried parameters" >&2; exit 1; }

        echo "# parameters off another compatibility line: refused, naming both versions"
        if ${paramsReader} ${file "foreign-gui" (twoSystems "999.0.0")} x86_64-linux gui >out 2>err; then
          echo "FAIL: parameters were read off an incompatible index" >&2; exit 1
        fi
        [ ! -s out ] || { echo "FAIL: a refused read printed parameters" >&2; exit 1; }
        grep -qF '"999.0.0"' err && grep -qF '"${contractVersion}"' err || { cat err >&2; exit 1; }

        echo "# every system/home pair, one per line"
        printf '%s\n' "aarch64-linux cli" "x86_64-linux cli" "x86_64-linux gui" > want
        ${homesReader} ${file "gui" gui} > got
        diff want got || { echo "FAIL: wrong home list" >&2; exit 1; }

        echo "# homes off another compatibility line: refused, naming both versions"
        if ${homesReader} ${file "foreign-gui" (twoSystems "999.0.0")} >out 2>err; then
          echo "FAIL: homes were listed off an incompatible index" >&2; exit 1
        fi
        [ ! -s out ] || { echo "FAIL: a refused read listed homes" >&2; exit 1; }
        grep -qF '"999.0.0"' err && grep -qF '"${contractVersion}"' err || { cat err >&2; exit 1; }

        echo "published index reader OK"; touch $out
      '';
in
{
  assertions = [
    {
      name = "published index: a mode it publishes on this system has nothing in the way";
      ok = ask current "x86_64-linux" "cli" == null;
    }
    {
      name = "published index: a mode it does not publish on this system is refused, by name";
      ok = lib.hasInfix "publishes no gui home for x86_64-linux" (ask current "x86_64-linux" "gui");
    }
    {
      name = "published index: a system it says nothing about publishes nothing";
      ok = lib.hasInfix "publishes no cli home for aarch64-linux" (ask current "aarch64-linux" "cli");
    }
    {
      # The host's eval-time gate, at runtime: the answer is a refusal naming both versions, even
      # though the index DOES list the mode — its fields are on a line this reader does not speak.
      name = "published index: an index on another compatibility line is refused, naming both versions";
      ok =
        foreignWhy != null
        && lib.hasInfix ''"999.0.0"'' foreignWhy
        && lib.hasInfix ''"${contractVersion}"'' foreignWhy;
    }
    {
      name = "published index: a mode's parameters are the ones the index carries for it";
      ok = published.modeParamsIn gui "x86_64-linux" "gui" == { desktop = "sway"; };
    }
    {
      # The registry's default, not a reader's own fallback: gui's `desktop` defaults to "".
      name = "published index: a parameter the index does not carry takes the registry's default";
      ok = published.modeParamsIn gui "aarch64-linux" "gui" == { desktop = ""; };
    }
    {
      name = "published index: a mode declaring no parameters has none";
      ok = published.modeParamsIn gui "x86_64-linux" "cli" == { };
    }
    {
      name = "published index: an index on another compatibility line has no mode parameters to read";
      ok = refused (published.modeParamsIn (twoSystems "999.0.0") "x86_64-linux" "gui");
    }
    {
      name = "published index: it lists every system and home pair it publishes";
      ok =
        published.homesIn gui == [
          {
            system = "aarch64-linux";
            mode = "cli";
          }
          {
            system = "x86_64-linux";
            mode = "cli";
          }
          {
            system = "x86_64-linux";
            mode = "gui";
          }
        ];
    }
    {
      name = "published index: an index publishing no system lists no homes";
      ok = published.homesIn { version = contractVersion; } == [ ];
    }
    {
      name = "published index: an index on another compatibility line has no homes to list";
      ok = refused (published.homesIn (twoSystems "999.0.0"));
    }
  ];

  drvs = {
    publishedIndexReader = readerProof;
  };
}
