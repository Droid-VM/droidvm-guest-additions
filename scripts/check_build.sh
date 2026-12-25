#!/bin/bash
# Out-of-tree compile-check and Linux 7.1-7.3 compatibility audit for droidvm-guest-additions.
#
# Usage:
#   ./scripts/check_build.sh [--kdir <path>] [--arch <arch>] [--cross-compile <prefix>]
#                            [--modules <csv>] [--build-root <dir>] [--keep-build]
#   ./scripts/check_build.sh --static-only [--check-config <kernel-.config>]
#
# Examples:
#   ./scripts/check_build.sh --static-only
#   ./scripts/check_build.sh --static-only --check-config /path/to/kernel-7.3/config
#   KDIR=/lib/modules/7.3.11/build ./scripts/check_build.sh
#   ./scripts/check_build.sh --kdir /path/to/linux-7.3-build --arch arm64 --cross-compile aarch64-linux-gnu-
#
# All build work runs in a temporary staging copy under /tmp (or --build-root) so the source
# checkout stays clean. Temporary files are removed on exit unless --keep-build is given.
set -euo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

KDIR="${KDIR:-/lib/modules/$(uname -r)/build}"
ARCH_ARG="${ARCH:-}"
CROSS_ARG="${CROSS_COMPILE:-}"
MODULES_CSV="gunyah_guest,virtio_gpu,virtio_media,droidvm_compass,droidvm_vibrator"
BUILD_ROOT=""
KEEP_BUILD=0
STATIC_ONLY=0
CHECK_CONFIG=""
STAGE=""

cleanup() {
	if [ "$KEEP_BUILD" -eq 0 ] && [ -n "$STAGE" ]; then
		rm -rf "$STAGE"
	fi
}
trap cleanup EXIT

PASS=0
FAIL=0
WARN=0

ok()   { PASS=$((PASS + 1)); echo "  PASS - $*"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL - $*" >&2; }
warn() { WARN=$((WARN + 1)); echo "  WARN - $*" >&2; }
die()  { echo "error: $*" >&2; exit 2; }

usage() {
	sed -n '2,16p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

while [ "$#" -gt 0 ]; do
	case "$1" in
	--kdir)
		[ "$#" -ge 2 ] || die "--kdir requires a path"
		KDIR="$2"
		shift 2
		;;
	--arch)
		[ "$#" -ge 2 ] || die "--arch requires a value"
		ARCH_ARG="$2"
		shift 2
		;;
	--cross-compile)
		[ "$#" -ge 2 ] || die "--cross-compile requires a prefix"
		CROSS_ARG="$2"
		shift 2
		;;
	--modules)
		[ "$#" -ge 2 ] || die "--modules requires a comma-separated list"
		MODULES_CSV="$2"
		shift 2
		;;
	--build-root)
		[ "$#" -ge 2 ] || die "--build-root requires a directory"
		BUILD_ROOT="$2"
		shift 2
		;;
	--keep-build)
		KEEP_BUILD=1
		shift
		;;
	--static-only)
		STATIC_ONLY=1
		shift
		;;
	--check-config)
		[ "$#" -ge 2 ] || die "--check-config requires a kernel .config path"
		CHECK_CONFIG="$2"
		shift 2
		;;
	-h|--help)
		usage
		exit 0
		;;
	*)
		die "unknown argument: $1 (try --help)"
		;;
	esac
done

