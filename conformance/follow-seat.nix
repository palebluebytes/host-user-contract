# A FOLLOWED seat (ADR-0011), shared by the follow VMs: the account comes from a PIN — a committed
# source tree, read as data — and the home from the same source served at runtime, signed in the VM
# by the seat harness's signer exactly as `publish` signs a real one.
#
# What it hands a VM:
#
#   seat      the bind, the pinned signer, and a `homeBuilder` that answers with `contractPackage`
#             — a stand-in for building the source's home, so no home-manager runs in the VM. The
#             follow still does everything around it: fetch, verify, mode check, activate, scope.
#   publish   testScript lines that put the source at `url` and sign the member, i.e. a publish.
#   signServed  testScript lines that sign what is served now — publishing a tree already pushed.
#   touch     testScript lines that change the member's directory WITHOUT signing it: a push that
#             publishes nothing.
#   vanish    testScript lines that take the remote away, as a forge that cannot be reached.
#
# The source is served as a BARE git repository over `git+file://`, so the fetch needs no network and
# no forge, yet takes the path a forge source takes: Nix keeps a cached clone of it, and would answer
# a vanished remote from that cache if the follow let it. A `path:` source has no cache to fall back
# to, so it could not show that the follow refuses to.
{
  pkgs,
  bindContractUser,
  mkSourceTools,
  signer,
  signerPub,
  # The package the stand-in builder answers with: `$out/activate` and a `contract-manifest.json`.
  contractPackage,
}:
let
  username = "testuser";
  # The pin: identity and published index, nothing else (./fixtures/sources/follow-seat).
  pinned = ./fixtures/sources/follow-seat;
  # The publisher's working tree, and the remote it pushes to (what a follow fetches).
  served = "/srv/users";
  remote = "/srv/users.git";
  git = "${pkgs.git}/bin/git -C ${served} -c user.name=publisher -c user.email=publisher@example.invalid";
  # Commit everything and push it: what reaches the remote is what a follow can see.
  push = "${git} add -A && ${git} commit -q --allow-empty -m push && ${git} push -q origin HEAD:main";
  sign = (mkSourceTools pkgs).sign;
  signServed = ''
    machine.succeed("cd ${served} && ${sign}/bin/contract-sign ${username} /root/publish-key && ${push}")
  '';
in
{
  inherit username;

  seat = {
    imports = [
      (bindContractUser {
        source = pinned;
        url = "git+file://${remote}";
        inherit username;
      })
    ];
    contract.trustedSigners.${username} = [ signerPub ];
    # Handed the source, the user and the mode like any builder; prints the home. The posture is
    # in its NIX_CONFIG, which the stand-in has no evaluation to apply to.
    contract.homeBuilder = pkgs.writeShellScript "follow-seat-home-builder" ''
      echo ${contractPackage}
    '';
  };

  # Serve the source and sign the member: a publish.
  publish = ''
    machine.succeed(
        "rm -rf ${served} ${remote} && mkdir -p ${served}",
        "${pkgs.git}/bin/git init -q --bare -b main ${remote}",
        "${pkgs.git}/bin/git init -q -b main ${served} && ${git} remote add origin ${remote}",
        "cp -r --no-preserve=mode ${pinned}/. ${served}/",
        "printf '{ outputs = _: { }; }\\n' > ${served}/flake.nix",
        "printf '{\"nodes\":{\"root\":{}},\"root\":\"root\",\"version\":7}\\n' > ${served}/flake.lock",
        "install -m600 ${signer}/key /root/publish-key",
    )
    ${signServed}
  '';

  # Sign what is served now, changes and all: publishing a tree already pushed.
  inherit signServed;

  touch = ''
    machine.succeed("echo unsigned > ${served}/users/${username}/unsigned-change && ${push}")
  '';

  vanish = ''
    machine.succeed("mv ${remote} ${remote}.gone")
  '';
}
