# Build from the folder `core`: docker build -f server/Dockerfile -t noter-sync-server .
FROM rust:1.99-slim-trixie AS build
WORKDIR /src
COPY . .
RUN cargo build --release --locked -p noter-sync-server && mkdir /data

FROM gcr.io/distroless/cc-debian13:nonroot
COPY --from=build /src/target/release/noter-sync-server /usr/local/bin/
COPY --from=build --chown=nonroot:nonroot /data /data
ENV NOTER_SYNC_DATA=/data NOTER_SYNC_LISTEN=0.0.0.0:8480
VOLUME /data
EXPOSE 8480
ENTRYPOINT ["noter-sync-server"]
