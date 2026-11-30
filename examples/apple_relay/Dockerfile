# Builds the relay as a native (AOT) binary on a minimal image. The relay takes its RS256 check from
# secure_flow of this repository (a path dependency), so the build context is the repository root;
# Dockerfile.dockerignore keeps everything but the two packages out of it:
#
#   docker build -f examples/apple_relay/Dockerfile -t apple-relay .      (see README.md)

# The Dart SDK that the relay was tested with (3.12.2), pinned by digest.
FROM dart:3.12.2@sha256:5ac89dbcae4327278b257920e2786df0f22c87adc630017266b67cfcceef8348 AS build

# The same layout as the repository: pubspec.yaml names secure_flow as ../../secure_flow/secure_flow.
WORKDIR /src/examples/apple_relay
COPY secure_flow/secure_flow/pubspec.yaml /src/secure_flow/secure_flow/
COPY secure_flow/secure_flow/lib/ /src/secure_flow/secure_flow/lib/
COPY examples/apple_relay/pubspec.yaml examples/apple_relay/pubspec.lock ./
# The versions of pubspec.lock, not newer ones.
RUN dart pub get --enforce-lockfile
COPY examples/apple_relay/bin/ bin/
COPY examples/apple_relay/lib/ lib/
RUN dart compile exe bin/server.dart -o /src/server

# /runtime holds what an AOT binary needs on an empty image: the C library, the DNS resolver and the
# CA certificates for TLS to appleid.apple.com (Apple's keys).
FROM scratch
COPY --from=build /runtime/ /
COPY --from=build /src/server /app/server

# No secret: the relay holds no key. Configure it with APPLE_SERVICES_ID (and APPLE_RELAY_PATH).
ENTRYPOINT ["/app/server"]
