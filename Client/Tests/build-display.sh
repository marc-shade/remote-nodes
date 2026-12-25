#!/bin/bash
# A pinned, test-only library. The production VNC client does not link this.
set -euo pipefail
src="$PWD/Client/Tests/DisplayServer.c"
work="${1:?Use the private test build directory}"
[[ "$work" = "$HOME/"* && "$work" != "$PWD"* && -f "$src" ]] || exit 64
cd "$work"
archive=libvnc-0.9.15.tar.gz
if [[ ! -e "$archive" ]]; then
    /usr/bin/curl --fail --location --silent --show-error --proto '=https' --proto-redir '=https' \
        https://github.com/LibVNC/libvncserver/archive/refs/tags/LibVNCServer-0.9.15.tar.gz \
        --output "$archive"
fi
echo "62352c7795e231dfce044beb96156065a05a05c974e5de9e023d688d8ff675d7  $archive" | /usr/bin/shasum -a 256 -c -
folder=$(/usr/bin/mktemp -d "$work/vnc-check.XXXXXXXX")
cd "$folder"
/bin/mkdir test-vnc-source
/usr/bin/tar -xzf "$work/$archive" -C test-vnc-source --strip-components 1
cmake -G Ninja -S test-vnc-source -B test-vnc-lib \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
    -DBUILD_SHARED_LIBS=OFF \
    -DLIBVNCSERVER_INSTALL=OFF \
    -DWITH_ZLIB=ON \
    -DWITH_LZO=OFF \
    -DWITH_PNG=OFF \
    -DWITH_JPEG=OFF \
    -DWITH_SDL=OFF \
    -DWITH_GTK=OFF \
    -DWITH_LIBSSHTUNNEL=OFF \
    -DWITH_THREADS=OFF \
    -DWITH_GNUTLS=OFF \
    -DWITH_OPENSSL=OFF \
    -DWITH_SYSTEMD=OFF \
    -DWITH_GCRYPT=OFF \
    -DWITH_FFMPEG=OFF \
    -DWITH_TIGHTVNC_FILETRANSFER=OFF \
    -DWITH_IPv6=OFF \
    -DWITH_WEBSOCKETS=OFF \
    -DWITH_SASL=OFF \
    -DWITH_XCB=OFF \
    -DWITH_EXAMPLES=OFF \
    -DWITH_TESTS=OFF \
    -DWITH_QT=OFF
cmake --build test-vnc-lib --target vncserver --parallel 6
/usr/bin/xcrun clang -Wall -Wextra -Werror -O2 -Itest-vnc-lib/include -Itest-vnc-source/include \
    "$src" test-vnc-lib/libvncserver.a -lz -o "$work/DisplayServer"
echo "Built loopback display endpoint"
