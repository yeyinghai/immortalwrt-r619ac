#!/usr/bin/env bash
# 用官方 ImageBuilder 生成 P&W R619AC 128M 固件
# 环境变量：VERSION LAN_IP SELECTED(空格分隔的包) EXTRA(空格分隔，-pkg 表示去掉)
set -euo pipefail

VERSION="${VERSION:-25.12.2}"
LAN_IP="${LAN_IP:-192.168.2.1}"
PROFILE="p2w_r619ac-128m"
TARGET="ipq40xx/generic"
ARCH="arm_cortex-a7_neon-vfpv4"
BASE="https://downloads.immortalwrt.org/releases/${VERSION}"
WORK="$(pwd)"

echo "==> 版本 ${VERSION}，机型 ${PROFILE}"

# 1. 下载并解压 ImageBuilder（25.x 是 .tar.zst，老版本可能是 .tar.xz）
IB_NAME=$(curl -fsSL "${BASE}/targets/${TARGET}/" | grep -o 'immortalwrt-imagebuilder-[^"<>]*Linux-x86_64\.tar\.\(zst\|xz\)' | head -n1)
[ -n "$IB_NAME" ] || { echo "找不到 ${VERSION} 的 ImageBuilder，请检查版本号"; exit 1; }
echo "==> 下载 ${IB_NAME}"
curl -fL --retry 3 -o "/tmp/${IB_NAME}" "${BASE}/targets/${TARGET}/${IB_NAME}"
mkdir -p ib && tar -xf "/tmp/${IB_NAME}" -C ib --strip-components=1

# 2. 拉取软件包索引，用来判断中文语言包是否存在
: > /tmp/allpkgs.txt
for feed in base luci packages; do
  if curl -fsSL "${BASE}/packages/${ARCH}/${feed}/index.json" -o "/tmp/idx_${feed}.json"; then
    python3 -c "import json,sys;print('\n'.join(json.load(open(sys.argv[1]))['packages'].keys()))" "/tmp/idx_${feed}.json" >> /tmp/allpkgs.txt
  fi
done

# 3. 组合包列表：packages.txt + 勾选的插件 + 额外包
LIST=$(sed 's/#.*//' "${WORK}/packages.txt" | tr -s ' \t\r\n' ' ')
LIST="${LIST} ${SELECTED:-} ${EXTRA:-}"

