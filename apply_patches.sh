#!/bin/bash
set -euo pipefail

ROOT=/tmp/lineage
BACKUP=/workspaces/Lineage-tianchi/backup_sony/sony
cd "$ROOT"

echo "[1/7] Swap 8 Go"
if ! swapon --show | grep -q /tmp/swapfile; then
  if [ ! -f /tmp/swapfile ]; then
    sudo fallocate -l 8G /tmp/swapfile
    sudo chmod 600 /tmp/swapfile
    sudo mkswap /tmp/swapfile
  fi
  sudo swapon /tmp/swapfile
fi
swapon --show

echo "[2/7] Restauration device/sony depuis backup"
mkdir -p device/sony
cp -a "$BACKUP/tianchi/." device/sony/tianchi/
cp -a "$BACKUP/yukon/." device/sony/yukon/
ln -sfn msm8226 kernel/sony/msm

echo "[3/7] Neutraliser roomservice / repo manifest (build sans .repo projects)"
# build-manifest.xml appelle `python3 .repo/repo/repo manifest ...` ; si .repo/projects est absent
# (après nettoyage), on shim pour retourner le manifest local.
if [ -d .repo/repo ] && [ ! -f .repo/repo/repo.real ]; then
  cp .repo/repo/repo .repo/repo/repo.real 2>/dev/null || true
fi
if [ -d .repo/repo ]; then
cat > .repo/repo/repo <<'PYREPO'
#!/usr/bin/env python3
import os, sys
if len(sys.argv) > 1 and sys.argv[1] == 'manifest':
    for p in ['.repo/manifests/default.xml', '.repo/manifest.xml']:
        if os.path.exists(p):
            sys.stdout.write(open(p).read()); sys.exit(0)
    sys.stdout.write('<manifest/>\n'); sys.exit(0)
real = os.path.join(os.path.dirname(__file__), 'repo.real')
if os.path.exists(real):
    os.execv(real, [real] + sys.argv[1:])
sys.exit(0)
PYREPO
chmod +x .repo/repo/repo
fi
mkdir -p vendor/lineage/build/tools
cat > vendor/lineage/build/tools/roomservice.py <<'PY'
#!/usr/bin/env python
from __future__ import print_function
import sys
sys.exit(0)
PY
chmod +x vendor/lineage/build/tools/roomservice.py

echo "[4/7] Correctifs noyau 3.4 pour GCC 13 (arm-linux-gnueabi-gcc 13)"
K=kernel/sony/msm8226
# compiler-gcc13.h
cp -f "$K/include/linux/compiler-gcc5.h" "$K/include/linux/compiler-gcc13.h" 2>/dev/null || \
  cp -f "$K/include/linux/compiler-gcc4.h" "$K/include/linux/compiler-gcc13.h"
# -fgnu89-inline (évite erreurs d'inline avec GCC moderne)
if ! grep -q -- '-fgnu89-inline' "$K/Makefile"; then
  sed -i '/^KBUILD_CFLAGS   := -Wall -Wundef -Wstrict-prototypes -Wno-trigraphs \\/a\                     -fgnu89-inline \\' "$K/Makefile"
fi
# dtc-lexer: yylloc défini deux fois (lexer + parser)
sed -i 's/^YYLTYPE yylloc;/extern YYLTYPE yylloc;/' "$K/scripts/dtc/dtc-lexer.l" || true
sed -i 's/^YYLTYPE yylloc;/extern YYLTYPE yylloc;/' "$K/scripts/dtc/dtc-lexer.lex.c_shipped" || true
# __asmeq: gcc 13 exige des chaînes correctement quotées pour .ifnc
python3 - <<'PY'
p='kernel/sony/msm8226/arch/arm/include/asm/compiler.h'
s=open(p).read()
old='#define __asmeq(x, y)  ".ifnc " x "," y " ; .err ; .endif\\n\\t"'
new='#define __asmeq(x, y)  ".ifnc \\"" x "\\",\\"" y "\\" ; .err ; .endif\\n\\t"'
if old in s:
    open(p,'w').write(s.replace(old,new))
    print('patched __asmeq')
else:
    print('__asmeq already patched or different')
PY
# put_user: GCC 13 optimise le binding registre "r2" quand const -> .err __asmeq
python3 - <<'PY'
p='kernel/sony/msm8226/arch/arm/include/asm/uaccess.h'
s=open(p).read()
old='register const typeof(*(p)) __r2 asm("r2") = (x);'
new='register typeof(*(p)) __r2 asm("r2") = (x);'
if old in s:
    open(p,'w').write(s.replace(old,new)); print('patched put_user')
else:
    print('put_user already patched')
