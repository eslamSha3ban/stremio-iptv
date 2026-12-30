# IPTV addon for Stremio

A small, self-hosted Stremio addon that turns an **Xtream Codes** IPTV panel into Stremio catalogs:
live channels (type `tv`), movies and series. Written in Go, no dependencies, one binary.

## Why

Most IPTV addons pull the provider's entire library at startup and refresh it on a timer. That gets accounts
temporarily banned. This one is the other way round:

- every upstream call goes through a single serialised gate with a 1.2 s minimum gap;
- only the category you actually open is fetched, never the whole library;
- results are cached on disk (categories 24 h, channel/movie lists 12 h);
- the first error, 429 or block message stops all upstream traffic for 30 minutes.

## Install (macOS)

Download `Stremio-IPTV-Mac.zip` from Releases, unzip, then right-click `Install IPTV Addon.command` → Open.
That installs a launchd LaunchAgent (no sudo): starts at login, no Terminal window, restarts if it dies.

- Setup page: <http://127.0.0.1:7099>
- Data: `~/Library/Application Support/StremioIPTV/`
- Log: `~/Library/Application Support/StremioIPTV/addon.log`
- Uninstall: `Uninstall IPTV Addon.command`

Install in Stremio with `http://127.0.0.1:7099/manifest.json`.

## Images

Posters and logos are fetched from the panel once, written to disk and served from the addon's own origin
(`/img/<base64 of the source URL>`, and under `/t/<key>/img/…` when LAN mode is on). Catalogs only ever carry
the proxy URL, so a slow image can never hold up a catalog response. The image cache is capped at 300 MB with
oldest-first eviction; the setup page shows the current size and has a clear button. If an image cannot be
fetched, the request redirects to the panel URL instead of returning a broken tile.

## Build

```
GOOS=darwin GOARCH=amd64 go build -o iptv-addon-amd64 main.go
GOOS=darwin GOARCH=arm64 go build -o iptv-addon-arm64 main.go
```
