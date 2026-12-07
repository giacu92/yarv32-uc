#!/usr/bin/env bash
# Reproducible build of the yarv32 M10 de-risk image:
#   RV32IMAC nommu Linux 6.18.64 LTS (M-mode) + BusyBox initramfs, and a
#   user-local qemu-system-riscv32 to boot it.
#
# Everything lives under $ROOT (default /home/giacomo/yarv-linux); nothing is
# installed system-wide. Downloads are verified before use:
#   buildroot-2026.08.2.tar.xz : sha256 from buildroot's .sign file, PGP-verified
#                                against Arnout Vandecappelle's key (18C7DF28...E540)
#   linux-6.18.64.tar.xz       : sha256 from kernel.org sha256sums.asc, PGP-verified
#                                against the Kernel.org checksum autosigner (632D3A06589DA6B1)
#   cpio-2.15.tar.bz2          : GNU keyring signature (Buildroot needs host cpio;
#                                the machine had none)
set -euo pipefail
ROOT=${ROOT:-/home/giacomo/yarv-linux}
BR=buildroot-2026.08.2
KV=6.18.64
SHA_BR=bc9497c8e3a734c277e541e2f7fcf9a6275dc92f75bd2f753b05981c54be8705
SHA_K=020d45510c539972e6f14c5c71566878d3b7ef56fb082b3e09134f2ebaade562
export GNUPGHOME=$ROOT/dl/gnupg
mkdir -p "$ROOT"/{dl/buildroot,dl/linux,dl/cpio,src,tools} "$GNUPGHOME"
chmod 700 "$GNUPGHOME"

# ---- downloads, each in its own directory, verified ----
cd "$ROOT/dl/buildroot"
[ -f $BR.tar.xz ] || curl -sSfO https://buildroot.org/downloads/$BR.tar.xz
[ -f $BR.tar.xz.sign ] || curl -sSfO https://buildroot.org/downloads/$BR.tar.xz.sign
[ -f arnout.asc ] || curl -sSf https://gitlab.com/-/snippets/4836881/raw/main/arnout@rnout.be.asc -o arnout.asc
gpg -q --import arnout.asc
gpg --verify $BR.tar.xz.sign
echo "$SHA_BR  $BR.tar.xz" | sha256sum -c -

cd "$ROOT/dl/linux"
[ -f linux-$KV.tar.xz ] || curl -sSfO https://cdn.kernel.org/pub/linux/kernel/v6.x/linux-$KV.tar.xz
[ -f sha256sums.asc ] || curl -sSfO https://cdn.kernel.org/pub/linux/kernel/v6.x/sha256sums.asc
[ -f autosigner.asc ] || curl -sSf https://git.kernel.org/pub/scm/docs/kernel/pgpkeys.git/plain/keys/632D3A06589DA6B1.asc -o autosigner.asc
gpg -q --import autosigner.asc
gpg --verify sha256sums.asc
echo "$SHA_K  linux-$KV.tar.xz" | sha256sum -c -

cd "$ROOT/dl/cpio"
[ -f cpio-2.15.tar.bz2 ] || curl -sSfO https://ftp.gnu.org/gnu/cpio/cpio-2.15.tar.bz2
[ -f cpio-2.15.tar.bz2.sig ] || curl -sSfO https://ftp.gnu.org/gnu/cpio/cpio-2.15.tar.bz2.sig
[ -f gnu-keyring.gpg ] || curl -sSf https://ftp.gnu.org/gnu/gnu-keyring.gpg -o gnu-keyring.gpg
gpg --keyring ./gnu-keyring.gpg --no-default-keyring --verify cpio-2.15.tar.bz2.sig cpio-2.15.tar.bz2

# ---- host cpio (user-local) ----
if [ ! -x "$ROOT/tools/bin/cpio" ]; then
    cd "$ROOT/src" && tar xjf ../dl/cpio/cpio-2.15.tar.bz2
    cd cpio-2.15 && ./configure --prefix="$ROOT/tools" -q && make -j"$(nproc)" && make install
fi
# Buildroot refuses a PATH containing spaces, which WSL's inherited Windows
# entries ("/mnt/c/Program Files/...") always do -- use a clean one.
export PATH=$ROOT/tools/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

# ---- buildroot: toolchain (uClibc-ng, FLAT), BusyBox, kernel, host QEMU ----
cd "$ROOT/src"
if [ ! -d $BR ]; then
    tar xJf ../dl/buildroot/$BR.tar.xz
    # Local fix (not upstream): ilp32 is the soft-float ABI, but riscv never
    # selects BR2_SOFT_FLOAT, so uClibc-ng gets UCLIBC_HAS_FPU=y and its
    # riscv32 libm fails to assemble `frrm` on an ISA without F.
    patch -d $BR -p1 < "$ROOT/br-config/buildroot-soft-float-ilp32.patch"
fi
mkdir -p $BR/dl/linux
cp -n ../dl/linux/linux-$KV.tar.xz $BR/dl/linux/
cd $BR
make O="$ROOT/out" defconfig BR2_DEFCONFIG="$ROOT/br-config/yarv_rv32_nommu_defconfig"
make O="$ROOT/out"

ls -l "$ROOT/out/images"
echo "boot with: $ROOT/boot.sh"
