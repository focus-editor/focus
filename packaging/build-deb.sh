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
arch=$(dpkg --print-architecture)
if [ "$arch" != amd64 ]; then
    echo "This package recipe currently targets amd64, not $arch." >&2
    exit 1
fi

# Make 0.3.9-<commit> sort before the final 0.3.9 release.
case "$upstream_version" in
    *-*) default_version="${upstream_version%%-*}~${upstream_version#*-}-1" ;;
    *)   default_version="${upstream_version}-1" ;;
esac
version=${DEB_VERSION:-$default_version}
dpkg --validate-version "$version"

work=$(mktemp -d)
trap 'rm -rf -- "$work"' 0
stage="$work/stage"

install -Dm755 "$binary" "$stage/usr/bin/focus"
install -Dm644 "$root/packaging/dev.focus-editor.focus.desktop" \
    "$stage/usr/share/applications/dev.focus-editor.focus.desktop"
install -Dm644 "$root/images/focus.png" "$stage/usr/share/pixmaps/dev.focus-editor.focus.png"
cat > "$work/copyright" <<'EOF'
Focus
Source: https://github.com/focus-editor/focus
Upstream contact: https://github.com/focus-editor/focus/issues
Copyright (C) 2027 Ivan Ivanov

Focus's own code is licensed under the GNU General Public License,
version 3 only (GPL-3.0-only). The full text is available at
/usr/share/common-licenses/GPL-3.

Third-party notices follow.
EOF
sh "$root/packaging/write-notices.sh" deb >> "$work/copyright"
install -Dm644 "$work/copyright" "$stage/usr/share/doc/focus-editor/copyright"
mkdir -p "$stage/DEBIAN" "$work/debian"

cat > "$work/debian/control" <<EOF
Source: focus-editor

Package: focus-editor
Architecture: $arch
EOF

substvars=$(cd "$work" && dpkg-shlibdeps -O -e"$stage/usr/bin/focus")
shlibs=$(printf '%s\n' "$substvars" | sed -n 's/^shlibs:Depends=//p')
if [ -z "$shlibs" ]; then
    echo 'dpkg-shlibdeps did not report any shared-library dependencies.' >&2
    exit 1
fi
installed_size=$(du -sk --apparent-size "$stage/usr" | cut -f1)

cat > "$stage/DEBIAN/control" <<EOF
Package: focus-editor
Version: $version
Architecture: $arch
Section: editors
Priority: optional
Maintainer: obiwanus <ivan+focus@ivanovs.info>
Homepage: https://focus-editor.dev/
Installed-Size: $installed_size
Depends: $shlibs, libvulkan1, libx11-6, libxext6, libwayland-client0, libwayland-cursor0, libwayland-egl1, libxkbcommon0
Recommends: mesa-vulkan-drivers | vulkan-icd, libfontconfig1, xdg-utils, libdecor-0-0, libxcursor1, libxfixes3, libxi6, libxrandr2, libxss1, libxtst6
Description: Focus text editor
 A simple graphical code editor whose goal is to get out of your way.
EOF

output="$(dirname -- "$binary")/focus-${upstream_version}-x86_64.deb"
dpkg-deb --root-owner-group --build "$stage" "$output"
