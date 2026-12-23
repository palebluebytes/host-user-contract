# What a follow's status says (./follow-status.nix, `contract-follow-status`): the record ($record,
# or null) and whether a home is staged ($staged), in words. $form picks a status's lines, a
# notification's key, summary and body, or why the run $run failed; $causes is the table of causes.
def why: $causes[0][.cause // "error"] // $causes[0].error;
def sentence: (.[:1] | ascii_upcase) + .[1:] + ".";

def says:
  if . == null then "no follow has run since this machine started"
  elif .state == "verifying" then "checking your source for a newer home"
  elif .state == "building" then "building your home"
  elif .state == "activating" then "activating your home"
  elif .state == "retrying" then "the last follow failed, and is tried again on its own: \(why)"
  elif .state == "failed" then "the last follow failed: \(why)"
  elif .inSession then "your home is active: log out and back in to see all of it"
  elif $staged then empty
  else "your home is up to date" end;

def tells:
  if . == null or .state == "verifying" or .state == "activating" then "", "", ""
  elif .state == "building" then
    "building", "Your new home is being built", "You can go on working."
  elif .state == "retrying" then
    "retrying:\(.cause)", "Your home could not be updated", "\(why | sentence) It is tried again on its own."
  elif .state == "failed" then
    "failed:\(.cause)", "Your home could not be updated", (why | sentence)
  elif .inSession then
    "arrived", "Your home has arrived", "Log out and back in to see all of it."
  elif $staged then
    "staged", "Your new home is ready",
    "It applies when you log out, or run `contract-follow` to apply it now."
  else "settled", "Your home is up to date", "" end;

$record
| if $form == "notify" then tells
  elif $form == "failure" then
    if . == null or .run != $run then empty
    elif .state == "retrying" then "\(why); a follow in the background tries again"
    elif .state == "failed" then why
    else empty end
  else
    says,
    # A home that is being activated is no longer waiting.
    if $staged and (. == null or .state != "activating") then
      "a new home is ready: it applies when you log out, or run `contract-follow` to apply it now"
    else empty end
  end
