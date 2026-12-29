#!/bin/bash
# Builds the Blackfin compiler hundekraft 3.3.2 / 3.3.3 is built with, from source, into
# $HOME/op1-plugin-work/toolchain/bfin: binutils 2.42 (assembler, linker) and GCC 13.3.0 (C compiler).
# macOS: needs the Xcode command line tools (xcode-select --install) and Homebrew (https://brew.sh);
# gmp, mpfr and libmpc are installed through Homebrew when missing. The build takes 30-60 minutes,
# GCC is the long part. Finished steps are skipped, so after a failure fix the cause and run again.
set -u
PREFIX="${TOOLCHAIN_PREFIX:-$HOME/op1-plugin-work/toolchain/bfin}"
SRC="${TOOLCHAIN_SRC:-$(dirname "$PREFIX")/src}"
JOBS="$(sysctl -n hw.ncpu 2>/dev/null || nproc 2>/dev/null || echo 4)"
BINUTILS=2.42; GCC=13.3.0
SHA_BINUTILS=f6e4d41fd5fc778b06b7891457b3620da5ecea1006c6a4a41ae998109f85a800
SHA_GCC=0845e9621c9543a13f484e94584a49ffc0129970e9914624235fc1d061a0c083

die() { echo "setup-toolchain: $*" >&2; exit 1; }
step() { echo; echo "=== [$(date +%T)] $*"; }
sha() { if command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | cut -d' ' -f1; else sha256sum "$1" | cut -d' ' -f1; fi; }
brew_prefix() { command -v brew >/dev/null 2>&1 && brew --prefix "$1" 2>/dev/null; }

if [ "$(uname)" = Darwin ]; then
    xcode-select -p >/dev/null 2>&1 || die "Xcode command line tools missing: run 'xcode-select --install'"
    command -v brew >/dev/null 2>&1 || die "Homebrew missing: https://brew.sh"
    for p in gmp mpfr libmpc; do brew list --versions "$p" >/dev/null 2>&1 || brew install "$p" || die "brew install $p"; done
fi
# the three math libraries GCC is built against (Homebrew prefixes on macOS; overrides for other systems)
GMP="${GMP_PREFIX:-$(brew_prefix gmp)}"; MPFR="${MPFR_PREFIX:-$(brew_prefix mpfr)}"; MPC="${MPC_PREFIX:-$(brew_prefix libmpc)}"
for lib in "gmp:$GMP" "mpfr:$MPFR" "libmpc:$MPC"; do
    dir="${lib#*:}"; [ -n "$dir" ] && [ -d "$dir/include" ] || die "${lib%%:*} not found: brew install ${lib%%:*}, or set ${lib%%:*}_PREFIX"
done
mkdir -p "$SRC"

step "downloads (checked against their sha256)"
cd "$SRC" || die "cannot enter $SRC"
fetch() { # file url sha256
    if [ ! -f "$1" ] || [ "$(sha "$1")" != "$3" ]; then
        echo "downloading $1"
        curl -fL --retry 3 -o "$1.part" "$2" || die "download failed: $2"
        mv "$1.part" "$1"; [ "$(sha "$1")" = "$3" ] || die "$1: checksum mismatch, delete it and run again"
    fi
    [ -d "${1%.tar.xz}" ] || tar -xJf "$1" || die "unpacking $1"
}
fetch "binutils-$BINUTILS.tar.xz" "https://ftp.gnu.org/gnu/binutils/binutils-$BINUTILS.tar.xz" "$SHA_BINUTILS"
fetch "gcc-$GCC.tar.xz" "https://ftp.gnu.org/gnu/gcc/gcc-$GCC/gcc-$GCC.tar.xz" "$SHA_GCC"

run() { # name command...
    name=$1; shift
    "$@" > "$SRC/$name.log" 2>&1 || { tail -n 30 "$SRC/$name.log"; die "$name failed (full log: $SRC/$name.log)"; }
}

step "binutils $BINUTILS -> $PREFIX"
if [ ! -x "$PREFIX/bin/bfin-elf-ld" ]; then
    mkdir -p "build-binutils" && cd "build-binutils" || die "build dir"
    [ -f Makefile ] || run binutils-configure ../binutils-$BINUTILS/configure --target=bfin-elf --prefix="$PREFIX" \
        --disable-nls --disable-werror --disable-gdb --disable-gdbserver --disable-gprofng --disable-sim \
        --with-system-zlib --without-zstd
    run binutils-make make MAKEINFO=true -j"$JOBS" all-binutils all-gas all-ld
    run binutils-install make MAKEINFO=true install-binutils install-gas install-ld
fi
"$PREFIX/bin/bfin-elf-ld" --version | head -n 1 || die "bfin-elf-ld"

step "GCC $GCC -> $PREFIX (the long part)"
if [ ! -x "$PREFIX/bin/bfin-elf-gcc" ]; then
    mkdir -p "build-gcc" && cd "build-gcc" || die "build dir"
    [ -f Makefile ] || run gcc-configure ../gcc-$GCC/configure --target=bfin-elf --prefix="$PREFIX" \
        --enable-languages=c --without-headers --with-newlib --disable-nls --disable-werror --disable-shared \
        --disable-threads --disable-libssp --disable-libquadmath --disable-libgomp --without-isl \
        --with-gmp="$GMP" --with-mpfr="$MPFR" --with-mpc="$MPC" --with-system-zlib --without-zstd
    run gcc-make make MAKEINFO=true -j"$JOBS" all-gcc all-target-libgcc
    run gcc-install make MAKEINFO=true install-gcc install-target-libgcc
fi
"$PREFIX/bin/bfin-elf-gcc" --version | head -n 1 || die "bfin-elf-gcc"

step "test compile for the OP-1's processor (bf524)"
printf 'int add(int a, int b) { return a + b; }\n' > "$SRC/smoke.c" || die "smoke source"
run smoke-compile "$PREFIX/bin/bfin-elf-gcc" -mcpu=bf524 -c "$SRC/smoke.c" -o "$SRC/smoke.o"
run smoke-link "$PREFIX/bin/bfin-elf-ld" -e 0 "$SRC/smoke.o" "$("$PREFIX/bin/bfin-elf-gcc" -print-libgcc-file-name)" -o "$SRC/smoke.elf"
echo "toolchain ready: $PREFIX/bin"
echo "next: python3 build.py --firmware <op1_246.op1> --toolchain $PREFIX/bin"
