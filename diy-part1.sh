#!/bin/bash
# ================================================================
# diy-part1.sh —— 拉取可选 LuCI 插件到 package/custom
# 运行目录：上游源码根目录；时机：feeds install 之后、加载 .config / defconfig 之前
#
# 由 workflow 的 plugins 输入注入 DIY_PLUGINS：
#   none   —— 不拉任何插件（默认，最安全）
#   common —— passwall / smartdns / mosdns / taskplan / nikki / fluent
#   all    —— 下表全部插件
#   也可直接填空格分隔的包名，例如 "luci-app-tailscale luci-app-openclash"
#
# ⚠ 拉进 package/custom 只是让包可被索引；还需要把
#   CONFIG_PACKAGE_<包名>=y 写进 configs/common.config 才会真正编译。
# ⚠ 源码树/feeds 已有同名包时会跳过，避免 package index 出现重复包。
# ================================================================

set -u

MODE="${DIY_PLUGINS:-none}"
PKG_DIR="package/custom"
echo "=========================================="
echo "拉取可选插件 (diy-part1.sh): ${MODE}"
echo "=========================================="

clone() {
  local url="$1" dir="$2" br="$3"
  if [ -n "$br" ]; then
    git clone --depth 1 -b "$br" "$url" "$dir" >/dev/null 2>&1
  else
    git clone --depth 1 "$url" "$dir" >/dev/null 2>&1
  fi
}

# Argon 主题沿用上游 kenzok8 feed 的 luci-theme-argon（自带 po/zh_Hans）。
# 其中文翻译包由 CONFIG_LUCI_LANG_zh_Hans=y 统一带出，无需换源。

# ================================================================
# FTTR 源码替换（与 plugins 选择无关，始终执行）
#   feeds/rtl9617c/openwrt-fttr 子模块在 crysister/rtl9617c-packages 里
#   pin 在 dd23aea（2026-12-08）。这里把它切到上游 main 的指定提交：
#   带上 PPE/bridge offload 初始化修复、OMCI reconcile、管理代理修复，
#   以及 reboot ONU 命令。TYFZA1 的 FPGA 驱动与 fpga.rs 本身未变动。
#   改目标：workflow 里设 FTTR_GIT_REF=<提交号或分支>；设为空则跳过。
# ================================================================
FTTR_GIT_REF="${FTTR_GIT_REF:-154d86efe269082019ae9cbe2f5ad3313e4182b5}"

pin_fttr_source() {
  [ -n "${FTTR_GIT_REF:-}" ] || { echo "FTTR 源码替换已跳过（FTTR_GIT_REF 为空）"; return 0; }

  local d="" dir=""
  for d in feeds/*/openwrt-fttr; do
    # 子模块的 .git 是文件（gitlink 指针），只能用 -e 判断
    if [ -e "$d/.git" ]; then dir="$d"; break; fi
  done
  if [ -z "$dir" ]; then
    echo "::error::未找到 openwrt-fttr 子模块目录（feeds/*/openwrt-fttr），无法替换 FTTR 源码"
    exit 1
  fi

  local before after subject
  before="$(git -C "$dir" rev-parse --short HEAD 2>/dev/null || echo unknown)"

  if ! git -C "$dir" fetch --depth 50 origin "$FTTR_GIT_REF" >/dev/null 2>&1; then
    # 不支持按提交号 fetch 时，退回拉 main 再 checkout
    if ! git -C "$dir" fetch --depth 200 origin main >/dev/null 2>&1; then
      echo "::error::FTTR 拉取 $FTTR_GIT_REF 失败（当前 $before），停止构建"
      exit 1
    fi
  fi

  if ! git -C "$dir" -c advice.detachedHead=false checkout -q -f "$FTTR_GIT_REF"; then
    echo "::error::FTTR 切换到 $FTTR_GIT_REF 失败（当前 $before），停止构建"
    exit 1
  fi

  after="$(git -C "$dir" rev-parse --short HEAD)"
  subject="$(git -C "$dir" log -1 --pretty=%s)"
  echo "✅ FTTR 源码 $before -> $after"
  echo "   HEAD: $after  $subject"
}
pin_fttr_source

if [ "$MODE" = "none" ] || [ -z "$MODE" ]; then
  echo "未启用可选插件"
  exit 0
fi