PY
# Sections ASM: gcc-arm-gnueabi 13 rejette la syntaxe "#alloc,#execinstr"
python3 - <<'PY'
import glob, re
for f in glob.glob('kernel/sony/msm8226/arch/arm/**/*.S', recursive=True)+glob.glob('kernel/sony/msm8226/arch/arm/**/*.S', recursive=True):
    s=open(f).read()
    n=re.sub(r'(\.section\s+"[^"]+"\s*,\s*)#alloc\s*,\s*#execinstr', r'\1"ax", %progbits\t@ was #alloc,#execinstr', s)
    n=re.sub(r'(\.section\s+\.start\s*,\s*)#alloc\s*,\s*#execinstr', r'\1"ax",%progbits', n)
    n=re.sub(r'(\.section\s+\.piggydata\s*,\s*)#alloc\b', r'\1"a"', n)
    if n!=s:
        open(f,'w').write(n); print('patched',f)
PY
# Compression noyau: lzop est bloqué par le sandbox Android, utiliser gzip
sed -i 's/^CONFIG_KERNEL_LZO=y/# CONFIG_KERNEL_LZO is not set\nCONFIG_KERNEL_GZIP=y/' "$K/arch/arm/configs/aosp_yukon_tianchi_defconfig"
# section mismatch modpost fatal sur ce vieux noyau MSM
if ! grep -q 'TARGET_KERNEL_ADDITIONAL_FLAGS' device/sony/yukon/BoardConfig.mk; then
  printf '\n# GCC 13/modpost: tolerate legacy section-mismatch warnings\nTARGET_KERNEL_ADDITIONAL_FLAGS := CONFIG_NO_ERROR_ON_MISMATCH=y\n' >> device/sony/yukon/BoardConfig.mk
fi

# Lineage 19.1: wrapper init_sony legacy (cm-13) casse quand root/init n'est pas un fichier
python3 - <<'PY2'
p='device/sony/yukon/Android.mk'
s=open(p).read()
old = """root_init      := $(TARGET_ROOT_OUT)/init
root_init_real := $(TARGET_ROOT_OUT)/init.real

	# If /init is a file and not a symlink then rename it to /init.real
	# and make /init be a symlink to /sbin/init_sony (which will execute
	# /init.real, if appropriate.
$(root_init_real): $(root_init) $(PRODUCT_OUT)/utilities/init_sony $(PRODUCT_OUT)/utilities/toybox
	cp $(PRODUCT_OUT)/utilities/toybox $(TARGET_ROOT_OUT)/sbin/toybox
	cp $(PRODUCT_OUT)/utilities/init_sony $(TARGET_ROOT_OUT)/sbin/init_sony
	$(hide) if [ ! -L $(root_init) ]; then \
	  echo "/init $(root_init) isn't a symlink"; \
	  mv $(root_init) $(root_init_real); \
	  ln -s sbin/init_sony $(root_init); \
	else \
	  echo "/init $(root_init) is already a symlink"; \
	fi

ALL_DEFAULT_INSTALLED_MODULES += $(root_init_real)"""
new = """root_init      := $(TARGET_ROOT_OUT)/init
root_init_real := $(TARGET_ROOT_OUT)/init.real

# Legacy CM-13 init_sony wrapper. On Lineage 19.1 ramdisk/system-as-root layouts
# $(TARGET_ROOT_OUT)/init may not exist as a plain file; skip in that case.
ifneq ($(wildcard $(root_init)),)
$(root_init_real): $(root_init) $(PRODUCT_OUT)/utilities/init_sony $(PRODUCT_OUT)/utilities/toybox | $(TARGET_ROOT_OUT)/sbin
	cp $(PRODUCT_OUT)/utilities/toybox $(TARGET_ROOT_OUT)/sbin/toybox
	cp $(PRODUCT_OUT)/utilities/init_sony $(TARGET_ROOT_OUT)/sbin/init_sony
	$(hide) if [ -f $(root_init) ] && [ ! -L $(root_init) ]; then \
	  echo "/init $(root_init) isn't a symlink"; \
	  mv $(root_init) $(root_init_real); \
	  ln -s sbin/init_sony $(root_init); \
	else \
	  echo "/init is already a symlink; skipping init_sony wrapper"; \
	  if [ ! -e $(root_init_real) ]; then cp -a $(root_init) $(root_init_real); fi; \
	fi
ALL_DEFAULT_INSTALLED_MODULES += $(root_init_real)
endif"""
if old in s:
    open(p,'w').write(s.replace(old,new)); print('patched Android.mk')
elif 'skip in that case' in s:
    print('Android.mk already patched')
else:
    print('Android.mk pattern not found')
PY2

echo "[5/7] Toolchain arm-linux-androidkernel-* (GCC 13 système)"
BIN=prebuilts/gcc/linux-x86/arm/arm-linux-androideabi-4.9/bin
mkdir -p "$BIN"
for t in /usr/bin/arm-linux-gnueabi-*; do
  name=$(basename "$t" | sed 's/arm-linux-gnueabi-/arm-linux-androidkernel-/')
  ln -sfn "$t" "$BIN/$name"
done

