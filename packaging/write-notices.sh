#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
format=${1:-}
case "$format" in
    deb|rpm|macos) ;;
    *) echo "Usage: $0 deb|rpm|macos" >&2; exit 1 ;;
esac

emit() {
    title=$1
    file=$2
    if [ ! -s "$root/$file" ]; then
        printf 'Missing required notice: %s\n' "$file" >&2
        exit 1
    fi
    printf '\n--- %s ---\n\n' "$title"
    cat "$root/$file"
    printf '\n'
}

emit 'Fira Code' fonts/FiraCode-LICENSE.txt
emit 'Open Sans' fonts/OFL.txt
emit 'Font Awesome Free (embedded font)' fonts/font-awesome/LICENSE.txt
emit 'uniform' modules/uniform/LICENSE

emit 'uniform: Lucent UTF code (LicenseRef-Lucent-UTF-2002)' packaging/licenses/Lucent-UTF-2002.txt
emit 'FreeType 2.12.1' packaging/licenses/FreeType-2.12.1-FTL.txt
emit 'FreeType 2.12.1 bundled code and acknowledgment' packaging/licenses/FreeType-2.12.1-bundled.txt
emit 'stb_image (2.29 via Jai and 2.30 via SDL)' packaging/licenses/stb_image-MIT.txt
emit 'SDL3 3.4.22' packaging/licenses/SDL3-3.4.22-LICENSE.txt
emit 'SDL3 3.4.22 bundled code' packaging/licenses/SDL3-3.4.22-bundled.txt

if [ "$format" = deb ]; then
    printf '\nThe full text of the Apache License, version 2.0, is available at\n/usr/share/common-licenses/Apache-2.0.\n'
else
    emit 'Apache License, version 2.0' packaging/licenses/Apache-2.0.txt
fi
