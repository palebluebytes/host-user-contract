# Conformance domain: a seat's REQUESTED DESKTOPS on the build-time path —
# `contract.display.requestedDesktops`, filled, keyed by user, from the `desktop` mode parameter of
# every account a bind realizes in a mode that carries one (ADR-0030).
#
# All synthetic, in the turnkey domain's style: each binding index is fabricated as PLAIN DATA
# around the repo-path fixtures (the toolkit's `mkIndex`), so nothing here builds a home. The claims
# are about what a seat is ASKED for — which users reach the option, with which value — never how
# the derivation is written.
{
  lib,
  toolkit,
}:
let
  inherit (toolkit)
    eval
    mkIndex
    mkUser
    bindMember
    ;
  inherit (toolkit.referenceUsers) portable;

  # An index for one synthetic user. `desktop` is the user's declared gui parameter; null means the
  # user runs no gui mode at all, so its index carries no gui parameters (what `modeParamsOf`
  # yields for a mode the user does not enable).
  indexFor =
    {
      username,
      published,
      desktop ? null,
    }:
    mkIndex {
      identity = portable.identity // {
        inherit username;
      };
      inherit published;
      modeParams = lib.genAttrs published (m: if m == "gui" then { inherit desktop; } else { });
    };

  bothModes = [
    "cli"
    "gui"
  ];

  indexes = {
    ada = indexFor {
      username = "ada";
      published = bothModes;
      desktop = "niri";
    };
    # The same desktop as ada: each is still asked for under its own name.
    bea = indexFor {
      username = "bea";
      published = bothModes;
      desktop = "niri";
    };
    cal = indexFor {
      username = "cal";
      published = bothModes;
      desktop = "plasma";
    };
    # Runs gui but left the desktop to the seat: "" passes through, never a guessed name.
    dee = indexFor {
      username = "dee";
      published = bothModes;
      desktop = "";
    };
    # Runs the terminal ALONE: no gui parameters to ask with.
    eli = indexFor {
      username = "eli";
      published = [ "cli" ];
    };
    # An index baked before `modeParams` existed: it publishes gui but carries no parameters.
    fay = mkIndex {
      identity = portable.identity // {
        username = "fay";
      };
      published = bothModes;
    };
  };

  # A seat binding users through the build-time path, plus whatever else the host says.
  seat =
    {
      users,
      modes ? [ "gui" ],
      extra ? [ ],
    }:
    (eval (
      [
        { contract.modes = modes; }
      ]
      ++ lib.mapAttrsToList (
        u: affordances:
        bindMember {
          index = indexes.${u};
          inherit affordances;
        }
      ) users
      ++ extra
    )).contract.display;

  threeUsers = seat {
    users = {
      ada = { };
      bea = { };
      cal = { };
    };
  };
  emptyDeclared = seat { users.dee = { }; };
  # A cli-only user on a gui seat: bound, asking for nothing.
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
  # A user whose index predates `modeParams`, bound in gui: the bind fills the registry default.
  legacyIndex = seat { users.fay = { }; };
  # An account the host assembled by hand, bound by no index, in gui, beside one a bind wrote:
  # nothing asked for the hand-made one.
  handMade = seat {
    users.ada = { };
    extra = [ (mkUser "zed" { mode = "gui"; }) ];
  };

  fails = v: !(builtins.tryEval (builtins.deepSeq v true)).success;
  # The POSITIVE CONTROL for both write claims below: the same seat, unwritten, evaluates. Without
  # it a missing option would fail too, and "is an eval error" would hold for the wrong reason.
  unwrittenEvaluates = !fails (seat { users.ada = { }; }).requestedDesktops;
  # A host writing the seat-wide option itself. It is derived, so that is an eval error.
  hostWritesOption =
    fails
      (seat {
        users.ada = { };
        extra = [ { contract.display.requestedDesktops.ada = "sway"; } ];
      }).requestedDesktops;
  # A host writing THROUGH the per-account field the option derives from. The bind owns it, so a
  # second definition is an eval error rather than a way to put words in a user's mouth.
  hostWritesAccount =
    fails
      (seat {
        users.ada = { };
        extra = [ { contract.users.ada.modeParams.desktop = "sway"; } ];
      }).requestedDesktops;
  # The same write at a HIGHER priority. `types.unique` would let this through — the module system
  # drops the bind's definition before the type merges — so it is the case the held posture is for.
  hostForcesAccount =
    fails
      (seat {
        users.ada = { };
        extra = [ { contract.users.ada.modeParams = lib.mkForce { desktop = "sway"; }; } ];
      }).requestedDesktops;
  # …and through the per-account desktop the option is read from, forced.
  hostForcesAccountDesktop =
    fails
      (seat {
        users.ada = { };
        extra = [ { contract.users.ada.requestedDesktop = lib.mkForce "sway"; } ];
      }).requestedDesktops;
in
{
  assertions = [
    {
      name = "requested desktops: each user bound in gui appears under its own name, with what it declared";
      ok =
        threeUsers.requestedDesktops == {
          ada = "niri";
          bea = "niri";
          cal = "plasma";
        };
    }
    {
      name = "requested desktops: an empty declaration passes through as \"\", for the seat to default";
      ok =
        emptyDeclared.requestedDesktops == {
          dee = "";
        };
    }
    {
      name = "requested desktops: a user bound only in cli contributes nothing";
      ok = cliOnlyOnSeat.requestedDesktops == { } && cliOnlyOnSeat.enabled;
    }
    {
      # The users DECLARED desktops, but the seat bound them in the floor: what they asked of a
      # graphical seat does not reach a machine that is not one.
      name = "requested desktops: gui users bound in cli, on a seat without gui, contribute nothing";
      ok = guiUsersHeadless.requestedDesktops == { };
    }
    {
      # Nothing to read the user's choice from, so the bind reads it as the registry default —
      # the seat's — rather than as a user who runs no desktop.
      name = "requested desktops: an index baked before modeParams existed asks for the seat default";
      ok =
        legacyIndex.requestedDesktops == {
          fay = "";
        };
    }
    {
      name = "requested desktops: an account assembled by hand, with no binding index, contributes nothing";
      ok =
        handMade.requestedDesktops == {
          ada = "niri";
        };
    }
    {
      name = "requested desktops: the option is read-only — a host writing it is an eval error";
      ok = unwrittenEvaluates && hostWritesOption;
    }
    {
      name = "requested desktops: a host cannot write through the per-account parameters the bind owns";
      ok = unwrittenEvaluates && hostWritesAccount;
    }
    {
      name = "requested desktops: a host cannot override the bind's parameters with mkForce";
      ok = unwrittenEvaluates && hostForcesAccount && hostForcesAccountDesktop;
    }
  ];
}
