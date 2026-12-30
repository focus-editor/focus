#!/bin/sh
set -eu

if [ "$#" -ne 2 ] || [ -z "$2" ]; then
    printf 'Usage: %s <focus-binary> <version>\n' "$0" >&2
    exit 2
fi
binary=$1
upstream_version=$2
case "$upstream_version" in
    *[!a-zA-Z0-9._+-]*) printf 'Invalid Focus version: %s\n' "$upstream_version" >&2; exit 2 ;;
esac
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)

if [ ! -f "$binary" ] || [ ! -x "$binary" ]; then
    printf 'Not an executable file: %s\n' "$binary" >&2
    exit 1
fi
if ! command -v rpmbuild >/dev/null 2>&1; then
    echo 'rpmbuild is required (install rpm-build on Fedora or rpm on Debian/Ubuntu).' >&2
    exit 1
fi

# Review this default against the linked payload when bundled components change.
default_license='GPL-3.0-only AND OFL-1.1 AND MIT AND Zlib AND FTL AND BSD-3-Clause AND Apache-2.0 AND Unlicense AND HPND-sell-variant AND MIT-open-group AND MIT-Khronos-old AND LicenseRef-Lucent-UTF-2002 AND LicenseRef-Fedora-Public-Domain'
license=${RPM_LICENSE:-$default_license}

case "$upstream_version" in
    *-*) default_version="${upstream_version%%-*}~${upstream_version#*-}" ;;
    *)   default_version="$upstream_version" ;;
esac
version=${RPM_VERSION:-$default_version}
case "$version" in
    *[!a-zA-Z0-9._+~^]*) printf 'Invalid RPM version: %s\n' "$version" >&2; exit 2 ;;
esac

top=$(mktemp -d)
trap 'rm -rf -- "$top"' 0

install -Dm755 "$binary" "$top/SOURCES/focus"
install -Dm644 "$root/LICENSE" "$top/SOURCES/LICENSE"
sh "$root/packaging/write-notices.sh" rpm > "$top/SOURCES/THIRD-PARTY-NOTICES"
install -Dm644 "$root/packaging/dev.focus-editor.focus.desktop" "$top/SOURCES/dev.focus-editor.focus.desktop"
install -Dm644 "$root/images/focus.png" "$top/SOURCES/focus.png"

rpmbuild -bb \
    --define "_topdir $top" \
    --define "focus_version $version" \
    --define "focus_license $license" \
    "$root/packaging/focus-editor.spec"

output="$(dirname -- "$binary")/focus-${upstream_version}-x86_64.rpm"
cp "$top"/RPMS/x86_64/*.rpm "$output"
