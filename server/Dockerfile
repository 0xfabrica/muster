# Muster Server (ADR 0078). Built from the root of the repository:
#   docker build -t muster-server -f server/Dockerfile .
FROM swift:6.4-noble@sha256:bebbd782deedca01bba833c13bc9c59fdedfe021d6ef297d257e2ea316998a64 AS build
WORKDIR /src
COPY Package.swift ./
COPY Sources Sources
COPY Tests Tests
RUN swift build -c release --product muster-server --static-swift-stdlib \
 && install -D -m 0755 "$(swift build -c release --show-bin-path --static-swift-stdlib)/muster-server" /out/usr/bin/muster-server \
 && strip /out/usr/bin/muster-server
# Only what the program needs to run: no shell, no package manager, nothing to start another program with.
RUN set -e; \
    ldd /out/usr/bin/muster-server | awk '{ for (i = 1; i <= NF; i++) if ($i ~ /^\//) print $i }' | sort -u | while read -r lib; do \
      install -D "$(readlink -f "$lib")" "/out$lib"; done; \
    install -D -m 0644 /etc/ssl/certs/ca-certificates.crt /out/etc/ssl/certs/ca-certificates.crt; \
    mkdir -p /out/usr/share /out/etc/muster /out/run/secrets /out/run/muster-server /out/run/workspace /out/var/lib/muster /out/tmp; \
    cp -r /usr/share/zoneinfo /out/usr/share/zoneinfo; \
    printf 'muster:x:10010:10010:Muster:/var/lib/muster:/nonexistent\n' > /out/etc/passwd; \
    printf 'muster:x:10010:\n' > /out/etc/group; \
    printf 'hosts: files dns\n' > /out/etc/nsswitch.conf; \
    chown 10010:10010 /out/run/muster-server /out/var/lib/muster; chmod 0700 /out/run/muster-server /out/var/lib/muster; chmod 1777 /out/tmp

FROM scratch
COPY --from=build /out/ /
USER 10010:10010
WORKDIR /var/lib/muster
ENV HOME=/var/lib/muster
# It listens on no port. Its owner's commands come through /run/muster-server/control.sock.
HEALTHCHECK --interval=30s --timeout=10s --start-period=20s CMD ["/usr/bin/muster-server", "health"]
ENTRYPOINT ["/usr/bin/muster-server"]
CMD ["run"]
