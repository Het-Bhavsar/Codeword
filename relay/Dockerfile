# Built from the top folder: docker build -f relay/Dockerfile .
FROM rust:1-slim AS build
WORKDIR /src
COPY . .
RUN cargo build --release --locked -p mesh-relay

FROM debian:stable-slim
COPY --from=build /src/target/release/mesh-relay /usr/local/bin/
# A mounted disk belongs to root. Hand it over, then run without any rights.
CMD ["sh", "-c", "[ -z \"$DATA_DIR\" ] || chown -R nobody \"$DATA_DIR\"; exec setpriv --reuid=65534 --regid=65534 --clear-groups --no-new-privs mesh-relay"]
