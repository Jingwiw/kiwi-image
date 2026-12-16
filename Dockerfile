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

# Keep the x86-64 loader and its libraries private to mksquashfs.
FROM --platform=$BUILDPLATFORM ghcr.io/openruyi-project/creek-x86_64:latest AS squashfs-tools
RUN dnf install -y squashfs-tools
RUN set -eu; \
    mkdir -p /opt/squashfs/lib; \
    loader=/lib64/ld-linux-x86-64.so.2; \
    cp -L /usr/bin/mksquashfs /opt/squashfs/; \
    # glibc loads libgcc_s on demand for thread cancellation.
    cp -L "$loader" /lib64/libgcc_s.so.1 /opt/squashfs/lib/; \
    "$loader" --list /usr/bin/mksquashfs | sed -n 's/.*=> \(\/[^ ]*\) .*/\1/p' | \
    while read -r lib; do cp -L "$lib" /opt/squashfs/lib/; done

FROM builder AS native-squashfs
COPY --from=squashfs-tools /opt/squashfs /opt/squashfs
COPY --chmod=755 <<'EOF' /opt/squashfs/bin/mksquashfs
#!/bin/bash -e
lib=/opt/squashfs/lib
"$lib/ld-linux-x86-64.so.2" --inhibit-cache --library-path "$lib" /opt/squashfs/mksquashfs "$@"
if [[ -n $KIWI_SQUASHFS_LOG ]]; then
    printf 'Native mksquashfs: %ss\n' "$SECONDS" >> "$KIWI_SQUASHFS_LOG"
fi
EOF
ENV PATH="/opt/squashfs/bin:$PATH"
RUN mkdir /tmp/probe && echo kiwi > /tmp/probe/test \
    && mksquashfs /tmp/probe /tmp/probe.sqfs -noappend -b 1M -comp xz -processors 1 \
    && test "$(unsquashfs -processors 1 -cat /tmp/probe.sqfs test)" = kiwi \
    && rm /tmp/probe/test /tmp/probe.sqfs && rmdir /tmp/probe

# Plain docker builds keep the target architecture's tools.
FROM builder AS default
