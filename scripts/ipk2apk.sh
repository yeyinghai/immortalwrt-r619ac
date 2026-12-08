#!/bin/bash
# 把架构无关的 ipk 转成 25.12+ 用的 apk：APK=<ImageBuilder 的 staging_dir/host/bin/apk> ipk2apk.sh <in.ipk> <输出目录>
set -e
: "${APK:?需要设置 APK}"
IN=$(readlink -f "$1"); OUTDIR=$(readlink -f "$2"); mkdir -p "$OUTDIR"
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
cd "$W"
tar -xzf "$IN" 2>/dev/null || ar x "$IN"
mkdir c data s && tar -xzf control.tar.gz -C c && tar -xzf data.tar.gz -C data
f() { sed -n "s/^$1: //p" c/control | head -n1; }
PKG=$(f Package); VER=$(f Version); DESC=$(f Description); LIC=$(f License)
# 依赖：去掉版本约束，逗号换空格
DEPS="libc $(f Depends | sed 's/([^)]*)//g; s/,/ /g' | xargs)"
case "$VER" in *-r*) ;; *-*) VER="${VER%-*}-r${VER##*-}" ;; *) VER="$VER-r1" ;; esac
mkdir -p data/lib/apk/packages
[ -f c/conffiles ] && cp c/conffiles "data/lib/apk/packages/$PKG.conffiles"
(cd data && find . -type f,l -printf "/%P\n" | sort > ../list) && mv list "data/lib/apk/packages/$PKG.list"
hdr() { printf '#!/bin/sh\n[ -s "${IPKG_INSTROOT}/lib/functions.sh" ] || exit 0\n. "${IPKG_INSTROOT}/lib/functions.sh"\nexport root="${IPKG_INSTROOT}"\nexport pkgname="%s"\n' "$PKG"; }
body() { [ -f "c/$1" ] && sed '/^\s*#!/d; /^exit 0$/d' "c/$1"; true; }
SCRIPTS=()
{ hdr; echo '[ "${IPKG_NO_SCRIPT}" = "1" ] && exit 0'; echo default_postinst; body postinst; echo 'exit 0'; } > s/post-install
SCRIPTS+=(--script "post-install:$W/s/post-install")
if [ -f c/postinst ]; then { echo '#!/bin/sh'; echo 'export PKG_UPGRADE=1'; sed '/^\s*#!/d' c/postinst; } > s/post-upgrade; SCRIPTS+=(--script "post-upgrade:$W/s/post-upgrade"); fi
{ hdr; echo default_prerm; body prerm; echo 'exit 0'; } > s/pre-deinstall
SCRIPTS+=(--script "pre-deinstall:$W/s/pre-deinstall")
if [ -f c/postrm ]; then cp c/postrm s/post-deinstall; SCRIPTS+=(--script "post-deinstall:$W/s/post-deinstall"); fi
chmod 755 s/*
OUT="$OUTDIR/$PKG-$VER.apk"
"$APK" mkpkg --info "name:$PKG" --info "version:$VER" --info "description:$DESC" \
  --info "arch:noarch" --info "license:${LIC:-unknown}" --info "origin:$PKG" \
  --info "depends:$DEPS" "${SCRIPTS[@]}" --files "$W/data" --output "$OUT"
echo "$OUT"
