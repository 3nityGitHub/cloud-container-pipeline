# ---- Stage 1: build ----
FROM gradle:8-jdk17 AS build
WORKDIR /app
COPY . .
RUN gradle build --no-daemon

# ---- Stage 2: run ----
FROM eclipse-temurin:17-jre
RUN apt-get update && apt-get upgrade -y && rm -rf /var/lib/apt/lists/*
RUN rm -f /usr/bin/pebble
WORKDIR /app
RUN useradd -r appuser
COPY --from=build /app/build/libs/*.jar app.jar
USER appuser
EXPOSE 8080
CMD ["java", "-jar", "app.jar"]
