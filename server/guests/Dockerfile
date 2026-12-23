# The guest link service: the web page and the small Rust server behind it.

FROM node:22-alpine AS web
WORKDIR /web
COPY web/package.json web/package-lock.json ./
RUN npm ci --no-audit --no-fund
COPY web/ ./
RUN npm run build

FROM rust:1-alpine AS server
RUN apk add --no-cache musl-dev
WORKDIR /src
COPY Cargo.toml Cargo.lock ./
# First only the libraries, on their own: Docker keeps this slow step, so a
# later update that changes just our code is quick.
RUN mkdir src && echo 'fn main() {}' > src/main.rs && touch src/lib.rs \
    && cargo build --release --locked && rm -rf src
COPY src ./src
RUN touch src/main.rs src/lib.rs && cargo build --release --locked

FROM scratch
COPY --from=server /src/target/release/wren-guests /wren-guests
COPY --from=web /web/dist /web
EXPOSE 8020
ENTRYPOINT ["/wren-guests"]
