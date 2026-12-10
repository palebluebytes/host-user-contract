# A FOLLOWED seat (ADR-0011), shared by the follow VMs: each account comes from a PIN — a committed
# source tree, read as data — and its home from the same source served at runtime, published in
# the VM by the seat harness's signer exactly as a real publish is: the change is committed and
# pushed, `contract-sign` signs that revision, and what it writes to name that revision is
# committed and pushed to main in turn.
#
# The home is built one of two ways:
#
#   - by the contract's DEFAULT builder, from a `served` flake the caller supplies — the source's own
#     `contractUsers.<system>.<user>.contractPackages.<mode>`, built under the pinned posture. The
#     caller pre-seeds what that build resolves to (`seed`), since a nested test VM cannot run a
#     fresh sandboxed build; the evaluation, the posture and the `allowed-uris` are all real. The
#     publish is CHECKED: `contract-sign` evaluates every published home with IFD off before signing.
#   - by a stand-in `homeBuilder` that answers with `contractPackage`, so a VM about something after
#     the build (program scope, say) needs no flake at all. The publish is `--unchecked`: there is no
#     home to evaluate.
#
# What it hands a VM:
#
#   seat        the binds, the pinned signer, and the builder (or the seed for the default one).
#   publish     testScript lines that put the source at `url` and publish every member.
#   signServed  testScript lines that publish `username` from what is served now: commit and push
#               it, sign that revision, push the publish. `signServedAs <user>` for another member.
#   push        a shell command that commits and pushes what is served, unsigned.
#   git         git on the publisher's working tree, as the publisher.
#   served      the publisher's working tree, for a VM to change before it pushes or signs.
#   vanish      testScript lines that take the remote away, as a forge that cannot be reached.
#
# The source is served as a BARE git repository over `git+file://`, so the fetch needs no network and
# no forge, yet takes the path a forge source takes: Nix keeps a cached clone of it, and would answer
# a vanished remote from that cache if the follow let it. A `path:` source has no cache to fall back
# to, so it could not show that the follow refuses to — and it has no revisions to publish.
{
  pkgs,
  bindContractUser,
  mkSourceTools,
  signer,
  signerPub,
  # Who is bound, out of the pin's members (./fixtures/sources/follow-seat): the first is
  # `username`, the account a VM is about.
  members ? [ "testuser" ],
  # EITHER the package a stand-in builder answers with: `$out/activate` and a `contract-manifest.json`…
  contractPackage ? null,
  # …OR the source's own flake: `{ flake; lock; seed; }` — its `flake.nix` and `flake.lock` files, and
  # the store paths its build and its inputs resolve to, pre-seeded into the VM.
  source ? null,
}:
assert (contractPackage == null) != (source == null);
let
  username = builtins.head members;
  # The pin: identity and published index, nothing else (./fixtures/sources/follow-seat).
  pinned = ./fixtures/sources/follow-seat;
  # The publisher's working tree, and the remote it pushes to (what a follow fetches).
  served = "/srv/users";
  remote = "/srv/users.git";
  git = "${pkgs.git}/bin/git -C ${served} -c user.name=publisher -c user.email=publisher@example.invalid";
  # Commit everything and push it: what reaches the remote is what a follow can see.
  push = "${git} add -A && ${git} commit -q --allow-empty -m push && ${git} push -q origin HEAD:main";
  sign = "${(mkSourceTools pkgs).sign}/bin/contract-sign${
    lib.optionalString (source == null) " --unchecked"
  }";
  signServedAs = user: ''
    machine.succeed("cd ${served} && ${push} && ${sign} ${user} /root/publish-key && ${push}")
  '';
  inherit (pkgs) lib;
  flake =
    if source != null then source.flake else pkgs.writeText "flake.nix" "{ outputs = _: { }; }\n";
  lock =
    if source != null then
      source.lock
    else
      pkgs.writeText "flake.lock" (
        builtins.toJSON {
          nodes.root = { };
          root = "root";
          version = 7;
        }
      );
in
{
  inherit
    username
    served
    git
    push
    signServedAs
    ;
  signServed = signServedAs username;

  seat = {
    imports =
      map (
        u:
        bindContractUser {
          source = pinned;
          url = "git+file://${remote}";
          username = u;
        }
      ) members
      ++ [
        (
          if source != null then
            { virtualisation.additionalPaths = source.seed; }
          else
            {
              # Handed the source, the user and the mode like any builder; prints the home. The
              # posture is in its NIX_CONFIG, which the stand-in has no evaluation to apply to.
              contract.homeBuilder = pkgs.writeShellScript "follow-seat-home-builder" ''
                echo ${contractPackage}
              '';
            }
        )
      ];
    contract.trustedSigners = lib.genAttrs members (_: [ signerPub ]);
    # The publisher signs in the VM, and a checked publish evaluates the source: flakes on.
    nix.settings.experimental-features = [
      "nix-command"
      "flakes"
    ];
  };

  # Serve the source and publish every member.
  publish = ''
    machine.succeed(
        "rm -rf ${served} ${remote} && mkdir -p ${served}",
        "${pkgs.git}/bin/git init -q --bare -b main ${remote}",
        "${pkgs.git}/bin/git init -q -b main ${served} && ${git} remote add origin ${remote}",
        "cp -r --no-preserve=mode ${pinned}/. ${served}/",
        "cp --no-preserve=mode ${flake} ${served}/flake.nix",
        "cp --no-preserve=mode ${lock} ${served}/flake.lock",
        "install -m600 ${signer}/key /root/publish-key",
    )
    ${lib.concatMapStrings signServedAs members}
  '';

  vanish = ''
    machine.succeed("mv ${remote} ${remote}.gone")
  '';
}
