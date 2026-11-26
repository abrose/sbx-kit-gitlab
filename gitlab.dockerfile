# syntax=docker/dockerfile:1
FROM debian:trixie-slim AS build
# glab from its gitlab.com release. GLAB_SHA256 is the line of glab_1.118.0_linux_arm64.tar.gz in the release's
# checksums.txt: https://gitlab.com/gitlab-org/cli/-/releases/v1.118.0/downloads/checksums.txt
# BuildKit checks the download against it (ADD --checksum), and sha256sum checks it again in the build stage.
ARG GLAB_VERSION=1.118.0
ARG GLAB_SHA256=0f6171766dd7f8246b7ce85bab18bd99d57ce2538e0ec9121c48fe004308eac4
ARG TARGETARCH
RUN test "$TARGETARCH" = arm64 || { \
  echo "gitlab.dockerfile has the checksum of the arm64 build of glab only, not of $TARGETARCH" >&2; exit 1; }
ADD --checksum=sha256:${GLAB_SHA256} \
  https://gitlab.com/gitlab-org/cli/-/releases/v${GLAB_VERSION}/downloads/glab_${GLAB_VERSION}_linux_arm64.tar.gz \
  /tmp/glab.tar.gz
# The folders land over /usr of the sandbox: install -D makes them with a fixed mode, not the umask of a checkout.
RUN echo "${GLAB_SHA256}  /tmp/glab.tar.gz" | sha256sum -c - \
  && tar -xzf /tmp/glab.tar.gz -C /tmp bin/glab \
  && install -D -m 0755 /tmp/bin/glab /out/usr/local/bin/glab

FROM scratch
COPY --from=build /out /
