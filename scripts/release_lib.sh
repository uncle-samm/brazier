# Shared checks for scripts/push.sh, scripts/tag.sh and scripts/publish.sh.
# Source it from bash running with `set -euo pipefail`, from the repository
# root. Every check either succeeds or exits non-zero with a message.

release_step() {
  echo "release: $*"
}

release_refuse() {
  echo "release: REFUSED: $*" >&2
  exit 1
}

release_require_tools() {
  local tool
  for tool in "$@"; do
    if ! command -v "$tool" >/dev/null 2>&1; then
      release_refuse "$tool is required but not on PATH"
    fi
  done
}

# What is pushed, tagged or published must be exactly a commit.
release_require_clean_tree() {
  local dirty
  dirty=$(git status --porcelain --untracked-files=normal)
  if [ -n "$dirty" ]; then
    echo "$dirty" >&2
    release_refuse "the working tree is not clean; commit or remove these changes first"
  fi
}

release_require_main() {
  local branch
  branch=$(git branch --show-current)
  if [ "$branch" != "main" ]; then
    release_refuse "not on main (on '${branch:-detached HEAD}'); switch to main first"
  fi
}

# Prints the single top-level `name = "..."` value of gleam.toml.
release_name() {
  local name
  if [ ! -f gleam.toml ]; then release_refuse "gleam.toml is missing"; fi
  # sed exits non-zero only on an I/O error, which set -e turns into a
  # failure; no match prints nothing, which the case below refuses.
  name=$(sed -n -E 's/^name = "([a-z][a-z0-9_]*)"$/\1/p' gleam.toml)
  case "$name" in
    '' | *$'\n'*) release_refuse "gleam.toml must have exactly one top-level name = \"...\" line" ;;
  esac
  printf '%s\n' "$name"
}

# Prints the single top-level `version = "X.Y.Z"` value of gleam.toml.
release_version() {
  local version
  if [ ! -f gleam.toml ]; then release_refuse "gleam.toml is missing"; fi
  version=$(sed -n -E 's/^version = "([0-9]+\.[0-9]+\.[0-9]+)"$/\1/p' gleam.toml)
  case "$version" in
    '' | *$'\n'*) release_refuse "gleam.toml must have exactly one top-level version = \"X.Y.Z\" line" ;;
  esac
  printf '%s\n' "$version"
}

# Refuses unless the Hex tarball TARBALL (an outer tar holding
# contents.tar.gz) contains each FILE, a path relative to the package root.
release_require_tarball_file() {
  local tarball="$1"
  shift
  if [ ! -f "$tarball" ]; then release_refuse "$tarball was not built"; fi
  if ! python3 - "$tarball" "$@" <<'PY'
import io
import sys
import tarfile

with tarfile.open(sys.argv[1]) as outer:
    member = outer.extractfile("contents.tar.gz")
    if member is None:
        sys.exit(sys.argv[1] + " has no contents.tar.gz")
    with tarfile.open(fileobj=io.BytesIO(member.read()), mode="r:gz") as inner:
        names = set(inner.getnames())
missing = [path for path in sys.argv[2:] if path not in names]
if missing:
    sys.exit(sys.argv[1] + " is missing " + ", ".join(missing))
PY
  then
    release_refuse "the Hex tarball does not contain what the package needs"
  fi
}

# Refuses unless CHANGELOG.md has a `## [VERSION]` heading (optionally
# followed by ` - YYYY-MM-DD`).
release_require_changelog_heading() {
  local version="$1" version_re
  if [ ! -f CHANGELOG.md ]; then release_refuse "CHANGELOG.md is missing"; fi
  version_re=$(printf '%s' "$version" | sed 's/\./\\./g')
  if ! grep -Eq "^## \[$version_re\]( - [0-9]{4}-[0-9]{2}-[0-9]{2})?$" CHANGELOG.md; then
    release_refuse "CHANGELOG.md has no '## [$version]' heading for the gleam.toml version; move the [Unreleased] entries under one first"
  fi
}

