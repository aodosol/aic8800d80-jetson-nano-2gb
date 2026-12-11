#!/bin/bash
set -euo pipefail

setup_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
mode=${1:---install}
radxa_source=${2:-/home/freddy/driver/aic8800}
kernel=$(uname -r)
headers=${KDIR:-/lib/modules/$kernel/build}
jobs=${JOBS:-1}

if [[ $# -gt 2 || ( $mode != --install && $mode != --build-only ) ]]; then
    echo "Usage: bash install_setup.sh [--install|--build-only] [Radxa source directory]" >&2
    exit 2
fi
if [[ $(uname -m) != aarch64 || $kernel != 4.9.*-tegra* ]]; then
    echo "This installer requires a Jetson with an ARM64 Linux 4.9 Tegra kernel." >&2
    exit 1
fi
if [[ ! $jobs =~ ^[1-9][0-9]*$ || ! -s $headers/Module.symvers ||
      ! -r $headers/include/config/kernel.release ]]; then
    echo "Set JOBS to a positive integer and use prepared kernel headers for $kernel." >&2
    exit 1
fi
if [[ $(cat "$headers/include/config/kernel.release") != "$kernel" ]]; then
    echo "The header release differs from the running kernel $kernel." >&2
    exit 1
fi

usb_source=$radxa_source/src/USB/driver_fw
firmware_source=$usb_source/fw/aic8800D80
if [[ ! -f $usb_source/drivers/aic8800/Makefile ||
      ! -s $firmware_source/fw_patch_8800d80_u02_ext0.bin ]]; then
    echo "Missing Radxa USB driver source or D80 Bluetooth firmware in $radxa_source." >&2
    exit 1
fi

build_dir=$(mktemp -d)
trap 'rm -rf -- "$build_dir"' EXIT
cp -r -- "$usb_source/drivers/aic8800" "$build_dir/"
driver_dir=$build_dir/aic8800
make -C "$driver_dir" -j"$jobs" KDIR="$headers" KVER="$kernel" ARCH=arm64 CROSS_COMPILE= modules

modules=(aic_load_fw aic8800_fdrv)
for module in "${modules[@]}"; do
    vermagic=$(modinfo -F vermagic "$driver_dir/$module/$module.ko")
    if [[ ${vermagic%% *} != "$kernel" ]]; then
        echo "Unexpected vermagic for $module: $vermagic" >&2
        exit 1
    fi
done
echo "Both AIC modules built successfully for $kernel."
[[ $mode != --build-only ]] || exit 0

as_root=()
if [[ $EUID -ne 0 ]]; then
    as_root=(sudo)
    sudo -v
fi

module_dir=/lib/modules/$kernel/updates/aic-d80-bt
firmware_dir=/lib/firmware/aic8800D80-bt
"${as_root[@]}" install -d -m 0755 "$module_dir" "$firmware_dir"
for module in "${modules[@]}"; do
    "${as_root[@]}" install -m 0644 "$driver_dir/$module/$module.ko" "$module_dir/"
done
"${as_root[@]}" install -m 0644 "$firmware_source/"* "$firmware_dir/"
"${as_root[@]}" install -m 0644 "$setup_dir/tools/aic.rules" /etc/udev/rules.d/aic.rules
printf 'options aic_load_fw aic_fw_path=%s\n' "$firmware_dir" |
    "${as_root[@]}" tee /etc/modprobe.d/90-aic-d80-bt.conf >/dev/null
"${as_root[@]}" depmod -a "$kernel"

for module in "${modules[@]}"; do
    selected=$(modinfo -k "$kernel" -F filename "$module")
    if [[ $selected != "$module_dir/$module.ko" ]]; then
        echo "Unexpected module selection: $selected" >&2
        exit 1
    fi
done
printf '%s\n' "${modules[@]}" |
    "${as_root[@]}" tee /etc/modules-load.d/aic8800d80.conf >/dev/null
"${as_root[@]}" udevadm control --reload-rules
echo "Boot configuration installed. Reboot to use it."
