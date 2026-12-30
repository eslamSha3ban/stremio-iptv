# IPTV addon for Stremio

A small, self-hosted Stremio addon that turns an **Xtream Codes** IPTV panel into Stremio catalogs:
live channels (type `tv`), movies and series.

Written in Go, no dependencies, one binary.

## Why

Most IPTV addons pull the provider's entire library at startup and refresh it on a timer. That gets accounts
temporarily banned. This one is built the other way round:

- every upstream call goes through a single serialised gate with a 1.2 s minimum gap;
- only the category you actually open is fetched, never the whole library;
- results are cached on disk (categories 24 h, channel/movie lists 12 h);
- the first error, 429 or block message stops all upstream traffic for 30 minutes.

## Run

Download the zip from Releases, unzip, then right-click `Start IPTV Addon.command` → Open.
The setup page opens at <http://127.0.0.1:7099> where you enter the panel address, username and password.
Config and cache live in `~/Library/Application Support/StremioIPTV/`.

Install in Stremio with `http://127.0.0.1:7099/manifest.json`.

## Build

```
GOOS=darwin GOARCH=amd64 go build -o iptv-addon-amd64 main.go
GOOS=darwin GOARCH=arm64 go build -o iptv-addon-arm64 main.go
```
