# Builds the relay as a native (AOT) binary on a minimal image. The relay depends on nothing of this
# repository, so the build context is this directory:
#
#   docker build -t apple-relay examples/apple_relay
#   gcloud run deploy apple-relay --source examples/apple_relay ...   (see README.md)

# The Dart SDK that the relay was tested with (3.12.2), pinned by digest.
FROM dart:3.12.2@sha256:5ac89dbcae4327278b257920e2786df0f22c87adc630017266b67cfcceef8348 AS build

WORKDIR /src
COPY pubspec.yaml pubspec.lock ./
# The versions of pubspec.lock, not newer ones.
RUN dart pub get --enforce-lockfile
COPY bin/ bin/
COPY lib/ lib/
RUN dart compile exe bin/server.dart -o /src/server

# /runtime holds what an AOT binary needs on an empty image: the C library, the DNS resolver and the
# CA certificates for TLS to appleid.apple.com (Apple's keys).
FROM scratch
COPY --from=build /runtime/ /
COPY --from=build /src/server /app/server

# No secret: the relay holds no key. Configure it with APPLE_SERVICES_ID (and APPLE_RELAY_PATH).
ENTRYPOINT ["/app/server"]
