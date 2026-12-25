#!/usr/bin/env bash
# Test, build, sign, notarize, check and publish an AeroSpace Alpha release from this Mac.
#
#   script/release.sh 2.6              do everything except publishing
#   script/release.sh 2.6 --publish    also tag, publish on GitHub and update the Homebrew tap
#   --commit <commit>                  release something other than the tip of main
#
# Works on the commit as pushed to main, in a separate copy, so uncommitted work can't get in. The copy is in
# /Users/Shared because the binary records the folder it was built in, and a home folder would give away a user name.
# Needs ~/.config/aerospace/env (personal-build.env.example), docs/releases/<version>.md, gh and the tap checkout.
set -euo pipefail
cd "$(dirname "$0")/.."

version=; publish=false; commit=
while test $# -gt 0; do
    case $1 in
        --publish) publish=true; shift ;;
        --commit) commit="$2"; shift 2 ;;
        -*) echo "Unknown option $1" >&2; exit 2 ;;
        *) version="$1"; shift ;;
    esac
done
fail() { echo "release: $*" >&2; exit 1; }
step() { printf '\n==> %s\n' "$*"; }

[[ "$version" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || fail "usage: script/release.sh <version> [--publish] [--commit <commit>]"
env_file="${AEROSPACE_BUILD_ENV:-$HOME/.config/aerospace/env}"
# shellcheck source=/dev/null
[ -f "$env_file" ] && . "$env_file"
identity="${AEROSPACE_CODESIGN_IDENTITY:?put it in $env_file}"
key_id="${AEROSPACE_NOTARY_KEY_ID:?put it in $env_file}"
issuer="${AEROSPACE_NOTARY_ISSUER_ID:?put it in $env_file}"
key="${AEROSPACE_NOTARY_KEY:-$HOME/.config/aerospace/AuthKey_$key_id.p8}"
repo="${AEROSPACE_RELEASE_REPO:-JasonBates/AeroSpace-Alpha}"
tap="${AEROSPACE_TAP:-$PWD/../homebrew-tap}"
[ -f "$key" ] || fail "no notarization key at $key"
[ -x "$tap/script/verify-release.sh" ] && [ -x "$tap/script/update.sh" ] || fail "no Homebrew tap at $tap (set AEROSPACE_TAP)"
team_id="$(sed -nE 's/.*\(([A-Z0-9]{10})\)$/\1/p' <<< "$identity")"
[ -n "$team_id" ] || fail "AEROSPACE_CODESIGN_IDENTITY has no team ID in brackets"
gh auth status >/dev/null 2>&1 || fail "gh is not signed in"

step "Checking that $version can be released"
url="git@github.com:$repo.git"
git fetch -q "$url" main
main="$(git rev-parse FETCH_HEAD)"
commit="$(git rev-parse --verify "${commit:-$main}^{commit}")"
git merge-base --is-ancestor "$commit" "$main" || fail "${commit:0:8} is not on main at $repo"
[ -z "$(git ls-remote "$url" "refs/tags/v$version")" ] || fail "v$version already exists"
notes="docs/releases/$version.md"
git cat-file -e "$commit:$notes" 2>/dev/null || fail "$notes is missing from ${commit:0:8}"
if $publish; then
    if git show "$commit:$notes" | head -1 | grep -qi unreleased; then fail "$notes still says unreleased"; fi
    git show "$commit:README.md" | grep -qF "releases/$version.md" || fail "README.md doesn't link to $notes"
fi
upstream="$(git show "$commit:upstream-version.txt")"
git log -1 --format='%h %s' "$commit"

work="${AEROSPACE_RELEASE_DIR:-/Users/Shared/aerospace-release}"
if [ -e "$work" ]; then
    [ -f "$work/.git/aerospace-release" ] || fail "$work exists and wasn't made by this script"
    rm -rf "$work"
fi
git clone -q --no-checkout . "$work"
touch "$work/.git/aerospace-release"
git -C "$work" fetch -q "$PWD" "$commit"
git -C "$work" checkout -q --detach "$commit"

DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"; export DEVELOPER_DIR
SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"; export SDKROOT
logs="$work/.git/logs-release"; mkdir -p "$logs"
run() { # name, command...
    local name="$1"; shift
    (cd "$work" && "$@") >"$logs/$name.log" 2>&1 </dev/null || { tail -40 "$logs/$name.log" >&2; fail "$name failed. Full log: $logs/$name.log"; }
}

step "Testing"
run test ./test.sh
step "Building, signing and notarizing"
run build ./script/release-alpha.sh --version "$version" --codesign-identity "$identity" \
    --notary-key "$key" --notary-key-id "$key_id" --notary-issuer "$issuer"

step "Checking the download"
zip="$work/.release/AeroSpace-Alpha-v$version.zip"
EXPECTED_TEAM_ID="$team_id" "$tap/script/verify-release.sh" "$zip" "$version"
unpacked="$work/.release/check"; rm -rf "$unpacked"; mkdir "$unpacked"
ditto -x -k "$zip" "$unpacked"
stage="$unpacked/AeroSpace-Alpha-v$version"
built="$("$stage/bin/aerospace" --version 2>/dev/null | sed -n 's/^aerospace CLI client version: //p' || true)"
[ "$built" = "$version $commit" ] || fail "the download reports '$built', not $version $commit"
[ "$(lipo -archs "$stage/AeroSpace.app/Contents/MacOS/AeroSpace" | tr ' ' '\n' | sort | xargs)" = "arm64 x86_64" ] || fail "the app isn't universal"
private="$(find "$stage" -type f -exec strings -a {} + | grep -F -e "$HOME" -e "$(git config user.email)" -e "$(scutil --get LocalHostName)" | sort -u || true)"
[ -z "$private" ] || fail "the download contains personal details: $private"
sha256="$(shasum -a 256 "$zip" | cut -d' ' -f1)"
echo "$zip"; echo "SHA-256 $sha256"

body="$work/.release/notes.md"
{
    echo "AeroSpace Alpha $version, built from \`${commit::7}\` on upstream AeroSpace $upstream."; echo
    echo "Signed with a Developer ID and notarized by Apple. Install or update with [Homebrew](https://github.com/JasonBates/homebrew-tap), or unzip, move \`AeroSpace.app\` to Applications and \`bin/aerospace\` somewhere on your PATH. See the [README](https://github.com/$repo#download) for what is different from upstream, including the private API used for cross-monitor focus."; echo
    # Links between release notes only work from inside the repository
    git show "$commit:$notes" | sed -E "s#\]\(([0-9][0-9.]*\.md)\)#](https://github.com/$repo/blob/v$version/docs/releases/\1)#g"; echo
    echo "Provided as is, without warranty of any kind, under the MIT licence. Use at your own risk."; echo
    echo "SHA-256: \`$sha256\`"
} > "$body"

if ! $publish; then
    step "Not published. Repeat with --publish to test, build and publish. Notes: $body"
    exit 0
fi

step "Publishing"
git push -q "$url" "$commit:refs/tags/v$version"
gh release create "v$version" "$zip" -R "$repo" --verify-tag --title "AeroSpace Alpha $version" --notes-file "$body"
[ "$(gh release view "v$version" -R "$repo" --json assets -q '.assets[0].digest')" = "sha256:$sha256" ] || fail "GitHub's copy differs from the local one"

step "Updating Homebrew"
EXPECTED_TEAM_ID="$team_id" "$tap/script/update.sh" "$version" "$sha256"
echo "Released $version"
