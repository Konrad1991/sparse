#!/usr/bin/env bash
# Vendor a SuiteSparse release into this package.
#
# Downloads the release tarball, runs `cmake` in configure-only mode for the
# modules below (this generates SuiteSparse_config.h and cholmod.h without
# OpenMP/CUDA/Fortran), and copies sources + headers into src/SuiteSparse
# (upstream layout kept) and the public headers into inst/include. The
# compiled-source list is read back from compile_commands.json, so a version
# bump needs no hand editing here. tools/patch.py then makes the code CRAN-safe.
#
# Usage:  tools/vendor.sh [version]     (default below)
set -euo pipefail

VERSION="${1:-7.14.1}"
PROJECTS="suitesparse_config;amd;camd;colamd;ccolamd;cholmod;cxsparse;btf;klu"
PKG_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

url="https://github.com/DrTimothyAldenDavis/SuiteSparse/archive/refs/tags/v${VERSION}.tar.gz"
echo ">> downloading $url"
curl -fsSL -o "$WORK/ss.tar.gz" "$url"
tar xzf "$WORK/ss.tar.gz" -C "$WORK"
SRC_TREE="$WORK/SuiteSparse-${VERSION}"

# R's BLAS/LAPACK use 32-bit integers and the name_ Fortran convention, which
# is what a Fortran-free configure with 32-bit BLAS produces. CMake needs some
# BLAS to configure, but nothing is linked here.
echo ">> cmake configure (generated headers + source list only, no build)"
BUILD="$WORK/build"
cmake -S "$SRC_TREE" -B "$BUILD" \
  -DCMAKE_EXPORT_COMPILE_COMMANDS=ON \
  -DSUITESPARSE_ENABLE_PROJECTS="$PROJECTS" \
  -DBUILD_SHARED_LIBS=OFF -DBUILD_STATIC_LIBS=ON \
  -DSUITESPARSE_USE_OPENMP=OFF -DSUITESPARSE_USE_CUDA=OFF \
  -DSUITESPARSE_USE_FORTRAN=OFF -DSUITESPARSE_USE_PYTHON=OFF \
  -DSUITESPARSE_DEMOS=OFF -DBUILD_TESTING=OFF \
  -DSUITESPARSE_USE_64BIT_BLAS=OFF -DBLA_VENDOR=Generic \
  -DCHOLMOD_GPL=ON -DCHOLMOD_PARTITION=ON -DCHOLMOD_SUPERNODAL=ON \
  -DKLU_USE_CHOLMOD=OFF \
  >/dev/null

echo ">> reading source list, include dirs and public headers"
python3 -I - "$BUILD" "$SRC_TREE" "$WORK" <<'PY'
import json, os, re, sys
build, tree, work = sys.argv[1], os.path.abspath(sys.argv[2]) + "/", sys.argv[3]
sources, dirs = set(), set()
for e in json.load(open(os.path.join(build, "compile_commands.json"))):
    f = e["file"]
    if not f.startswith(tree):
        continue
    sources.add(f[len(tree):])
    dirs.add(os.path.dirname(f[len(tree):]))
    for flag in e["command"].split():
        if flag.startswith("-I") and flag[2:].startswith(tree):
            dirs.add(flag[2 + len(tree):].rstrip("/"))
public = set()
for root, _, files in os.walk(build):
    if "cmake_install.cmake" in files:
        txt = open(os.path.join(root, "cmake_install.cmake")).read()
        for h in re.findall(r'"([^" ]+\.h)"', txt):
            if h.startswith(tree):
                public.add(h[len(tree):])
for name, items in (("sources", sources), ("dirs", dirs), ("public", public)):
    open(os.path.join(work, name + ".txt"), "w").write("\n".join(sorted(items)) + "\n")
PY
mapfile -t SRCS < "$WORK/sources.txt"
mapfile -t DIRS < "$WORK/dirs.txt"
mapfile -t PUBLIC < "$WORK/public.txt"
echo "   ${#SRCS[@]} sources, ${#DIRS[@]} dirs, ${#PUBLIC[@]} public headers"

