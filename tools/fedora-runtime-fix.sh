#!/usr/bin/env bash
# Apply Fedora-specific runtime fixes for FAF on Linux.
set -euo pipefail

usage() {
    cat <<'EOF'
Usage: tools/fedora-runtime-fix.sh [--fix-system]

Run from the faf-linux repository root after ./setup.sh has completed.

This script:
  - patches ~/.faforever/client.prefs via ./set-client-paths.sh
  - ensures JavaFX uses a repo-local native cache
  - ensures Wine/Proton keeps the game working directory
  - ensures Wine/Proton prefers normal Linux libraries over MinGW host libs
  - detects Fedora's /etc/ld.so.conf.d/mingw64-hostlib.conf issue

With --fix-system, it also disables /etc/ld.so.conf.d/mingw64-hostlib.conf
using sudo and refreshes the linker cache with sudo ldconfig.
EOF
}

fix_system=0
if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    usage
    exit 0
elif [[ "${1:-}" == "--fix-system" ]]; then
    fix_system=1
elif [[ $# -gt 0 ]]; then
    usage >&2
    exit 2
fi

basedir="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.."
basedir="$(readlink -f "$basedir")"
cd "$basedir"

for required in run launchwrapper launchwrapper-env run-offline set-client-paths.sh common-env; do
    if [[ ! -e "$required" ]]; then
        echo "error: expected $required in $basedir" >&2
        echo "Run this from an installed faf-linux checkout after ./setup.sh." >&2
        exit 1
    fi
done

patch_file_once() {
    local file="$1"
    local needle="$2"
    local match="$3"
    local insert="$4"

    if grep -Fq -- "$needle" "$file"; then
        return
    fi

    awk -v search_line="$match" -v insert="$insert" '
        {
            print
            if (!done && index($0, search_line) > 0) {
                print insert
                done = 1
            }
        }
        END {
            if (!done) {
                exit 42
            }
        }
    ' "$file" > "$file.new" || {
        rm -f "$file.new"
        echo "error: could not patch $file; expected line not found: $match" >&2
        exit 1
    }
    mv "$file.new" "$file"
    echo "patched $file"
}

patch_file_once \
    run \
    "-Djavafx.cachedir=" \
    'export INSTALL4J_JAVA_HOME="$basedir/$java_path"' \
    'mkdir -p "$basedir/openjfx-cache"
export INSTALL4J_ADD_VM_PARAMS="${INSTALL4J_ADD_VM_PARAMS:+$INSTALL4J_ADD_VM_PARAMS }-Djavafx.cachedir=$basedir/openjfx-cache"'

patch_file_once \
    launchwrapper \
    'workingdir="$PWD"' \
    'basedir="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"' \
    'workingdir="$PWD"'

patch_file_once \
    launchwrapper \
    'cd "$workingdir"' \
    'exec "$basedir/launchwrapper-env" $GAMESCOPE "$wine_path/bin/wine" $WRAPPER "$@"' \
    'cd "$workingdir"'

patch_file_once \
    launchwrapper-env \
    'workingdir="$PWD"' \
    'basedir="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"' \
    'workingdir="$PWD"'

patch_file_once \
    launchwrapper-env \
    'LD_LIBRARY_PATH="/lib:/lib64:/usr/lib:/usr/lib64' \
    'export PATH="$wine_path/bin/:$PATH"' \
    'export LD_LIBRARY_PATH="/lib:/lib64:/usr/lib:/usr/lib64${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"'

patch_file_once \
    launchwrapper-env \
    'cd "$workingdir"' \
    'exec "$@"' \
    'cd "$workingdir"'

chmod +x run launchwrapper launchwrapper-env

if ! grep -Fq -- 'cd "$HOME/.faforever/bin"' run-offline; then
    cp run-offline run-offline.bak
    cat > run-offline <<'EOF'
#!/usr/bin/env bash

basedir=$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")
cd "$HOME/.faforever/bin"
"$basedir/launchwrapper" ./ForgedAlliance.exe /init "${@:-init.lua}"
EOF
    chmod +x run-offline
    echo "patched run-offline"
fi
chmod +x run-offline

if ! grep -Fq -- '/openjfx-cache/' .gitignore; then
    printf '\n/openjfx-cache/\n' >> .gitignore
    echo "patched .gitignore"
fi

mkdir -p openjfx-cache

if [[ -f "$HOME/.faforever/client.prefs" ]]; then
    ./set-client-paths.sh
else
    echo "warning: $HOME/.faforever/client.prefs does not exist yet."
    echo "Start ./run once, log in, close the FAF client, then rerun this script."
fi

mingw_conf="/etc/ld.so.conf.d/mingw64-hostlib.conf"
if [[ -f "$mingw_conf" ]] || ldconfig -p 2>/dev/null | grep -Fq -- '/usr/x86_64-w64-mingw32/lib/'; then
    echo
    echo "Fedora MinGW host libraries are present in the system linker cache."
    echo "This can make Proton's 32-bit wine-preloader segfault."
    if [[ "$fix_system" == "1" ]]; then
        if [[ -f "$mingw_conf" ]]; then
            sudo mv "$mingw_conf" "$mingw_conf.disabled"
            echo "disabled $mingw_conf"
        fi
        sudo ldconfig
        echo "refreshed linker cache"
    else
        echo "The wrapper workaround has been applied."
        echo "For a system-wide fix, run:"
        echo "  tools/fedora-runtime-fix.sh --fix-system"
    fi
fi

echo
echo "Done. Test with:"
echo "  ./run"
echo "  ./run-offline"
