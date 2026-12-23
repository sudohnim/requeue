FROM rust:1.99-slim-bookworm AS build
WORKDIR /src
COPY Cargo.toml Cargo.lock ./
COPY src src
RUN cargo build --release --locked && mkdir -p /out/data

# No shell and no package manager.
FROM cgr.dev/chainguard/glibc-dynamic@sha256:1b4cf2ab0f4b5757fa656026cc2aec75a823fd535f22aca7dc55249ffc3ed4d2
COPY --from=build /src/target/release/requeue-relay /usr/local/bin/requeue-relay
COPY --from=build --chown=65532:65532 /out/data /data
ENV RELAY_HOST=0.0.0.0 RELAY_DATA=/data
CMD ["requeue-relay"]