# ---------------------------------------------------------------------------
# 1. Static source-level audit for Linux 7.1-7.3 compatibility invariants.
# ---------------------------------------------------------------------------
run_static_checks() {
	echo "== Static Linux 7.1-7.3 compatibility checks =="

	# Bit 5 is mainline Linux 7.2+ VIRTIO_GPU_F_BLOB_ALIGNMENT (param 9).
	# DroidVM guest-alloc must remain on bit 6 / param 10, and must NOT introduce a
	# downstream bit 9 feature flag (which could collide with future mainline bits).
	if grep -qE '^#define[[:space:]]+VIRTIO_GPU_F_CREATE_GUEST_HANDLE[[:space:]]+6$' \
		"$REPO_ROOT/virtio_gpu/virtgpu_drv.h"; then
		ok "VIRTIO_GPU_F_CREATE_GUEST_HANDLE is bit 6 (clear of 7.2+ bit 5 BLOB_ALIGNMENT)"
	else
		fail "VIRTIO_GPU_F_CREATE_GUEST_HANDLE is not bit 6 in virtio_gpu/virtgpu_drv.h"
	fi

	if grep -qE '^#define[[:space:]]+VIRTGPU_PARAM_CREATE_GUEST_HANDLE[[:space:]]+10$' \
		"$REPO_ROOT/virtio_gpu/virtgpu_drv.h"; then
		ok "VIRTGPU_PARAM_CREATE_GUEST_HANDLE is param 10 (clear of 7.2+ param 9 BLOB_ALIGNMENT)"
	else
		fail "VIRTGPU_PARAM_CREATE_GUEST_HANDLE is not param 10 in virtio_gpu/virtgpu_drv.h"
	fi

	if grep -rnE 'VIRTIO_GPU_F_MAP_INFO_POOL' "$REPO_ROOT/virtio_gpu" >/dev/null 2>&1; then
		fail "unexpected downstream feature bit VIRTIO_GPU_F_MAP_INFO_POOL found in virtio_gpu/"
	else
		ok "no downstream VIRTIO_GPU_F_MAP_INFO_POOL feature bit added (uses existing bit 6)"
	fi

	# Linux 7.1+ moved drm_buddy -> <linux/gpu_buddy.h> (gpu_buddy_*).
	if grep -qF '#include <linux/gpu_buddy.h>' "$REPO_ROOT/virtio_gpu/virtgpu_drv.h" && \
	   grep -qF 'KERNEL_VERSION(7, 1, 0)' "$REPO_ROOT/virtio_gpu/virtgpu_drv.h"; then
		ok "virtio_gpu/virtgpu_drv.h explicitly includes <linux/gpu_buddy.h> for >= 7.1"
	else
		fail "virtio_gpu/virtgpu_drv.h missing explicit <linux/gpu_buddy.h> guard for >= 7.1"
	fi

	if grep -qF '#include <linux/gpu_buddy.h>' "$REPO_ROOT/virtio_media/virtio_media_buddy.h" && \
	   grep -qF 'KERNEL_VERSION(7, 1, 0)' "$REPO_ROOT/virtio_media/virtio_media_buddy.h"; then
		ok "virtio_media/virtio_media_buddy.h explicitly includes <linux/gpu_buddy.h> for >= 7.1"
	else
		fail "virtio_media/virtio_media_buddy.h missing explicit <linux/gpu_buddy.h> guard for >= 7.1"
	fi

	# Linux 7.1+ renamed dma_buf_attach_ops.move_notify -> invalidate_mappings.
	if grep -qF '.invalidate_mappings =' "$REPO_ROOT/virtio_gpu/virtgpu_prime.c" && \
	   grep -qF 'KERNEL_VERSION(7, 1, 0)' "$REPO_ROOT/virtio_gpu/virtgpu_prime.c"; then
		ok "virtio_gpu/virtgpu_prime.c handles 7.1+ dma_buf_attach_ops.invalidate_mappings"
	else
		fail "virtio_gpu/virtgpu_prime.c missing 7.1+ invalidate_mappings guard"
	fi

	# Linux 6.13+ / 7.x requires quoted strings in MODULE_IMPORT_NS("...").
	local bad_ns
	bad_ns=$(grep -rn 'MODULE_IMPORT_NS(' \
		"$REPO_ROOT/gunyah_guest" "$REPO_ROOT/virtio_gpu" "$REPO_ROOT/virtio_media" \
		"$REPO_ROOT/droidvm_compass" "$REPO_ROOT/droidvm_vibrator" 2>/dev/null \
		| grep -v 'MODULE_IMPORT_NS("' || true)
	if [ -z "$bad_ns" ]; then
		ok "all MODULE_IMPORT_NS() declarations use 6.13+/7.x quoted string syntax"
	else
		fail "unquoted MODULE_IMPORT_NS() found: $bad_ns"
	fi

	# Linux 6.17+ v4l2_fh_add/del take (fh, file); 6.15+ removed legacy vidioc_{query,g,s}_ctrl.
	if grep -qF 'KERNEL_VERSION(6, 17, 0)' "$REPO_ROOT/virtio_media/virtio_media_driver.c" && \
	   grep -qF 'KERNEL_VERSION(6,15,0)' "$REPO_ROOT/virtio_media/virtio_media_ioctls.c"; then
		ok "virtio_media has 6.15+ control ioctl and 6.17+ v4l2_fh_add/del guards"
	else
		fail "virtio_media missing expected 6.15+/6.17+ V4L2 API guards"
	fi

	# Linux 7.3 removed strncpy(); virtio_media must use strscpy().
	if grep -rnE '\bstrncpy\s*\(' "$REPO_ROOT/virtio_media" >/dev/null 2>&1; then
		fail "removed strncpy() found in virtio_media/ (breaks Linux 7.3)"
	else
		ok "virtio_media/ has no removed strncpy() calls (Linux 7.3 safe)"
	fi

	# Linux 7.2/7.3 CVE-2026-98508/98509 guards in virtgpu_submit.c.
	if grep -qF 'drm_event_cancel_free(' "$REPO_ROOT/virtio_gpu/virtgpu_submit.c" && \
	   grep -qF 'if (!out_fence)' "$REPO_ROOT/virtio_gpu/virtgpu_submit.c"; then
		ok "virtio_gpu/virtgpu_submit.c checks fence alloc OOM and cancels unsubmitted events"
	else
		fail "virtio_gpu/virtgpu_submit.c missing fence OOM check or drm_event_cancel_free cleanup"
	fi

	# dkms.conf covers 7.x and all 5 production modules.
	if grep -qE '^BUILD_EXCLUSIVE_KERNEL="\^7\\\.\.\*"$' "$REPO_ROOT/dkms.conf"; then
		ok "dkms.conf BUILD_EXCLUSIVE_KERNEL permits Linux 7.x"
	else
		fail "dkms.conf BUILD_EXCLUSIVE_KERNEL does not match ^7\\..*"
	fi

	local mod
	for mod in gunyah_guest virtio-gpu virtio-media droidvm-compass droidvm-vibrator; do
		if grep -qF "BUILT_MODULE_NAME" "$REPO_ROOT/dkms.conf" && \
		   grep -qF "\"$mod\"" "$REPO_ROOT/dkms.conf"; then
			ok "dkms.conf lists module $mod"
		else
			fail "dkms.conf missing BUILT_MODULE_NAME entry for $mod"
		fi
	done

	# Shell syntax check on repo scripts.
	local sh_scripts=()
	local s
	for s in "$REPO_ROOT/install.sh" "$REPO_ROOT/build-packages.sh" \
		 "$REPO_ROOT/sync-virtio-media.sh" "$REPO_ROOT/packaging/hooks.sh" \
		 "$REPO_ROOT/tests/test-hooks.sh" "$REPO_ROOT/scripts/check_build.sh"; do
		[ -f "$s" ] && sh_scripts+=("$s")
	done
	if bash -n "${sh_scripts[@]}"; then
		ok "bash -n syntax check passed (${#sh_scripts[@]} scripts)"
	else
		fail "bash -n syntax check failed"
	fi
}

