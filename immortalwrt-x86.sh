#!/bin/bash
set -euo pipefail

# Git 稀疏克隆（兼容带 .git 后缀，幂等覆盖目标目录）
function git_sparse_clone() {
  local branch="$1"
  local repourl="$2"
  shift 2
  local origdir repodir tmpdir
  origdir="$PWD"
  repodir="$(basename "$repourl" .git)"
  tmpdir="$(mktemp -d)"
  git clone --depth=1 -b "$branch" --single-branch --filter=blob:none --sparse "$repourl" "$tmpdir/$repodir"
  (
    cd "$tmpdir/$repodir"
    git sparse-checkout set "$@"
    for item in "$@"; do
      local dest_name
      dest_name="$(basename "$item")"
      rm -rf "$origdir/package/$dest_name"
      mv -f "$item" "$origdir/package/$dest_name"
    done
  )
  rm -rf "$tmpdir"
}

echo "==> 检查 ImmortalWrt feed 中的 Argon 主题与配置包"
ls -d feeds/luci/themes/luci-theme-argon 2>/dev/null || echo "WARN: feeds/luci/themes/luci-theme-argon 未找到"
ls -d feeds/luci/applications/luci-app-argon-config 2>/dev/null || echo "INFO: 未发现独立 luci-app-argon-config（可能已由 luci-theme-argon 内置提供）"

echo "==> 检查 ImmortalWrt default-settings 路径"
if [ -f package/emortal/default-settings/files/99-default-settings ]; then
  echo "INFO: 检测到 package/emortal/default-settings/files/99-default-settings"
fi

echo "==> 移除将被第三方源替换的冲突包"
rm -rf feeds/luci/applications/luci-app-passwall
rm -rf feeds/luci/applications/luci-app-mosdns
rm -rf feeds/packages/net/mosdns
rm -rf feeds/packages/net/v2ray-geodata
rm -rf feeds/passwall_packages/v2ray-geodata
rm -rf feeds/packages/net/speedtest-cli

echo "==> 克隆 PassWall (LuCI)"
tmpdir="$(mktemp -d)"
git clone --depth=1 -b main https://github.com/Openwrt-Passwall/openwrt-passwall.git "$tmpdir/passwall"
rm -rf package/luci-app-passwall
mv -f "$tmpdir/passwall/luci-app-passwall" package/luci-app-passwall
rm -rf "$tmpdir"

echo "==> 克隆 MosDNS v5 与 v2ray-geodata"
rm -rf package/mosdns package/v2ray-geodata
git clone --depth=1 -b v5 https://github.com/sbwml/luci-app-mosdns.git package/mosdns
git clone --depth=1 https://github.com/sbwml/v2ray-geodata.git package/v2ray-geodata

echo "==> 克隆 QuickStart 与 OpenList"
git_sparse_clone main https://github.com/kiddin9/op-packages.git luci-app-quickstart quickstart
if [ ! -d feeds/luci/applications/luci-app-openlist ]; then
  echo "INFO: feed 中未内置 luci-app-openlist，尝试从 kiddin9/op-packages 稀疏克隆"
  git_sparse_clone main https://github.com/kiddin9/op-packages.git luci-app-openlist openlist
  [ -d package/luci-app-openlist ] || { echo "ERROR: 未找到 luci-app-openlist，请检查源仓库"; exit 1; }
fi

echo "==> 克隆 netspeedtest 与 speedtest-cli"
tmpdir="$(mktemp -d)"
git clone --depth=1 https://github.com/sbwml/openwrt_pkgs.git "$tmpdir/openwrt_pkgs"
rm -rf package/netspeedtest
mkdir -p package/netspeedtest
mv -f "$tmpdir/openwrt_pkgs/luci-app-netspeedtest" "$tmpdir/openwrt_pkgs/speedtest-cli" package/netspeedtest/
rm -rf "$tmpdir"

echo "==> 克隆 luci-app-onliner"
git_sparse_clone main https://github.com/haiibo/packages.git luci-app-onliner
if [ -f package/luci-app-onliner/root/usr/share/onliner/setnlbw.sh ]; then
  chmod 755 package/luci-app-onliner/root/usr/share/onliner/setnlbw.sh
fi

echo "==> 修复 apk 下 PKG_VERSION 多余的 -r 后缀"
for mf in \
  package/luci-app-quickstart/Makefile \
  package/quickstart/Makefile \
  package/luci-app-openlist/Makefile \
  package/openlist/Makefile \
  package/luci-app-onliner/Makefile; do
  if [ -f "$mf" ]; then
    sed -i '/^PKG_VERSION:=/s/-r[0-9]\+//g' "$mf"
  fi
done

echo "==> 修正第三方包 Makefile 相对路径"
for dir in \
  package/luci-app-passwall \
  package/luci-app-quickstart \
  package/quickstart \
  package/luci-app-openlist \
  package/openlist \
  package/luci-app-onliner \
  package/netspeedtest; do
  if [ -d "$dir" ]; then
    while IFS= read -r mf; do
      sed -i 's|\.\./\.\./luci\.mk|$(TOPDIR)/feeds/luci/luci.mk|g' "$mf"
      sed -i 's|\.\./\.\./lang/golang/golang-package\.mk|$(TOPDIR)/feeds/packages/lang/golang/golang-package.mk|g' "$mf"
      sed -i 's|PKG_SOURCE_URL:=@GHREPO|PKG_SOURCE_URL:=https://github.com|g' "$mf"
      sed -i 's|PKG_SOURCE_URL:=@GHCODELOAD|PKG_SOURCE_URL:=https://codeload.github.com|g' "$mf"
    done < <(find "$dir" -maxdepth 2 -name "Makefile")
  fi
done

echo "==> 写入 uci-defaults 初始化脚本"
mkdir -p files/etc/uci-defaults
if [ -n "${GITHUB_WORKSPACE:-}" ] && [ -f "$GITHUB_WORKSPACE/scripts/init-settings.sh" ]; then
  cp -f "$GITHUB_WORKSPACE/scripts/init-settings.sh" files/etc/uci-defaults/99-init-settings
  dos2unix files/etc/uci-defaults/99-init-settings 2>/dev/null || sed -i 's/\r$//' files/etc/uci-defaults/99-init-settings
  chmod 755 files/etc/uci-defaults/99-init-settings
fi

cat <<'EOF' > files/etc/uci-defaults/99-custom-settings
#!/bin/sh

# 调整 nlbwmon 刷新间隔以配合 luci-app-onliner
if uci -q get nlbwmon.@nlbwmon[0] >/dev/null; then
  uci set nlbwmon.@nlbwmon[0].refresh_interval='2s'
  uci commit nlbwmon
fi

exit 0
EOF
chmod 755 files/etc/uci-defaults/99-custom-settings
