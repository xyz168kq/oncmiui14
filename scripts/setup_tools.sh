#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
TOOLS="$ROOT/tools"

if ! command -v apt-get >/dev/null 2>&1; then
    echo "setup_tools.sh currently supports Debian/Ubuntu systems with apt-get." >&2
    exit 1
fi

if [ "$(id -u)" -eq 0 ]; then
    SUDO=()
elif command -v sudo >/dev/null 2>&1; then
    SUDO=(sudo)
else
    echo "Run as root or install sudo to install system packages." >&2
    exit 1
fi

"${SUDO[@]}" apt-get update
FSUTILS_PACKAGE=android-tools-fsutils
if ! apt-cache show "$FSUTILS_PACKAGE" >/dev/null 2>&1; then
    FSUTILS_PACKAGE=android-sdk-libsparse-utils
fi
"${SUDO[@]}" apt-get install -y \
    aria2 wget p7zip-full brotli erofs-utils "$FSUTILS_PACKAGE" \
    python3 git golang-go e2fsprogs util-linux build-essential clang zlib1g-dev xz-utils

mkdir -p "$TOOLS"
clone_or_update() {
    local url="$1" destination="$2"
    if [ -d "$destination/.git" ]; then
        git -C "$destination" pull --ff-only
    elif [ -e "$destination" ]; then
        echo "Refusing to overwrite non-git path: $destination" >&2
        return 1
    else
        git clone --depth 1 "$url" "$destination"
    fi
}

clone_or_update https://github.com/LonelyFool/lpunpack_and_lpmake.git "$TOOLS/lpunpack"
clone_or_update https://github.com/xpirt/sdat2img.git "$TOOLS/sdat2img"
clone_or_update https://github.com/xpirt/img2sdat.git "$TOOLS/img2sdat"
clone_or_update https://github.com/ssut/payload-dumper-go.git "$TOOLS/payload-dumper-go-src"

if [ -f "$TOOLS/lpunpack/make.sh" ]; then
    (cd "$TOOLS/lpunpack" && bash make.sh)
elif [ -f "$TOOLS/lpunpack/Makefile" ]; then
    make -C "$TOOLS/lpunpack"
fi

mkdir -p "$TOOLS/bin"
(
    cd "$TOOLS/payload-dumper-go-src"
    go build -o "$TOOLS/bin/payload-dumper-go" .
)

echo "Tools installed under $TOOLS."
echo "Sparse utility: $(command -v simg2img || echo 'not found; install Android sparse utilities')"
