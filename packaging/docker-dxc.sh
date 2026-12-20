#!/bin/sh
set -eu

cache=${FOCUS_DXC_DIR:?Missing Docker DXC cache directory}
toolchain="$cache/dxc"
if [ ! -x "$toolchain/bin/dxc" ]; then
    url=https://github.com/microsoft/DirectXShaderCompiler/releases/download/v1.8.2505.1/linux_dxc_2025_07_14.x86_64.tar.gz
    sha256=f2213da1fc99dc8778c8823078e16ba97c7f80f86a1d4520ab1adf4b462bc48c
    work=$(mktemp -d "$cache/install.XXXXXX")
    trap 'rm -rf -- "$work"' 0

    archive="$work/dxc.tar.gz"
    wget --no-verbose --timeout=30 --tries=3 -O "$archive" "$url"
    printf '%s  %s\n' "$sha256" "$archive" | sha256sum --check
    mkdir "$work/dxc"
    tar -xzf "$archive" -C "$work/dxc"
    mv "$work/dxc" "$toolchain"
    rm -rf -- "$work"
    trap - 0
fi

exec "$toolchain/bin/dxc" "$@"
