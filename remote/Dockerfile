# One image, two containers for each remote workspace (ADR 0076). The gateway has the SSH server and no
# files. The worker has the files and no network. Neither runs as root.
FROM alpine:3.23.8@sha256:469c9ea410b9215eaee7976ba6c0639039b444be8e5d638f7abbada189971eb2
RUN apk add --no-cache openssh-server python3 git
RUN addgroup -g 10000 muster \
 && adduser -D -H -h / -u 10001 -G muster -s /bin/sh muster \
 && adduser -D -H -h / -u 10002 -G muster -s /sbin/nologin worker \
 && mkdir -p /workspace /run/muster /opt/muster /etc/muster
COPY workspace.py sshd_config /opt/muster/
RUN chmod 0444 /opt/muster/*
