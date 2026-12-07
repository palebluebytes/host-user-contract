# Conformance domain: a seat's OFFERED DESKTOPS on the build-time path — `contract.display.desktops`,
# which `bindContractUsers` fills from the `desktop` mode parameter of every user it binds in a
# mode that carries one (ADR-0030).
#
# All synthetic, in the turnkey domain's style: each binding index is fabricated as PLAIN DATA
# around the repo-path fixtures, so nothing here builds a home. The claims are about what a seat
# is OFFERED — which names reach the option — never how the derivation is written.
{
  lib,
  toolkit,
  bindContractUsers,
  system,
}:
let
  inherit (toolkit) eval;
  inherit (toolkit.referenceUsers) portable;

  cliFixture = ./fixtures/reference-contract-package;
  guiFixture = ./fixtures/reference-contract-package-gui;
  fixtureFor = mode: if mode == "gui" then guiFixture else cliFixture;

  # A binding index exactly as `mkContractUser` emits it, `modeParams` included. `desktop` is the
  # user's declared gui parameter; null means the user runs no gui mode at all, so its index
  # carries no gui parameters (what `modeParamsOf` yields for a mode the user does not enable).
  mkIndex =
    {
      username,
      published,
      desktop ? null,
    }:
    {
      identity = portable.identity // {
        inherit username;
      };
      modes = published;
      modeParams = lib.genAttrs published (m: if m == "gui" then { inherit desktop; } else { });
      contractPackages = lib.genAttrs published fixtureFor;
    };

  bothModes = [
    "cli"
    "gui"
  ];

  source.contractUsers.${system} = {
    ada = mkIndex {
      username = "ada";
      published = bothModes;
      desktop = "niri";
    };
    # The same desktop as ada, so a seat binding both is offered it ONCE.
    bea = mkIndex {
      username = "bea";
      published = bothModes;
      desktop = "niri";
    };
    # A different desktop, so collapsing duplicates is not collapsing everything.
    cal = mkIndex {
      username = "cal";
      published = bothModes;
      desktop = "plasma";
    };
    # Runs gui but left the desktop to the seat: "" passes through, never a guessed name.
    dee = mkIndex {
      username = "dee";
      published = bothModes;
      desktop = "";
    };
    # Runs the terminal ALONE: no gui parameters to offer anything with.
    eli = mkIndex {
      username = "eli";
      published = [ "cli" ];
    };
  };

  # A seat binding users through the build-time path.
  seat =
    {
      users,
      modes ? [ "gui" ],
    }:
    (eval [
      { contract.modes = modes; }
      (bindContractUsers { inherit source users; })
    ]).contract.display;

  oneGuiUser = seat { users.ada = { }; };
  # Two users declaring one desktop, and a third declaring another.
  sharedSeat = seat {
    users = {
      ada = { };
      bea = { };
      cal = { };
    };
  };
  # A user that left the desktop empty, beside one that named it.
  emptyDeclared = seat {
    users = {
      ada = { };
      dee = { };
    };
  };
  # A cli-only user on a gui seat: bound, offering nothing.
  cliOnlyOnSeat = seat { users.eli = { }; };
  # Gui-capable users on a machine that declares no gui: selection binds them in cli, so the gui
  # parameter they declared is not this seat's business.
  guiUsersHeadless = seat {
    users = {
      ada = { };
      cal = { };
    };
    modes = [ ];
  };
  # A host writing the option itself. It is derived, so that is an eval error, not an override.
  hostWritten = builtins.tryEval (
    builtins.deepSeq
      (eval [
        { contract.modes = [ "gui" ]; }
        (bindContractUsers {
          inherit source;
          users.ada = { };
        })
        { contract.display.desktops = [ "sway" ]; }
      ]).contract.display.desktops
      true
  );
in
{
  assertions = [
    {
      name = "offered desktops: a user bound in gui offers the desktop it declared";
      ok = oneGuiUser.desktops == [ "niri" ];
    }
    {
      name = "offered desktops: an empty declaration passes through as \"\", for the seat to default";
      ok =
        lib.sort lib.lessThan emptyDeclared.desktops == [
          ""
          "niri"
        ];
    }
    {
      name = "offered desktops: a user bound only in cli contributes nothing";
      ok = cliOnlyOnSeat.desktops == [ ] && cliOnlyOnSeat.enabled;
    }
    {
      # The users DECLARED desktops, but the seat bound them in the floor: what they asked of a
      # graphical seat does not reach a machine that is not one.
      name = "offered desktops: gui users bound in cli, on a seat without gui, contribute nothing";
      ok = guiUsersHeadless.desktops == [ ];
    }
    {
      name = "offered desktops: duplicates collapse, distinct names survive";
      ok =
        lib.sort lib.lessThan sharedSeat.desktops == [
          "niri"
          "plasma"
        ];
    }
    {
      name = "offered desktops: the option is read-only — a host writing it is an eval error";
      ok = !hostWritten.success;
    }
  ];
}
