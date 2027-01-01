# Built from the top folder: docker build -f directory/Dockerfile .
FROM rust:1-slim AS build
WORKDIR /src
COPY . .
RUN cargo build --release --locked -p codeword-directory

FROM debian:stable-slim
COPY --from=build /src/target/release/codeword-directory /usr/local/bin/
CMD ["codeword-directory"]
