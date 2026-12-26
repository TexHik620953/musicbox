FROM golang:1.27 AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY cmd ./cmd
RUN CGO_ENABLED=0 go build -o /server ./cmd/musicbox-server
FROM scratch
COPY --from=build /server /server
WORKDIR /archive
ENTRYPOINT ["/server","--config","/config.yaml"]