# 3.5 自制插件：luci-app-sshguard（SSH 登录预警），从 yeyinghai/openwrt-safedog 源码现打 apk 放进 ImageBuilder 本地包目录
if echo " ${LIST} " | grep -q ' luci-app-sshguard '; then
  echo "==> 打包 luci-app-sshguard"
  rm -rf /tmp/safedog && git clone -q --depth 1 https://github.com/yeyinghai/openwrt-safedog.git /tmp/safedog
  APK="${WORK}/ib/staging_dir/host/bin/apk" /tmp/safedog/build-apk.sh
  cp /tmp/safedog/dist/*.apk "${WORK}/ib/packages/"
  mkdir -p "${WORK}/out" && cp /tmp/safedog/dist/*.apk "${WORK}/out/"
fi

# 3.6 第三方主题：MaoFan 猫点饭（github.com/huladabang/luci-theme-maofan），下载官方 Release 的 ipk 转成 apk
MAOFAN_VER="${MAOFAN_VER:-1.2.0}"
if echo " ${LIST} " | grep -q ' luci-theme-maofan '; then
  echo "==> 打包 MaoFan ${MAOFAN_VER}"
  MF=/tmp/maofan && rm -rf $MF && mkdir -p $MF/apk
  U="https://github.com/huladabang/luci-theme-maofan/releases/download/v${MAOFAN_VER}"
  for p in maofan-data luci-app-maofan luci-theme-maofan; do
    curl -fsSL -o "$MF/$p.ipk" "$U/${p}_${MAOFAN_VER}-r1_all.ipk"
  done
  curl -fsSL -o "$MF/maofan-stun" "$U/maofan-stun-linux-armv7"
  curl -fsSL -o "$MF/SHA256SUMS.txt" "$U/SHA256SUMS.txt"
  (cd $MF && for f in maofan-data luci-app-maofan luci-theme-maofan; do grep " ${f}_${MAOFAN_VER}-r1_all.ipk\$" SHA256SUMS.txt | sed "s| ${f}_.*| $f.ipk|"; done > v.sums && grep ' maofan-stun-linux-armv7$' SHA256SUMS.txt | sed 's| maofan-stun-linux-armv7| maofan-stun|' >> v.sums && sha256sum -c v.sums)
  for p in maofan-data luci-app-maofan luci-theme-maofan; do
    APK="${WORK}/ib/staging_dir/host/bin/apk" "${WORK}/scripts/ipk2apk.sh" "$MF/$p.ipk" "$MF/apk"
  done
  cp $MF/apk/*.apk "${WORK}/ib/packages/"
  mkdir -p "${WORK}/out" && cp $MF/apk/*.apk "${WORK}/out/"
  LIST="${LIST} luci-app-maofan"
fi

PKGS=()
REMOVE=()
for p in $LIST; do
  case "$p" in
    -*) REMOVE+=("$p") ;;
    *)  PKGS+=("$p") ;;
  esac
done

# 自动补中文语言包
for p in "${PKGS[@]}"; do
  if [[ "$p" == luci-app-* ]]; then
    i18n="luci-i18n-${p#luci-app-}-zh-cn"
    grep -qx "$i18n" /tmp/allpkgs.txt && PKGS+=("$i18n")
  fi
done

FINAL=$(printf '%s\n' "${PKGS[@]}" "${REMOVE[@]}" | awk 'NF && !seen[$0]++' | tr '\n' ' ')
echo "==> 包列表：${FINAL}"
echo "$FINAL" > "${WORK}/packages.final.txt"

# 4. 首次开机设置（只设 LAN IP，不含任何密码）
rm -rf "${WORK}/ib/files" && mkdir -p "${WORK}/ib/files"
[ -d "${WORK}/files" ] && cp -a "${WORK}/files/." "${WORK}/ib/files/"
mkdir -p "${WORK}/ib/files/etc/uci-defaults"
if [ -f "/tmp/maofan/maofan-stun" ]; then
  install -D -m 0755 /tmp/maofan/maofan-stun "${WORK}/ib/files/usr/libexec/maofan-stun"
  mkdir -p "${WORK}/ib/files/etc/uci-defaults"
  # 首次开机默认用 MaoFan 主题（排在 Argon 的 uci-defaults 之后），Argon 仍可在 系统 → 系统 → 语言和界面 里切回
  printf "uci -q set luci.main.mediaurlbase='/luci-static/maofan'\nuci -q commit luci\nexit 0\n" > "${WORK}/ib/files/etc/uci-defaults/99-maofan-default"
fi
cat > "${WORK}/ib/files/etc/uci-defaults/99-custom-lan" <<EOF
uci -q set network.lan.ipaddr='${LAN_IP}'
uci -q commit network
exit 0
EOF

# 5. 生成固件
cd "${WORK}/ib"
make image PROFILE="${PROFILE}" PACKAGES="${FINAL}" FILES="files" EXTRA_IMAGE_NAME="custom"

OUT="${WORK}/ib/bin/targets/${TARGET}"
mkdir -p "${WORK}/out"
cp "${OUT}"/*"${PROFILE}"*squashfs-factory.ubi "${WORK}/out/"
cp "${OUT}"/*"${PROFILE}"*squashfs-sysupgrade.bin "${WORK}/out/"
cp "${OUT}"/*"${PROFILE}"*.manifest "${WORK}/out/" 2>/dev/null || true
cp "${WORK}/packages.final.txt" "${WORK}/out/"
cd "${WORK}/out" && sha256sum *.ubi *.bin *.apk 2>/dev/null > sha256sums.txt || true
ls -lh "${WORK}/out"
