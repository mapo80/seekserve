# The Android library built on a machine that has nothing but Docker.
#
#   docker build --platform linux/amd64 -f docker/android.Dockerfile --output build/docker .
#
# leaves build/docker/<abi>/libseekserve.so, the same bytes
# scripts/build-android.sh gives elsewhere. --platform is for the machines that
# are not x86_64: Google's NDK for Linux is.
#
# Without Docker, on any x86_64 Linux with the packages below:
#   ./scripts/build-android.sh
FROM ubuntu:24.04 AS build
RUN apt-get update && apt-get install -y --no-install-recommends \
        build-essential ca-certificates cmake curl git ninja-build perl \
        pkg-config tar unzip zip \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /seekserve
ENV SEEKSERVE_TOOLCHAIN_DIR=/toolchain

# The tools first: they change less often than the sources.
COPY vcpkg.json ./
COPY scripts/android-toolchain.sh scripts/
COPY scripts/curl scripts/curl
RUN ./scripts/android-toolchain.sh

COPY . .
ARG ABIS=arm64-v8a
# The dependencies already compiled are kept between a try and the next.
RUN --mount=type=cache,target=/root/.cache/vcpkg \
    SEEKSERVE_ANDROID_ABIS="$ABIS" ./scripts/build-android.sh \
    && for abi in $ABIS; do \
           mkdir -p "/out/$abi" && cp "build/android-$abi/stripped/libseekserve.so" "/out/$abi/"; \
       done

FROM scratch
COPY --from=build /out /
