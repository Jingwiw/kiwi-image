ARG BASE_IMAGE=ghcr.io/openruyi-project/creek:latest
FROM ${BASE_IMAGE} AS builder
RUN dnf update -y
RUN dnf install -y kiwi  kiwi-systemdeps-image-validation kiwi-systemdeps-filesystems kiwi-systemdeps-disk-images kiwi-systemdeps-iso-media glibc-gconv-modules-extra
RUN dnf install -y kiwi btrfs-progs xz git rpm-build systemd-container systemd-boot python-pefile xfsprogs

# 使用 kpartx 作为分区映射器（容器内无 lvm/dm 设备，需要用 kpartx 解析分区表）
RUN dnf install -y kpartx \
    && mkdir -p /etc \
    && printf 'mapper:\n  - part_mapper: kpartx\n' > /etc/kiwi.yml

WORKDIR /workspace
ENTRYPOINT ["kiwi-ng"]

# Only copy the file-format tools and their private x86-64 runtime.
FROM --platform=$BUILDPLATFORM ghcr.io/openruyi-project/creek-x86_64:latest AS host-tools
RUN dnf install -y --setopt=install_weak_deps=False squashfs-tools qemu-tools
RUN set -eu; \
    dir=/opt/kiwi-native; \
    loader=/lib64/ld-linux-x86-64.so.2; \
    mkdir -p "$dir/lib"; \
    # glibc loads libgcc_s on demand for thread cancellation.
    cp -L "$loader" /lib64/libgcc_s.so.1 "$dir/lib/"; \
    for tool in /usr/bin/mksquashfs /usr/bin/qemu-img; do \
        cp -L "$tool" "$dir/"; \
        "$loader" --list "$tool" | sed -n 's/.*=> \(\/[^ ]*\) .*/\1/p' | \
        while read -r lib; do cp -L "$lib" "$dir/lib/"; done; \
    done

FROM builder AS native-tools
COPY --from=host-tools /opt/kiwi-native /opt/kiwi-native
COPY --chmod=755 <<'EOF' /opt/kiwi-native/run
#!/bin/bash -e
tool=${0##*/}
label=$tool
if [[ $tool == qemu-img ]]; then
    # Match KIWI's two QCOW2 passes. Leave other operations to the target.
    if [[ $# == 7 && "$1 $2 $3 $5 $6" == "convert -f raw -O qcow2" ]]; then
        label="qemu-img convert"
    elif [[ $# == 8 && "$1 $2 $3 $4 $6 $7" == "convert -c -f qcow2 -O qcow2" ]]; then
        label="qemu-img convert -c"
    else
        exec /usr/bin/qemu-img "$@"
    fi
fi
dir=/opt/kiwi-native
"$dir/lib/ld-linux-x86-64.so.2" --inhibit-cache --library-path "$dir/lib" "$dir/$tool" "$@"
if [[ -n $KIWI_NATIVE_LOG ]]; then
    printf 'Native %s: %ss\n' "$label" "$SECONDS" >> "$KIWI_NATIVE_LOG"
fi
EOF
ENV PATH="/opt/kiwi-native/bin:$PATH"
RUN mkdir /opt/kiwi-native/bin && cd /opt/kiwi-native/bin && ln -s ../run mksquashfs && ln -s ../run qemu-img
# Read both formats back with the target tools.
RUN --mount=type=tmpfs,target=/probe <<'EOF'
set -eu
cd /probe
mkdir root
echo kiwi > root/test
mksquashfs root probe.sqfs -noappend -b 1M -comp xz -processors 1
test "$(unsquashfs -processors 1 -cat probe.sqfs test)" = kiwi
cp probe.sqfs disk.raw
truncate -s 4M disk.raw
qemu-img convert -f raw disk.raw -O qcow2 tmp.qcow2
qemu-img convert -c -f qcow2 tmp.qcow2 -O qcow2 final.qcow2
/usr/bin/qemu-img check -f qcow2 final.qcow2
/usr/bin/qemu-img compare -f raw -F qcow2 disk.raw final.qcow2
EOF

# Plain docker builds keep the target architecture's tools.
FROM builder AS default