echo ">> resetting src/SuiteSparse and inst/include"
rm -rf "$PKG_ROOT/src/SuiteSparse" "$PKG_ROOT/inst/include"
mkdir -p "$PKG_ROOT/src/SuiteSparse" "$PKG_ROOT/inst/include"

# NOTE: all *.c of a dir are copied, not only the compiled ones. CHOLMOD and
# CXSparse compile thin wrappers that #include template .c files, and
# Partition/cholmod_metis_wrapper.c #includes every METIS/GKlib .c file.
echo ">> copying sources + headers -> src/SuiteSparse"
for d in "${DIRS[@]}"; do
  mkdir -p "$PKG_ROOT/src/SuiteSparse/$d"
  shopt -s nullglob
  for f in "$SRC_TREE/$d"/*.c "$SRC_TREE/$d"/*.h; do
    cp "$f" "$PKG_ROOT/src/SuiteSparse/$d/"
  done
  shopt -u nullglob
done

echo ">> moving public headers -> inst/include"
for h in "${PUBLIC[@]}"; do
  mv "$PKG_ROOT/src/SuiteSparse/$h" "$PKG_ROOT/inst/include/"
done
find "$PKG_ROOT/src/SuiteSparse" -type d -empty -delete

echo ">> CRAN patches"
python3 -I "$PKG_ROOT/tools/patch.py" "$PKG_ROOT/src/SuiteSparse" "$PKG_ROOT/inst/include"

# the object list is inlined rather than include'd: R CMD check warns about
# extra files like *.mk in src/
echo ">> writing src/Makevars and src/Makevars.win"
{
  echo "SUITESPARSE_OBJECTS = \\"
  n=${#SRCS[@]}
  for i in "${!SRCS[@]}"; do
    o="SuiteSparse/${SRCS[$i]%.c}.o"
    if [ "$i" -lt $((n - 1)) ]; then echo "  $o \\"; else echo "  $o"; fi
  done
} > "$WORK/objects.mk"
{
  printf "SUITESPARSE_INCLUDES ="
  for d in "${DIRS[@]}"; do
    if [ -d "$PKG_ROOT/src/SuiteSparse/$d" ]; then
      printf " \\\\\n  -ISuiteSparse/%s" "$d"
    fi
  done
  printf "\n"
} > "$WORK/includes.mk"
awk -v objs="$WORK/objects.mk" -v incs="$WORK/includes.mk" '
  $0 == "@SUITESPARSE_OBJECTS@" { while ((getline l < objs) > 0) print l; next }
  $0 == "@SUITESPARSE_INCLUDES@" { while ((getline l < incs) > 0) print l; next }
  { print }' "$PKG_ROOT/tools/Makevars.in" > "$PKG_ROOT/src/Makevars"
cp "$PKG_ROOT/src/Makevars" "$PKG_ROOT/src/Makevars.win"

echo ">> fixing unused-variable and strict-prototypes warnings (gcc/clang -Wall)"
python3 -I "$PKG_ROOT/tools/fix_warnings.py" "$PKG_ROOT/src"

echo ">> license files -> inst/licenses"
rm -rf "$PKG_ROOT/inst/licenses"
mkdir -p "$PKG_ROOT/inst/licenses"
cp "$SRC_TREE/LICENSE.txt" "$PKG_ROOT/inst/licenses/SuiteSparse-LICENSE.txt"
for m in AMD CAMD COLAMD CCOLAMD CHOLMOD CXSparse BTF KLU; do
  cp "$SRC_TREE/$m/Doc/License.txt" "$PKG_ROOT/inst/licenses/$m-License.txt"
done
cp "$SRC_TREE/CHOLMOD/SuiteSparse_metis/LICENSE.txt" "$PKG_ROOT/inst/licenses/METIS-LICENSE.txt"
cp "$SRC_TREE/CHOLMOD/Utility/lesser.txt" "$PKG_ROOT/inst/licenses/LGPL-2.1.txt"
cp "$SRC_TREE/CHOLMOD/Supernodal/gpl.txt" "$PKG_ROOT/inst/licenses/GPL-2.txt"

echo "$VERSION" > "$PKG_ROOT/tools/SUITESPARSE_VERSION"
echo ">> done: SuiteSparse ${VERSION}, ${#SRCS[@]} C sources vendored"
