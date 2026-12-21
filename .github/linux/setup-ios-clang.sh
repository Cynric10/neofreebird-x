#!/usr/bin/env bash
# Richtet die Theos-Linux-Toolchain (L1ghtmann, clang 11) für aktuelle iOS-SDKs ein.
#
# Warum: clang 11 versteht die Header des iOS-26-SDKs nicht (TargetConditionals.h
# erkennt das Ziel nicht als iOS, SubFrameworks wie UIUtilities fehlen im Suchpfad).
# Darum werden clang/clang++ der Toolchain durch Wrapper auf einen neueren clang
# (>= 20) ersetzt. Linker (ld64), ar, ranlib, ldid usw. bleiben aus der Toolchain.
#
# Zusätzlich:
# - "-fmodule-feature found_incompatible_headers__check_search_paths": der Upstream-
#   clang bindet auf Darwin <float.h> des SDK per include_next ein; das SDK sperrt
#   dieses Modul sonst absichtlich (Apple-clang macht das anders).
# - kleine Laufzeit-Bibliothek mit __isPlatformVersionAtLeast/__isOSVersionAtLeast
#   (@available), die sonst aus compiler-rt (libclang_rt.ios.a) käme, das unter
#   Linux fehlt. Wird nur gelinkt, wenn ein Binary sie braucht.
# - <triple>-ranlib-Symlinks, die cctools-ar intern aufruft.
#
# Aufruf: setup-ios-clang.sh <toolchain-bin-dir> <clang> <clang++> <sdk-dir>
set -euo pipefail

TC="$(cd "$1" && pwd)"
REAL_CC="$2"
REAL_CXX="$3"
SDK="$4"

"$REAL_CC" --version | head -1

for t in aarch64-apple-darwin14 arm64-apple-darwin14; do
  ln -sf ranlib "$TC/$t-ranlib"
done

for pair in "clang:$REAL_CC" "clang++:$REAL_CXX"; do
  name="${pair%%:*}"
  real="${pair#*:}"
  rm -f "$TC/$name"
  cat > "$TC/$name" <<WRAP
#!/usr/bin/env bash
TC="\$(dirname "\$(readlink -f "\$0")")"
sdk=""; prev=""; link=1
for a in "\$@"; do
  [ "\$prev" = "-isysroot" ] && sdk="\$a"
  case "\$a" in -c|-E|-S|-M|-MM|-fsyntax-only|--version|-v|-###) link=0 ;; esac
  prev="\$a"
done
extra=(-Xclang -fmodule-feature -Xclang found_incompatible_headers__check_search_paths -Wno-unused-command-line-argument)
[ -n "\$sdk" ] && [ -d "\$sdk/System/Library/SubFrameworks" ] && extra+=(-iframework "\$sdk/System/Library/SubFrameworks")
post=()
[ "\$link" = 1 ] && [ -f "\$TC/../lib/libios_rt_compat.a" ] && post+=("\$TC/../lib/libios_rt_compat.a")
exec "$real" -B"\$TC" -fuse-ld="\$TC/ld" "\${extra[@]}" "\$@" "\${post[@]}"
WRAP
  chmod +x "$TC/$name"
done

# Ersatz für compiler-rt os_version_check (gleiche Logik wie compiler-rt auf iOS >= 14)
WORK="$(mktemp -d)"
cat > "$WORK/os_version_check.c" <<'C'
#include <stdint.h>
#include <stdbool.h>
typedef struct { uint32_t platform; uint32_t version; } dyld_build_version_t;
extern bool _availability_version_check(uint32_t count, dyld_build_version_t versions[]);
__attribute__((visibility("hidden")))
int32_t __isPlatformVersionAtLeast(uint32_t Platform, uint32_t Major, uint32_t Minor, uint32_t Subminor) {
  dyld_build_version_t v = { Platform, ((Major & 0xffff) << 16) | ((Minor & 0xff) << 8) | (Subminor & 0xff) };
  return _availability_version_check(1, &v);
}
__attribute__((visibility("hidden")))
int32_t __isOSVersionAtLeast(int32_t Major, int32_t Minor, int32_t Subminor) {
  return __isPlatformVersionAtLeast(2 /* PLATFORM_IOS */, (uint32_t)Major, (uint32_t)Minor, (uint32_t)Subminor);
}
C
mkdir -p "$TC/../lib"
"$TC/clang" -target arm64-apple-ios14.0 -isysroot "$SDK" -O2 -c "$WORK/os_version_check.c" -o "$WORK/os_version_check.o"
rm -f "$TC/../lib/libios_rt_compat.a"
"$TC/ar" rcs "$TC/../lib/libios_rt_compat.a" "$WORK/os_version_check.o"
rm -rf "$WORK"
echo "iOS-clang-Wrapper eingerichtet: $TC/clang -> $REAL_CC"
