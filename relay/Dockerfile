# Built from the top folder: docker build -f relay/Dockerfile .
FROM rust:1-slim AS build
WORKDIR /src
COPY . .
RUN cargo build --release --locked -p mesh-relay

FROM debian:stable-slim
COPY --from=build /src/target/release/mesh-relay /usr/local/bin/
USER nobody
CMD ["mesh-relay"]