# ---------------------------------------------------------------------------
# 2. Optional kernel .config prerequisite check (advisory on --check-config,
#    also run against $KDIR/.config or $KDIR/include/config/auto.conf).
# ---------------------------------------------------------------------------
cfg_enabled() {
	local cfg="$1" sym="$2"
	grep -qE "^${sym}=(y|m)$" "$cfg"
}

check_kernel_config() {
	local cfg="$1"
	echo "== Kernel config prerequisite check ($cfg) =="
	[ -f "$cfg" ] || { warn "kernel config not found at $cfg (skipping config audit)"; return 0; }

	if cfg_enabled "$cfg" CONFIG_GPU_BUDDY || cfg_enabled "$cfg" CONFIG_DRM_BUDDY; then
		ok "CONFIG_GPU_BUDDY / CONFIG_DRM_BUDDY enabled (required by virtio-gpu & virtio-media pools)"
	else
		warn "neither CONFIG_GPU_BUDDY nor CONFIG_DRM_BUDDY is enabled in $cfg: virtio-gpu and virtio-media will fail modpost on gpu_buddy_* / drm_buddy_* symbols"
	fi

	if cfg_enabled "$cfg" CONFIG_DRM_GEM_SHMEM_HELPER && cfg_enabled "$cfg" CONFIG_DRM_KMS_HELPER; then
		ok "DRM KMS & GEM SHMEM helpers enabled (required by virtio-gpu)"
	else
		warn "CONFIG_DRM_KMS_HELPER or CONFIG_DRM_GEM_SHMEM_HELPER disabled in $cfg (needed by virtio-gpu)"
	fi

	if cfg_enabled "$cfg" CONFIG_VIDEO_DEV && cfg_enabled "$cfg" CONFIG_VIDEOBUF2_MEMOPS; then
		ok "V4L2 & videobuf2-memops enabled (required by virtio-media)"
	else
		warn "CONFIG_VIDEO_DEV or CONFIG_VIDEOBUF2_MEMOPS disabled in $cfg (needed by virtio-media)"
	fi

	if cfg_enabled "$cfg" CONFIG_IIO && cfg_enabled "$cfg" CONFIG_IIO_TRIGGERED_BUFFER; then
		ok "CONFIG_IIO & CONFIG_IIO_TRIGGERED_BUFFER enabled (required by droidvm-compass)"
	else
		warn "CONFIG_IIO or CONFIG_IIO_TRIGGERED_BUFFER disabled in $cfg: droidvm-compass cannot compile/load against this kernel"
	fi

	if cfg_enabled "$cfg" CONFIG_INPUT_FF_MEMLESS; then
		ok "CONFIG_INPUT_FF_MEMLESS enabled (required by droidvm-vibrator)"
	else
		warn "CONFIG_INPUT_FF_MEMLESS disabled in $cfg (needed by droidvm-vibrator)"
	fi
}

