#!/bin/bash
#
# 编译 BaiduTBad.dylib（arm64 + arm64e fat）
# 流程与既往 tweak 一致：clang 出对象 -> fix_abi 补 arm64e ABI v1 -> ld64 链接
# -> patch cfstring auth -> patch __objc_data isa/superclass auth -> lipo -> ldid2 签名
#
set -e
cd "$(dirname "$0")"

SDK=/home/user/theos/sdks/iPhoneOS16.5.sdk
TB=/home/user/theos/toolchain/linux/iphone/bin
CLANG=$TB/clang
LD=$TB/ld
LIPO=$TB/lipo
LDID=$TB/ldid2
NM=$TB/llvm-nm
OTOOL=$TB/otool

SRC_DIR=src
OUT_DIR=dist/Library/MobileSubstrate/DynamicLibraries
FAT=$OUT_DIR/BaiduTBad.dylib
TMP=o/btb
VERSION=$(sed -n 's/^Version: //p' control/control | head -1)
mkdir -p "$OUT_DIR" "$TMP"

SRCS_C="$SRC_DIR/pb.c $SRC_DIR/btb_proto.c"
SRCS_M="$SRC_DIR/BTBRewrite.m $SRC_DIR/BTBProtocol.m $SRC_DIR/BTBHooks.m $SRC_DIR/BTBTabs.m $SRC_DIR/BTBPersonal.m $SRC_DIR/BTBPPClass.m $SRC_DIR/BTBMyPage.m $SRC_DIR/BTBMsg.m $SRC_DIR/BTBAdSetting.m"

for ARCH in arm64 arm64e; do
  echo "== compile $ARCH"
  OBJS=""
  for s in $SRCS_C $SRCS_M; do
    o="$TMP/$ARCH-$(basename "${s%.*}").o"
    $CLANG -target $ARCH-apple-ios15.0 -isysroot "$SDK" \
        -F"$SDK/System/Library/Frameworks" \
        -I"$SRC_DIR" \
        -fobjc-arc -O2 -Wall -Wno-unused-function -Wno-unused-parameter \
        -DBTB_VERSION_STR="\"$VERSION\"" \
        -c "$s" -o "$o"
    if [ "$ARCH" = arm64e ]; then
      python3 fix_abi.py "$o" >/dev/null
    fi
    OBJS="$OBJS $o"
  done

  echo "== link $ARCH"
  $LD -dylib -arch $ARCH \
      -platform_version ios 15.0 16.5 \
      -install_name @loader_path/BaiduTBad.dylib \
      -undefined dynamic_lookup \
      -F"$SDK/System/Library/Frameworks" \
      -framework Foundation -framework CoreFoundation \
      -L"$SDK/usr/lib" -lSystem -lobjc \
      -o "$TMP/$ARCH.dylib" $OBJS
done

echo "== patch arm64e 认证指针（cfstring isa / __objc_data isa+superclass）"
python3 patch_cfstring_auth.py "$TMP/arm64e.dylib"
python3 /home/user/Doubao/chats/38461912338593538/DNSFast/tools/patch_objc_isa_auth.py "$TMP/arm64e.dylib" || true

echo "== lipo + 签名"
$LIPO -create "$TMP/arm64.dylib" "$TMP/arm64e.dylib" -output "$FAT"
$LDID -S "$FAT"

echo "== 架构确认"
$LIPO -info "$FAT"
$OTOOL -hv "$FAT" | tail -3

echo "== 危险引用检查（应为空：自建 block / dispatch）"
$OTOOL -L "$FAT" | tail -n +2 | sed 's/^/    /'
BLK=$($NM -u "$FAT" 2>/dev/null | grep -E "_dispatch_once|_Block_copy|__NSConcreteStackBlock" || true)
if [ -n "$BLK" ]; then
  echo "!! 仍有 block/dispatch 引用："; echo "$BLK"
fi

echo "== 自研未定义符号检查（应为空）"
MISSING=$($NM -u "$FAT" 2>/dev/null | grep -E "^_?BTB[A-Z][A-Za-z]*$" | sort -u || true)
if [ -n "$MISSING" ]; then
  echo "!!! 致命：存在未定义自研符号，装机将导致 dylib 载入失败："
  echo "$MISSING"
  exit 1
fi

ls -l "$FAT"
echo "== 编译完成：$FAT"
