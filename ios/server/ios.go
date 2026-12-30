//go:build ios || apphost

// Runs the IPTV addon inside the iPhone app and serves the web UI next to it.
// The build copies ../../main.go beside this file.
package main

import "C"

import (
	"embed"
	"io/fs"
	"net"
	"net/http"
	"os"
	"strings"
	"sync"
	"time"
)

//go:embed all:web
var webFS embed.FS

var (
	lnMu     sync.Mutex
	listener net.Listener
)

// gate only lets the app's own web view in: other apps on the phone can reach
// 127.0.0.1 too, and several addon responses carry the IPTV password.
func gateApp(token string, next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		c, err := r.Cookie("madar")
		if err != nil || c.Value != token {
			http.Error(w, "forbidden", http.StatusForbidden)
			return
		}
		if r.URL.Path == "/playlist.m3u" || r.URL.Path == "/lan" || r.URL.Path == "/restart" {
			http.NotFound(w, r)
			return
		}
		next.ServeHTTP(w, r)
	})
}

func setupApp(token string) {
	web, _ := fs.Sub(webFS, "web")
	extraRoutes = func(mux *http.ServeMux) {
		files := http.StripPrefix("/app/", http.FileServer(http.FS(web)))
		mux.HandleFunc("/app/", func(w http.ResponseWriter, r *http.Request) {
			// first run: ask for the IPTV login before showing the app
			if r.URL.Path == "/app/" && !configured() {
				http.Redirect(w, r, "/", http.StatusFound)
				return
			}
			files.ServeHTTP(w, r)
		})
	}
	// iOS can take the socket away while the app is suspended, so keep
	// listening again instead of exiting.
	serveHTTP = func(addr string, h http.Handler) error {
		srv := &http.Server{Handler: gateApp(token, h)}
		for {
			ln, err := net.Listen("tcp", addr)
			if err == nil {
				lnMu.Lock()
				listener = ln
				lnMu.Unlock()
				srv.Serve(ln)
			}
			time.Sleep(200 * time.Millisecond)
		}
	}
}

//export MadarStart
func MadarStart(home, token *C.char) {
	if h := C.GoString(home); !strings.HasPrefix(os.Getenv("HOME"), h) {
		os.Setenv("HOME", h)
	}
	os.Setenv("IPTV_NO_OPEN", "1")
	os.Setenv("IPTV_PORT", "7099")
	setupApp(C.GoString(token))
	go main()
}

// MadarResume drops the current socket so a fresh one is opened.
//
//export MadarResume
func MadarResume() {
	lnMu.Lock()
	defer lnMu.Unlock()
	if listener != nil {
		listener.Close()
	}
}