# Refuses unless Hex serves the release NAME VERSION. `gleam publish` exits 0
# when it does not publish (a prompt answered with anything else prints "Not
# publishing."), so its exit status does not show that the release is on Hex.
# A 404 is retried for a minute, the time a new release can take to appear in
# the API; any other answer, or no answer, refuses at once.
#
# Hex stages a release published with a key when the package has staged
# publishing on (or Hex's emergency publishing mode is on): it is not in the
# registry until an owner approves it with 2FA under Staged releases on their
# hex.pm dashboard, and it expires after seven days. `gleam publish` prints
# "Published" either way. When the release still answers 404 after that
# minute, the package's audit log is read: a `release.stage` entry for
# VERSION whose expiry is seven days from about now means this publish was
# staged, and the check waits up to APPROVAL_WAIT_SECONDS (default 1800) for
# the approval, then refuses with the expiry. No staged entry refuses at once.
release_require_on_hex() {
  local name="$1" version="$2" approval_wait="${3:-1800}"
  if ! python3 -I - "$name" "$version" "$approval_wait" <<'PY'
import datetime
import json
import sys
import time
import urllib.error
import urllib.request

name, version, approval_wait = sys.argv[1], sys.argv[2], int(sys.argv[3])
release_url = "https://hex.pm/api/packages/%s/releases/%s" % (name, version)
audit_url = "https://hex.pm/api/packages/%s/audit-logs" % name
headers = {"User-Agent": "brazier-release", "Accept": "application/json"}
# Hex keeps a staged release for seven days. An entry staged by this publish
# expires seven days from now, give or take how long the gate has run since.
STAGED_EXPIRY = datetime.timedelta(days=7)
STAGED_SLACK = datetime.timedelta(minutes=30)


def release_status():
    request = urllib.request.Request(release_url, headers=headers)
    try:
        with urllib.request.urlopen(request, timeout=20) as response:
            return response.status
    except urllib.error.HTTPError as error:
        return error.code
    except urllib.error.URLError as error:
        sys.exit("could not reach %s: %s" % (release_url, error.reason))


def require_served_or_404(status):
    if status == 200:
        sys.exit(0)
    if status != 404:
        sys.exit("%s answered HTTP %d" % (release_url, status))


def staged_expiry():
    """The expiry of this publish's staged release, or None when the audit
    log has no release.stage entry for VERSION staged just now."""
    request = urllib.request.Request(audit_url, headers=headers)
    try:
        with urllib.request.urlopen(request, timeout=20) as response:
            entries = json.load(response)
    except urllib.error.HTTPError as error:
        sys.exit("%s answered HTTP %d" % (audit_url, error.code))
    except urllib.error.URLError as error:
        sys.exit("could not reach %s: %s" % (audit_url, error.reason))
    except json.JSONDecodeError as error:
        sys.exit("%s did not answer JSON: %s" % (audit_url, error))
    if not isinstance(entries, list):
        sys.exit("%s did not answer a list of entries" % audit_url)
    now = datetime.datetime.now(datetime.timezone.utc)
    for entry in entries:
        if not isinstance(entry, dict) or entry.get("action") != "release.stage":
            continue
        staged = (entry.get("params") or {}).get("staged_release") or {}
        if staged.get("version") != version or staged.get("kind") != "release":
            continue
        raw_expiry = staged.get("expires_at")
        if not isinstance(raw_expiry, str):
            sys.exit("%s has a release.stage entry for %s with no expires_at" % (audit_url, version))
        expiry = datetime.datetime.fromisoformat(raw_expiry.replace("Z", "+00:00"))
        if abs(expiry - (now + STAGED_EXPIRY)) <= STAGED_SLACK:
            return expiry
        print("release: %s has an older staged %s expiring %s; not this publish" % (audit_url, version, raw_expiry))
        return None
    return None


attempts = 10
for attempt in range(1, attempts + 1):
    require_served_or_404(release_status())
    print("release: %s answered 404 (attempt %d of %d)" % (release_url, attempt, attempts))
    if attempt < attempts:
        time.sleep(6)

expiry = staged_expiry()
if expiry is None:
    sys.exit("%s still answers 404, and %s has no release.stage entry for %s from this publish" % (release_url, audit_url, version))

expiry_text = expiry.strftime("%Y-%m-%d %H:%M UTC")
message = (
    "Hex staged %s %s: an owner must approve it with 2FA under Staged releases "
    "on their hex.pm dashboard before %s" % (name, version, expiry_text)
)
# A GitHub Actions annotation, so the run's summary shows what to do.
print("::warning::" + message)
print("release: %s; waiting up to %d seconds for the approval" % (message, approval_wait))
deadline = time.monotonic() + approval_wait
while time.monotonic() < deadline:
    time.sleep(min(30, max(1, deadline - time.monotonic())))
    status = release_status()
    require_served_or_404(status)
    print("release: %s still answers 404; %s %s awaits approval" % (release_url, name, version))
sys.exit(
    "%s; it was not approved within %d seconds. Approving it publishes it; "
    "this run does not need to be run again" % (message, approval_wait)
)
PY
  then
    release_refuse "Hex does not serve $name $version, so it was not published"
  fi
}