echo "[6/7] Sanity checks"
test -f "$K/include/linux/compiler-gcc13.h"
grep -q -- '-fgnu89-inline' "$K/Makefile"
grep -q 'extern YYLTYPE yylloc' "$K/scripts/dtc/dtc-lexer.l"
grep -q 'extern YYLTYPE yylloc' "$K/scripts/dtc/dtc-lexer.lex.c_shipped"
grep -q '"ax", %progbits' "$K/arch/arm/mm/proc-v7.S"
grep -q 'CONFIG_KERNEL_GZIP=y' "$K/arch/arm/configs/aosp_yukon_tianchi_defconfig"

# HAL power.yukon (cm-13) incompatible API Lineage 19.1 -> shim minimal
cat > device/sony/yukon/power/power.c <<'C'
/*
 * Minimal power HAL shim for yukon on Lineage 19.1 (legacy cm-13 sources).
 */
#define LOG_TAG "YukonPowerHAL"

#include <errno.h>
#include <string.h>
#include <sys/types.h>
#include <sys/stat.h>
#include <fcntl.h>

#include <log/log.h>
#include <hardware/power.h>

static void power_init(struct power_module *module)
{
    (void)module;
    ALOGI("Yukon simple power HAL init");
}

static void power_set_interactive(struct power_module *module, int on)
{
    (void)module;
    (void)on;
}

static void power_hint(struct power_module *module, power_hint_t hint, void *data)
{
    (void)module;
    (void)hint;
    (void)data;
}

static void set_feature(struct power_module *module, feature_t feature, int state)
{
    (void)module;
    (void)feature;
    (void)state;
}

static struct hw_module_methods_t power_module_methods = {
    .open = NULL,
};

struct power_module HAL_MODULE_INFO_SYM = {
    .common = {
        .tag = HARDWARE_MODULE_TAG,
        .module_api_version = POWER_MODULE_API_VERSION_0_3,
        .hal_api_version = HARDWARE_HAL_API_VERSION,
        .id = POWER_HARDWARE_MODULE_ID,
        .name = "Yukon Power HAL",
        .author = "Lineage build (shim)",
        .methods = &power_module_methods,
    },
    .init = power_init,
    .powerHint = power_hint,
    .setInteractive = power_set_interactive,
    .setFeature = set_feature,
};
C

# generated_kernel_includes (Soong) : headers_install échoue si le dir gen n'existe pas / sandbox recréé
python3 - <<'PY2'
p='vendor/lineage/build/soong/Android.bp'
s=open(p).read()
old='cmd: "$(PATH_OVERRIDE_SOONG) $(KERNEL_MAKE_CMD) $(KERNEL_MAKE_FLAGS) -C $(TARGET_KERNEL_SOURCE) O=$(KERNEL_BUILD_OUT_PREFIX)$(genDir) ARCH=$(KERNEL_ARCH) $(KERNEL_CROSS_COMPILE) headers_install",'
new='cmd: "mkdir -p $(KERNEL_BUILD_OUT_PREFIX)$(genDir) && $(PATH_OVERRIDE_SOONG) $(KERNEL_MAKE_CMD) $(KERNEL_MAKE_FLAGS) -C $(TARGET_KERNEL_SOURCE) O=$(KERNEL_BUILD_OUT_PREFIX)$(genDir) ARCH=$(KERNEL_ARCH) $(KERNEL_CROSS_COMPILE) headers_install",'
if old in s:
    open(p,'w').write(s.replace(old,new)); print('patched generated_kernel_includes')
else:
    print('generated_kernel_includes already patched or not found')
PY2

# libbinder (host static, BINDER_IPC_32BIT=1 sur build x86_64) : cast 32-bit -> void*
python3 - <<'PY2'
p='frameworks/native/libs/binder/IPCThreadState.cpp'
s=open(p).read()
s=s.replace('<< " (" << (void*)btd->data_size','<< " (" << (void*)(uintptr_t)btd->data_size')
s=s.replace('<< " (" << (void*)btd->offsets_size','<< " (" << (void*)(uintptr_t)btd->offsets_size')
s=s.replace('const void* cmds = (const void*)bwr.write_buffer;','const void* cmds = (const void*)(uintptr_t)bwr.write_buffer;')
open(p,'w').write(s)
print('patched IPCThreadState')
PY2

# libbinder Parcel.cpp (host static, BINDER_IPC_32BIT=1) : cast 32-bit -> void*
python3 - <<'PY2'
p='frameworks/native/libs/binder/Parcel.cpp'
s=open(p).read()
s=s.replace('(void*)OBJS[i]','(void*)(uintptr_t)OBJS[i]')
open(p,'w').write(s)
print('patched Parcel')
PY2

echo "[7/7] OK - patchs appliqués"



# Signature du créateur de la ROM
export LINEAGE_BUILDTYPE="Mounir_Rahji"
export KBUILD_BUILD_USER="Mounir_Rahji"
export KBUILD_BUILD_HOST="LineageOS"
