#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Copyright (c) 2026, Dell Inc. or its subsidiaries.  All rights reserved.
# See the LICENSE file for details.
#
# This file is part of NVMe STorage Appliance Services (nvme-stas).
#
# Authors: Martin Belanger <Martin.Belanger@dell.com>
#
# Modelled on nvme-cli's scripts/release.sh.

set -euo pipefail

BRANCH=main
REPO=linux-nvme/nvme-stas

usage() {
    cat <<END
Usage: release.sh VERSION

Release nvme-stas: set the version, run the tests, commit, sign the tag and,
after a confirmation, push both to ${REPO}.

Run it in any clone with a remote for ${REPO}. The release is made from that
remote's ${BRANCH} branch, in a temporary worktree: your branch, your changes and
your subprojects are not touched. NEWS.md must already start with
"## Changes with release X.Y". Nothing is pushed, and the tag is deleted, if a
step fails or the confirmation is declined.

VERSION is vX.Y or vX.Y.Z, for example v3.3. There are no release candidates.
END
}

die() {
    echo "release.sh: $*" >&2
    exit 1
}

WORKTREE=
TAGGED=false
RELEASED=false

cleanup() {
    cd "${TOPDIR:-/}"
    if [ -n "${WORKTREE}" ]; then
        git worktree remove --force "${WORKTREE}" || true
    fi
    if [ "${TAGGED}" = true ] && [ "${RELEASED}" = false ]; then
        git tag -d "${TAG}"
    fi
    if [ -n "${WORKTREE}" ] && [ "${RELEASED}" = false ]; then
        echo "Not released."
    fi
}
trap cleanup EXIT
trap 'exit 1' INT TERM

case "${1:-}" in
    -h|--help) usage; exit 0 ;;
esac
if [ $# -ne 1 ]; then
    usage >&2
    exit 1
fi

TAG=$1
[[ "${TAG}" =~ ^v[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || die "invalid version '${TAG}', expected vX.Y or vX.Y.Z"
VERSION=${TAG#v}

TOPDIR=$(git rev-parse --show-toplevel)
cd "${TOPDIR}"

################################################################################
# Checks

REMOTE=
for remote in $(git remote); do
    url=$(git config --get "remote.${remote}.url" || true)
    case "${url%.git}" in
        "git@github.com:${REPO}"|"ssh://git@github.com/${REPO}"|"https://github.com/${REPO}")
            REMOTE=${remote}
            break
            ;;
    esac
done
[ -n "${REMOTE}" ] || die "no remote for ${REPO}"

git fetch --tags "${REMOTE}" "${BRANCH}"
BASE=$(git rev-parse FETCH_HEAD)
! git rev-parse -q --verify "refs/tags/${TAG}" >/dev/null || die "tag ${TAG} already exists"

news=$(git show "${BASE}:NEWS.md" | awk '/^## / && !n++')
[ "${news}" = "## Changes with release ${VERSION}" ] || die "NEWS.md on ${REMOTE}/${BRANCH} starts with '${news}', not release ${VERSION}"

key=$(git config --get user.signingkey || git config --get user.email || true)
[ -n "${key}" ] || die "git has no user.signingkey and no user.email"
gpg --list-secret-keys "${key}" >/dev/null 2>&1 || die "no GPG secret key for '${key}'"

# Changes nothing: finds out now, not after the tests, if the push is allowed.
git push -q --dry-run "${REMOTE}" "${BASE}:refs/heads/${BRANCH}" || die "cannot push to ${REMOTE}"

################################################################################
# Version

WORKTREE=$(mktemp -d)
git worktree add -q --detach "${WORKTREE}" "${BASE}"
cd "${WORKTREE}"

sed -i "0,/^    version: '.*',$/s//    version: '${VERSION}',/" meson.build
sed -i "0,/^version = \".*\"$/s//version = \"${VERSION}\"/" pyproject.toml
grep -qxF "    version: '${VERSION}'," meson.build || die "could not set the version in meson.build"
grep -qxF "version = \"${VERSION}\"" pyproject.toml || die "could not set the version in pyproject.toml"

################################################################################
# Tests. The worktree has no subprojects yet, so Meson clones the nvme-cli that
# the wrap names.

meson setup -Dman=true -Dhtml=true .build
meson compile -C .build
meson test -C .build --suite nvme-stas --print-errorlogs

################################################################################
# Commit, tag, push

git add meson.build pyproject.toml
git commit -q -s -m "Release ${TAG}"
git tag -s -m "Release ${TAG}" "${TAG}"
TAGGED=true
git tag -v "${TAG}"

git show --stat --patch HEAD | cat
git push --atomic --dry-run "${REMOTE}" "${TAG}^{}:refs/heads/${BRANCH}" tag "${TAG}"

read -r -p "All good? Push ${TAG} to ${REPO}? [y/N] " -n 1 reply || true
echo
[[ "${reply:-}" =~ ^[Yy]$ ]] || exit 1

git push --atomic "${REMOTE}" "${TAG}^{}:refs/heads/${BRANCH}" tag "${TAG}"
RELEASED=true

echo "Released ${TAG}. To draft the GitHub release:"
echo "    gh release create ${TAG} -R ${REPO} --verify-tag --draft --generate-notes --title ${TAG}"