# ---------------------------------------------------------------------------
# 3. Out-of-tree Kbuild compile + modinfo/symbol verification in /tmp.
# ---------------------------------------------------------------------------
module_ko_name() {
	case "$1" in
	gunyah_guest)     echo "gunyah_guest.ko" ;;
	virtio_gpu)       echo "virtio-gpu.ko" ;;
	virtio_media)     echo "virtio-media.ko" ;;
	droidvm_compass)  echo "droidvm-compass.ko" ;;
	droidvm_vibrator) echo "droidvm-vibrator.ko" ;;
	dynpool_test)     echo "dynpool_test.ko" ;;
	*)                die "unknown module directory: $1" ;;
	esac
}

run_kbuild_checks() {
	echo "== Out-of-tree Kbuild check (KDIR=$KDIR) =="

	if [ ! -d "$KDIR" ] || [ ! -f "$KDIR/Makefile" ]; then
		die "valid kernel build tree not found at KDIR=$KDIR (install linux-headers or pass --kdir /path/to/linux-build, or run --static-only)"
	fi

	local cfg_file=""
	if [ -n "$CHECK_CONFIG" ]; then
		cfg_file="$CHECK_CONFIG"
	elif [ -f "$KDIR/.config" ]; then
		cfg_file="$KDIR/.config"
	elif [ -f "$KDIR/include/config/auto.conf" ]; then
		cfg_file="$KDIR/include/config/auto.conf"
	fi
	if [ -n "$cfg_file" ]; then
		check_kernel_config "$cfg_file"
	fi

	if [ -n "$BUILD_ROOT" ]; then
		mkdir -p "$BUILD_ROOT"
		STAGE=$(mktemp -d "$BUILD_ROOT/ga-check.XXXXXX")
	else
		STAGE=$(mktemp -d "/tmp/agy-ga-check.XXXXXX")
	fi
	if [ "$KEEP_BUILD" -ne 0 ]; then
		echo "  INFO - keeping build staging dir: $STAGE"
	fi

	# Stage clean sources into /tmp so the git worktree is never dirtied.
	(cd "$REPO_ROOT" && tar -c --exclude=.git --exclude='*.o' --exclude='*.ko' \
		--exclude='*.mod*' --exclude='.*.cmd' --exclude=Module.symvers \
		--exclude=modules.order .) | tar -x -C "$STAGE"

	local make_args=("KDIR=$KDIR")
	[ -n "$ARCH_ARG" ] && make_args+=("ARCH=$ARCH_ARG")
	[ -n "$CROSS_ARG" ] && make_args+=("CROSS_COMPILE=$CROSS_ARG")

	IFS=',' read -r -a modules <<< "$MODULES_CSV"

	local mod ko built_ko
	for mod in "${modules[@]}"; do
		[ -d "$STAGE/$mod" ] || die "module directory not found: $mod"
		ko=$(module_ko_name "$mod")
		echo "  --> building $mod ($ko)"
		if make -C "$STAGE/$mod" "${make_args[@]}"; then
			built_ko="$STAGE/$mod/$ko"
			if [ -f "$built_ko" ]; then
				ok "built $mod/$ko"
				if command -v modinfo >/dev/null 2>&1; then
					echo "      vermagic : $(modinfo -F vermagic "$built_ko" 2>/dev/null || echo '?')"
					echo "      depends  : $(modinfo -F depends "$built_ko" 2>/dev/null || echo '(none)')"
					echo "      import_ns: $(modinfo -F import_ns "$built_ko" 2>/dev/null | tr '\n' ' ' || echo '(none)')"
				fi
				if [ "$mod" = "virtio_gpu" ] && command -v nm >/dev/null 2>&1; then
					local syms
					syms=$(nm -u "$built_ko" 2>/dev/null || true)
					if grep -qE '\b(gunyah_pool_grow|gunyah_guest_mem_accept)\b' <<< "$syms"; then
						ok "virtio-gpu.ko resolves gunyah_guest symbol references"
					else
						fail "virtio-gpu.ko missing expected gunyah_guest symbol reference"
					fi
				fi
			else
				fail "build succeeded for $mod but $ko was not produced"
			fi
		else
			fail "make failed for $mod"
		fi
	done
}

run_static_checks

if [ "$STATIC_ONLY" -eq 1 ]; then
	if [ -n "$CHECK_CONFIG" ]; then
		check_kernel_config "$CHECK_CONFIG"
	fi
else
	run_kbuild_checks
fi

echo
echo "Summary: $PASS passed, $WARN warnings, $FAIL failed"
[ "$FAIL" -eq 0 ]
