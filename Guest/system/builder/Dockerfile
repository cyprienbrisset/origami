# Environnement de construction du système invité (Buildroot). Utilisé par scripts/build-guest.sh,
# sur le moteur Origami lui-même ou sur n'importe quel Docker Linux (CI).
FROM debian:13-slim
RUN apt-get update && apt-get install -y --no-install-recommends \
        bc bison build-essential ca-certificates cpio curl file flex git libelf-dev libssl-dev \
        perl python3 python3-aiohttp python3-setuptools rsync unzip wget xz-utils which gzip bzip2 patch \
    && rm -rf /var/lib/apt/lists/*
# python3-aiohttp et python3-setuptools (distutils) : rapport de vulnérabilités (make pkg-stats).
# Buildroot refuse de tourner en root.
RUN useradd -m -u 1000 builder && mkdir -p /build && chown builder /build
USER builder
WORKDIR /build
