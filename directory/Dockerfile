# Built from the top folder: docker build -f directory/Dockerfile .
FROM rust:1-slim AS build
WORKDIR /src
COPY . .
RUN cargo build --release --locked -p codeword-directory

FROM debian:stable-slim
COPY --from=build /src/target/release/codeword-directory /usr/local/bin/
# A mounted disk belongs to root. Hand it over, then run without any rights.
CMD ["sh", "-c", "[ -z \"$DATA_FILE\" ] || chown -R nobody \"$(dirname \"$DATA_FILE\")\"; exec setpriv --reuid=65534 --regid=65534 --clear-groups --no-new-privs codeword-directory"]