# name|repo|branch|subdir(可空)
PLUGINS="
luci-app-passwall|https://github.com/Openwrt-Passwall/openwrt-passwall|main|luci-app-passwall
luci-app-openclash|https://github.com/vernesong/OpenClash|master|luci-app-openclash
luci-app-mosdns|https://github.com/sbwml/luci-app-mosdns|v5|luci-app-mosdns
luci-app-smartdns|https://github.com/pymumu/luci-app-smartdns|master|
luci-app-tailscale|https://github.com/asvow/luci-app-tailscale|main|
luci-app-openlist2|https://github.com/sbwml/luci-app-openlist2|main|luci-app-openlist2
luci-app-lucky|https://github.com/sirpdboy/luci-app-lucky|main|luci-app-lucky
luci-app-owq-wol|https://github.com/isalikai/luci-app-owq-wol|main|
luci-app-watchdog|https://github.com/sirpdboy/luci-app-watchdog|main|luci-app-watchdog
luci-app-taskplan|https://github.com/sirpdboy/luci-app-taskplan|main|luci-app-taskplan
luci-app-easytier|https://github.com/EasyTier/luci-app-easytier|main|luci-app-easytier
luci-theme-fluent|https://github.com/LazuliKao/luci-theme-fluent|package|luci-theme-fluent
luci-app-nikki|https://github.com/nikkinikki-org/OpenWrt-nikki|main|luci-app-nikki
"

case "$MODE" in
  common)
    ENABLED="luci-app-passwall luci-app-smartdns luci-app-mosdns luci-app-taskplan luci-app-nikki luci-theme-fluent" ;;
  all)
    ENABLED=$(printf '%s\n' "$PLUGINS" | cut -d'|' -f1 | tr '\n' ' ') ;;
  *)
    ENABLED="$MODE" ;;
esac

mkdir -p "$PKG_DIR"

add_plugin() {
  local name="$1" url="$2" br="$3" sub="$4"

  if find package -maxdepth 5 -type d -name "$name" 2>/dev/null | grep -q .; then
    echo "跳过 $name：源码树已存在同名包"
    return 0
  fi

  local tmp src=""
  tmp="$(mktemp -d)/src"
  if ! clone "$url" "$tmp" "$br"; then
    echo "::warning::$name 拉取失败，跳过"
    return 0
  fi

  if [ -n "$sub" ] && [ -f "$tmp/$sub/Makefile" ]; then
    src="$tmp/$sub"
  elif [ -f "$tmp/$name/Makefile" ]; then
    src="$tmp/$name"
  elif [ -f "$tmp/Makefile" ]; then
    src="$tmp"
  fi

  if [ -z "$src" ]; then
    echo "::warning::$name 未找到 Makefile，跳过"
    return 0
  fi

  rm -rf "$PKG_DIR/$name"
  cp -r "$src" "$PKG_DIR/$name"
  echo "✅ $name -> $PKG_DIR/$name"
}

while IFS='|' read -r name url br sub; do
  [ -z "$name" ] && continue
  case " $ENABLED " in
    *" $name "*) add_plugin "$name" "$url" "$br" "$sub" ;;
  esac
done <<EOF
$PLUGINS
EOF

# watchdog 是 monorepo：前端依赖 watchdog 本体，两个包都要拷
case " $ENABLED " in
  *" luci-app-watchdog "*)
    tmp="$(mktemp -d)/wd"
    if clone https://github.com/sirpdboy/luci-app-watchdog "$tmp" main \
       && [ -f "$tmp/watchdog/Makefile" ]; then
      rm -rf "$PKG_DIR/watchdog"
      cp -r "$tmp/watchdog" "$PKG_DIR/"
      echo "✅ watchdog 后端 -> $PKG_DIR/watchdog"
    fi
    ;;
esac

# nikki 是 monorepo：luci-app-nikki 依赖 nikki，nikki 依赖 mihomo 虚拟包
# 需把 nikki 核心与 mihomo-meta 一并拷进 package/custom（meta 版提供 mihomo）
case " $ENABLED " in
  *" luci-app-nikki "*)
    tmp="$(mktemp -d)/nikki"
    if clone https://github.com/nikkinikki-org/OpenWrt-nikki "$tmp" main; then
      for p in nikki mihomo-meta; do
        if [ -f "$tmp/$p/Makefile" ] && [ ! -d "$PKG_DIR/$p" ]; then
          cp -r "$tmp/$p" "$PKG_DIR/$p"
          echo "✅ $p -> $PKG_DIR/$p"
        elif [ -d "$PKG_DIR/$p" ]; then
          echo "跳过 $p：$PKG_DIR/$p 已存在"
        fi
      done
    else
      echo "::warning::nikki 依赖包拉取失败，luci-app-nikki 可能编译失败"
    fi
    ;;
esac

echo "diy-part1.sh 完成"
