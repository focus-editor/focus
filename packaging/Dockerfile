# syntax=docker/dockerfile:1
ARG BASE=ubuntu:22.04
FROM ${BASE} AS build

ARG FORMAT=deb
ARG TARGETARCH

RUN set -eu; \
    if [ "$TARGETARCH" != amd64 ]; then \
      echo 'Focus Linux packages currently require --platform linux/amd64.' >&2; exit 1; \
    fi; \
    case "$FORMAT" in \
      deb) \
        apt-get update; \
        apt-get install -y --no-install-recommends \
          build-essential binutils ca-certificates cmake dpkg-dev git ninja-build pkg-config wget \
          libegl-dev libdecor-0-dev libwayland-dev libxkbcommon-dev \
          libx11-dev libxcb1-dev libxext-dev libxcursor-dev libxfixes-dev \
          libxi-dev libxrandr-dev libxrender-dev libxss-dev libxtst-dev; \
        rm -rf /var/lib/apt/lists/* ;; \
      rpm) \
        dnf install -y \
          binutils ca-certificates cmake gcc gcc-c++ git glibc-devel make ninja-build \
          pkgconf-pkg-config redhat-rpm-config rpm-build wget \
          libglvnd-devel libdecor-devel wayland-devel libxkbcommon-devel \
          libX11-devel libxcb-devel libXext-devel libXcursor-devel libXfixes-devel \
          libXi-devel libXrandr-devel libXrender-devel libXScrnSaver-devel libXtst-devel; \
        dnf clean all ;; \
      *) echo "Unknown package format: $FORMAT" >&2; exit 1 ;; \
    esac

WORKDIR /src

RUN set -eu; \
    git clone --depth 1 --branch release-3.4.22 \
      https://github.com/libsdl-org/SDL.git /tmp/SDL; \
    test "$(git -C /tmp/SDL rev-parse HEAD)" = 4efb4a0d95e8187a77f2574d197e6843e483c5bf; \
    cmake -S /tmp/SDL -B /tmp/sdl-build -G Ninja \
      -DCMAKE_BUILD_TYPE=Release -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
      -DSDL_STATIC=ON -DSDL_SHARED=OFF -DSDL_DEPS_SHARED=ON \
      -DSDL_GPU=ON -DSDL_VULKAN=ON -DSDL_X11=ON -DSDL_WAYLAND=ON \
      -DSDL_TESTS=OFF -DSDL_TEST_LIBRARY=OFF -DSDL_EXAMPLES=OFF; \
    cfg=/tmp/sdl-build/include-config-release/build_config/SDL_build_config.h; \
    for feature in SDL_GPU_VULKAN SDL_VIDEO_DRIVER_X11 SDL_VIDEO_DRIVER_WAYLAND; do \
      grep -Eq "^#define[[:space:]]+$feature[[:space:]]+1$" "$cfg"; \
    done; \
    cmake --build /tmp/sdl-build --target SDL3-static --parallel; \
    install -Dm644 /tmp/sdl-build/libSDL3.a modules/SDL3/bin/linux_x64/libSDL3.a

COPY . .

ARG JAI_BIN=/opt/jai/bin/jai-linux
ARG DEB_VERSION
ARG RPM_VERSION
ARG RPM_LICENSE

RUN --mount=type=bind,from=jai,target=/opt/jai \
    set -eu; \
    FOCUS_DXC_DIR=$(mktemp -d); \
    trap 'rm -rf -- "$FOCUS_DXC_DIR"' 0; \
    install -Dm755 packaging/docker-dxc.sh "$FOCUS_DXC_DIR/bin/dxc"; \
    export FOCUS_DXC_DIR PATH="$FOCUS_DXC_DIR/bin:$PATH"; \
    "$JAI_BIN" first.jai - release "package=$FORMAT"; \
    set -- build_release/*."$FORMAT"; \
    if [ "$#" -ne 1 ] || [ ! -f "$1" ]; then \
      echo "Expected exactly one .$FORMAT in build_release/" >&2; exit 1; \
    fi; \
    install -Dm644 "$1" "/out/${1##*/}"

FROM scratch AS artifacts
COPY --from=build /out/ /
