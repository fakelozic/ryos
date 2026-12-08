#!/usr/bin/env bash
# Build the pinned Hyprland stack from source into a prefix ryos owns.
#
#   scripts/hypr/build.sh                 # build everything missing or out of date
#   scripts/hypr/build.sh Hyprland        # rebuild one project
#
# PREFIX   where it installs (default ~/.local/opt/ryos-hypr; on a ryos install: /opt/ryos)
# SRC      where sources and build trees live (default ~/.cache/ryos-build; never /tmp: it is RAM)
# JOBS     parallel compile jobs (default 4: Hyprland's C++26 units need ~1-2 GB each)
#
# Nothing goes into /usr. Every binary gets an RPATH to $PREFIX/lib64, so running
# $PREFIX/bin/Hyprland needs no LD_LIBRARY_PATH.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=versions.env
source "$here/versions.env"

PREFIX=${PREFIX:-$HOME/.local/opt/ryos-hypr}
SRC=${SRC:-$HOME/.cache/ryos-build}
JOBS=${JOBS:-4}
only=${1:-}

case "$SRC" in /tmp/*) echo "SRC must not be under /tmp (RAM)" >&2; exit 1 ;; esac
mkdir -p "$PREFIX" "$SRC"

export PKG_CONFIG_PATH="$PREFIX/lib64/pkgconfig:$PREFIX/lib/pkgconfig:$PREFIX/share/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
export CMAKE_PREFIX_PATH="$PREFIX"
export PATH="$PREFIX/bin:$PATH"
export LD_LIBRARY_PATH="$PREFIX/lib64:$PREFIX/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"

log() { printf '\n== %s ==\n' "$*"; }

build_one() {
  local name=$1 tag=$2 dir="$SRC/$1" stamp="$PREFIX/.ryos-built-$1"
  if [[ -z $only && -f $stamp && $(cat "$stamp") == "$tag" ]]; then
    log "$name $tag already built"
    return
  fi
  log "$name $tag"
  # Run from the build area: a relative path a project resolves against the working
  # directory then lands there, never in the caller's (Hyprland did this with a relative LIBDIR).
  mkdir -p "$SRC"
  cd "$SRC"
  if [[ ! -d $dir/.git ]]; then
    git clone --quiet --recursive --depth 1 --branch "$tag" "https://github.com/hyprwm/$name.git" "$dir"
  else
    git -C "$dir" fetch --quiet --depth 1 origin "refs/tags/$tag:refs/tags/$tag"
    git -C "$dir" checkout --quiet "$tag"
    git -C "$dir" submodule update --quiet --init --recursive --depth 1
  fi
  cmake -S "$dir" -B "$dir/build" -G Ninja \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="$PREFIX" \
    -DCMAKE_INSTALL_LIBDIR="$PREFIX/lib64" \
    -DCMAKE_INSTALL_RPATH="$PREFIX/lib64" \
    -DCMAKE_INSTALL_RPATH_USE_LINK_PATH=ON \
    -DBUILD_TESTING=OFF \
    -Wno-dev > "$dir/configure.log" 2>&1 || { tail -40 "$dir/configure.log"; exit 1; }
  cmake --build "$dir/build" -j "$JOBS" > "$dir/build.log" 2>&1 || { tail -60 "$dir/build.log"; exit 1; }
  cmake --install "$dir/build" > "$dir/install.log" 2>&1 || { tail -40 "$dir/install.log"; exit 1; }
  echo "$tag" > "$stamp"
}

while read -r name tag; do
  [[ -z ${name:-} ]] && continue
  [[ -n $only && $name != "$only" ]] && continue
  build_one "$name" "$tag"
done <<< "$HYPR_STACK"

log "done: $PREFIX/bin/Hyprland"
"$PREFIX/bin/Hyprland" --version 2>/dev/null | head -3 || true
