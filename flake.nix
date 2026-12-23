{
  description = "The host↔user contract — shared schema, host-invariant realization, derivation logic, and conformance kit. Depends only on nixpkgs lib.";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs =
    { self, nixpkgs }:
    let
      # The contract version. Single-sourced in ./version.nix, which the release job owns and
      # `manifest.nix` also imports — see that file for why it is not inlined here.
      version = import ./version.nix;
      kit = import ./kit.nix { inherit (nixpkgs) lib; };
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      forAllSystems = nixpkgs.lib.genAttrs systems;
    in
    {
      # The umbrella kit: one module per eval-side, closed over the registries.
      #
      # `nixosModules` is deliberately NOT a single `default` — the one place the contract splits a
      # module rather than shipping an umbrella, because a headless host genuinely wants the schema
      # and not the greeter (ADR-0002, ADR-0017).
      nixosModules.default = kit.nixosModule;
      nixosModules.greeter = kit.greeterModule;
      homeModules.default = kit.homeModule;
      # The home baseline (ADR-0014), exposed here so a consumer building homes by hand can opt in.
      # Separate from `default` because it references home-manager option paths, and the default
      # umbrella must stay evaluable with no home-manager present (ADR-0002).
      homeModules.baseline = kit.homeBaselineModule;
      # Legacy-spelling alias: `homeModules` is the modern name (mirrors nixosModules/darwinModules
      # and home-manager's own `<x>Modules.default` outputs), but the older `homeManagerModules`
      # spelling is still common in the wild, so expose the same values under it for discoverability.
      # Same modules, no divergence — prefer `homeModules` in new consumers.
      homeManagerModules = self.homeModules;

      # The contract derivation functions.
      inherit (kit) lib;

      # The contract version — `nix eval <contract>#contractVersion`. The same value a manifest
      # declares and `readManifest` gates on, exposed so a fleet can record which contract a host is
      # running without git archaeology. Semantics live in docs/adr/0024; while it reads `0.x`, a
      # breaking change arrives as a MINOR bump, so read the CHANGELOG rather than the digit.
      contractVersion = version;

      # Data surface: the FEATURE vocabulary a host affords out of (per user), the MODE vocabulary
      # a producer bakes over and BOTH parties declare under (a user says which it runs in, a host
      # says which it can run), what a greeter confers, and the identity.json convention (filename
      # + schema) a greeter authenticates on.
      inherit (kit)
        features
        featureGroups
        privilegedGroups
        safeSet
        modes
        floorMode
        greeterAffordances
        tier1EvalConfig
        identityFile
        identitySchema
        ;

      # The TESTING surface: the seat-VM harness every runtime proof below is built on, named here
      # so a consumer can boot a contract seat without naming a path inside `conformance/`. Its one
      # consumer today is the reference fleet's end-to-end greeter test, which needs a real
      # home-manager home this flake cannot build (ADR-0022 for the seam; README for what separates
      # it from `lib` and the check kit). `pkgs` and the modules it composes are arguments, never
      # inputs (ADR-0002), exactly as the check kit's helpers take them. `conformance/testing.nix`
      # is the suite's export list, so the harness's file stays the suite's to move.
      testing = import ./conformance/testing.nix;

      # The contract's own conformance suite: proves the contract's
      # promises against synthetic users on synthetic systems built from the umbrella —
      # no host repo. Independent CI; the host keeps only the thin coherence gate.
      checks = forAllSystems (system: {
        # Eval-level proof: grant/deny, the session-agnostic gui-surface DECISION, the clamp, the
        # exposed-host ban, and the users × archetypes matrix.
        conformance = import ./conformance {
          inherit system;
          inherit (nixpkgs) lib;
          pkgs = nixpkgs.legacyPackages.${system};
          nixosSystem = nixpkgs.lib.nixosSystem;
          # The suite reads what it needs off these two, rather than this file re-listing every
          # name a domain happens to want. `self` deliberately, not `kit`: the suite then exercises
          # the REAL flake outputs, so an output wired to the wrong kit attr fails here instead of
          # shipping. `kit` is passed only for `internal` — the in-repo kernels that are not
          # outputs (ADR-0014).
          inherit self kit;
        };

        # Runtime proof (a booted VM): the session-agnostic gui-surface decision RENDERS — one seat,
        # a machine declaring the gui mode ⇒ contract.display.enabled, a test SDDM/Plasma binding renders a live
        # plasma session + the account activated. The seat picks the session type, not the contract
        # (ADR-0021). Uses a test-only SDDM/Plasma binding the suite supplies. Moved here from its
        # original in-repo home (ADR-0002).
        gui-surface-vm = import ./conformance/vm.nix {
          pkgs = nixpkgs.legacyPackages.${system};
          contractModule = self.nixosModules.default;
          inherit (self.lib) resolveIdentity;
          inherit system;
        };

        # Runtime proof of the greeter's provisioning CRUX (ADR-0018, issue #2): a booted seat
        # host with nixosModules.greeter enabled materializes the example user's account and
        # activates a built home at runtime — the declarative→runtime bridge eval cannot show.
        greeter-provision-vm = import ./conformance/greeter-vm.nix {
          pkgs = nixpkgs.legacyPackages.${system};
          contractModule = self.nixosModules.default;
          greeterModule = self.nixosModules.greeter;
          # The shared plan + what a greeter affords, so the VM proves build↔runtime parity by
          # rendering the build-time account for its fixture identity and asserting `provision`
          # reproduces it.
          inherit (kit.internal) accountPlan published;
          inherit (self) greeterAffordances;
          inherit system;
        };

        # Session RENDER (ADR-0021 step 8): the bound desktop's self-contained command brings up a
        # LIVE session on real virtio-gpu DRM, via greetd-as-user. The seat owns the session type
        # (ADR-0021), so one Wayland (cage) boot exercises the render; the sequence VM below proves
        # two different desktops one-after-another on one seat. Heavy (a real graphical boot) — the
        # render counterpart to greeter-provision-vm's selection. A real GNOME/Plasma is the same shape with a
        # heavier command (the consumer-renders boundary, like the gui-surface VM's SDDM/Plasma).
        greeter-session = import ./conformance/greeter-session-vm.nix {
          pkgs = nixpkgs.legacyPackages.${system};
          contractModule = self.nixosModules.default;
          greeterModule = self.nixosModules.greeter;
          inherit system;
        };
        greeter-session-sequence = import ./conformance/greeter-session-sequence-vm.nix {
          pkgs = nixpkgs.legacyPackages.${system};
          contractModule = self.nixosModules.default;
          greeterModule = self.nixosModules.greeter;
          inherit system;
        };

        # The FULL real login (issue #2): a seat with greetd running the contract's broker behind
        # agreety, typed at — a walk-up through the root bind helper (archive → eval-free Tier-1
        # auth → a reference homeBuilder's real runtime `nix build` → provision), a refused walk-up
        # whose reason reaches agreety, the session choice (a marker pick, Default, and a command
        # that never runs) and a declared account, each landing in a logind session greetd opened
        # through PAM — the one truly-runtime path the other greeter tests stop short of. Offline; the fixture home is a minimal real derivation (the bind LOOP, not
        # a home-manager closure, which the example user flake's package builds already prove).
        greeter-bind-loop = import ./conformance/bind-loop-vm.nix {
          pkgs = nixpkgs.legacyPackages.${system};
          contractModule = self.nixosModules.default;
          greeterModule = self.nixosModules.greeter;
          inherit system;
          inherit (self.lib) mkSourceTools;
          inherit (kit.internal) contractVersion published;
        };
        # The same login on a seat whose PAM stack asks a second question after the password (a
        # one-time code): the broker relays every prompt, so both paths log in with the right answer
        # and fail with a wrong one.
        greeter-bind-loop-second-prompt = import ./conformance/bind-loop-vm.nix {
          pkgs = nixpkgs.legacyPackages.${system};
          contractModule = self.nixosModules.default;
          greeterModule = self.nixosModules.greeter;
          inherit system;
          inherit (self.lib) mkSourceTools;
          inherit (kit.internal) contractVersion published;
          secondPrompt = true;
        };

        # A declared account's FIRST HOME, waited for at the login prompt (ADR-0032): shown while it
        # is built, given up on when the source is down or the limit is reached — and the session
        # opens every time.
        greeter-first-home = import ./conformance/first-home-vm.nix {
          pkgs = nixpkgs.legacyPackages.${system};
          contractModule = self.nixosModules.default;
          greeterModule = self.nixosModules.greeter;
          inherit system;
          inherit (self.lib) bindContractUser mkSourceTools;
          inherit (kit.internal) contractVersion;
        };

        # A seat remembers its walk-ups (ADR-0031): through the root bind helper, an older signed
        # tree of a returning walk-up and a tree for their name by another wildcard key are both
        # refused before the password is compared; the record outlives the account, and removing
        # it is what frees the name.
        greeter-walk-up-record = import ./conformance/walk-up-record-vm.nix {
          pkgs = nixpkgs.legacyPackages.${system};
          contractModule = self.nixosModules.default;
          greeterModule = self.nixosModules.greeter;
          inherit system;
          inherit (self.lib) mkSourceTools;
          inherit (kit.internal) contractVersion published;
        };

        # A walk-up's source never fetches with the host's credentials (ADR-0011, ADR-0018): a tree
        # whose lock names a private repository root's SSH identity reads is refused, and nothing of
        # that repository reaches the store.
        greeter-host-credentials = import ./conformance/host-credentials-vm.nix {
          pkgs = nixpkgs.legacyPackages.${system};
          contractModule = self.nixosModules.default;
          greeterModule = self.nixosModules.greeter;
          inherit system;
          inherit (self.lib) mkSourceTools;
          inherit (kit.internal) contractVersion published;
        };

        # A REAL full desktop environment launched by the greeter (ADR-0021) — the non-technical-user
        # target. The seat enables the DE and binds its session entry to a desktop; a greeter login
        # brings it up live, exactly as a display manager would exec it. Heavy (a full DE closure).
        greeter-desktop-plasma = import ./conformance/greeter-desktop-vm.nix {
          pkgs = nixpkgs.legacyPackages.${system};
          contractModule = self.nixosModules.default;
          greeterModule = self.nixosModules.greeter;
          inherit system;
          de = {
            name = "plasma";
            module = {
              services.desktopManager.plasma6.enable = true;
            };
            command = "${
              nixpkgs.legacyPackages.${system}.kdePackages.plasma-workspace
            }/bin/startplasma-wayland";
            procs = [
              "kwin_wayland"
              "plasmashell"
            ];
          };
        };
        greeter-desktop-gnome = import ./conformance/greeter-desktop-vm.nix {
          pkgs = nixpkgs.legacyPackages.${system};
          contractModule = self.nixosModules.default;
          greeterModule = self.nixosModules.greeter;
          inherit system;
          de = {
            name = "gnome";
            module = {
              services.desktopManager.gnome.enable = true;
            };
            # GNOME 50's gnome-session starts gnome-shell as a systemd USER service, detached from
            # greetd's login session, so mutter can't find its seat ("no matching session"). Launch
            # gnome-shell as a DIRECT CHILD of the greetd session (as kwin/cage/sway run) so it is in
            # the session and takes the seat — the seat's GNOME binding (a host concern, ADR-0021).
            command =
              let
                p = nixpkgs.legacyPackages.${system};
              in
              "${p.writeShellScript "gnome-wayland" ''
                export XDG_SESSION_TYPE=wayland
                export XDG_CURRENT_DESKTOP=GNOME
                export XDG_DATA_DIRS=/run/current-system/sw/share
                exec ${p.gnome-shell}/bin/gnome-shell --wayland --display-server
              ''}";
            procs = [ "gnome-shell" ];
          };
        };

        # Runtime proof of the nix-daemon feature (ADR-0016, issue #15): a system with
        # nix.settings.allowed-users = ["@nix-users"] where one user is granted nix-daemon
        # (in nix-users → can use the daemon) and one is not (daemon-restricted).
        nix-daemon-vm = import ./conformance/nix-daemon-vm.nix {
          pkgs = nixpkgs.legacyPackages.${system};
          contractModule = self.nixosModules.default;
          inherit (self.lib) resolveIdentity;
          inherit system;
        };

        # Runtime proof of FOLLOWING (ADR-0011): the account from the pin, the home from the
        # source's newest signed tree — fetched, verified, activated, edge-triggered, and never
        # built from an unsigned push.
        follow-vm = import ./conformance/follow-vm.nix {
          pkgs = nixpkgs.legacyPackages.${system};
          contractModule = self.nixosModules.default;
          inherit system;
          inherit (self.lib) bindContractUser mkSourceTools;
          inherit (kit.internal) mkHomeTools contractVersion published;
        };

        # Runtime proof that a graphical account is TOLD what a follow of its home is doing
        # (ADR-0011): one notification, replaced in place, from a service of its own that a desktop
        # without a notification server neither waits for nor fails on.
        follow-notify-vm = import ./conformance/follow-notify-vm.nix {
          pkgs = nixpkgs.legacyPackages.${system};
          contractModule = self.nixosModules.default;
          inherit system;
          inherit (self.lib) bindContractUser mkSourceTools;
          inherit (kit.internal) contractVersion published;
        };

        # Runtime proof of package policy + daemon restriction (ADR-0016, issue #17) on a followed
        # home: host denies nix-daemon, sets allowedPrograms = ["hello"]; contractPackage declares
        # hello and curl; after the follow hello works from PATH and curl does not.
        daemon-restricted-vm = import ./conformance/daemon-restricted-vm.nix {
          pkgs = nixpkgs.legacyPackages.${system};
          contractModule = self.nixosModules.default;
          inherit system;
          inherit (self.lib) bindContractUser mkSourceTools;
          inherit (kit.internal) contractVersion;
        };
      });

      # `nix fmt`: treefmt over the whole tree — nixfmt (RFC 166) for Nix, ruff for Python, shfmt for
      # shell. All formatters come from nixpkgs, so the contract flake still inputs only nixpkgs (no
      # treefmt-nix/git-hooks.nix inputs, ADR-0002). Config: ./treefmt.toml.
      formatter = forAllSystems (
        system:
        let
          p = nixpkgs.legacyPackages.${system};
        in
        p.writeShellApplication {
          name = "treefmt";
          runtimeInputs = [
            p.treefmt
            p.nixfmt
            p.ruff
            p.shfmt
          ];
          text = ''exec treefmt "$@"'';
        }
      );

      # Dev shell: the project's tools (`nix develop`). Formatting (treefmt + the per-language
      # formatters) and linting (statix/deadnix for Nix, ruff for Python, shellcheck for shell). No
      # forge CLI (`gt`): it is the developer's own, and a copy pinned here falls behind it. The
      # shellHook points git at the committed pre-commit hook.
      devShells = forAllSystems (
        system:
        let
          p = nixpkgs.legacyPackages.${system};
        in
        {
          default = p.mkShellNoCC {
            packages = [
              # The release job (knope.toml, docs/adr/0024) and its PR script.
              p.knope
              p.jq
              p.curl
              p.treefmt
              p.nixfmt
              p.ruff
              p.shfmt
              p.statix
              p.deadnix
              p.shellcheck
            ];
            shellHook = ''
              git config --local core.hooksPath .githooks 2>/dev/null || true
              echo "contract dev shell · nix fmt (treefmt) · lint: statix/deadnix/ruff/shellcheck · hooks: .githooks"
            '';
          };
        }
      );
    };
}
