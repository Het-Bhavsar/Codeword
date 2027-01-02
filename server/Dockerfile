# Built from the top folder: docker build -f server/Dockerfile -t codeword-server .
FROM rust:1-slim AS build
RUN apt-get update && apt-get install -y --no-install-recommends gcc g++ cmake make
WORKDIR /src
COPY . .
RUN cargo build --release --locked -p codeword-server

FROM debian:stable-slim
RUN useradd --system --uid 10001 codeword && mkdir /data && chown codeword /data
COPY --from=build /src/target/release/codeword-server /usr/local/bin/
USER codeword
VOLUME /data
ENTRYPOINT ["codeword-server", "--data", "/data"]
