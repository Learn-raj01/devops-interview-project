package main

import (
	"crypto/rand"
	"encoding/hex"
	"fmt"
	"log/slog"
	"net/http"
	"os"
	"regexp"
	"strconv"
	"time"

	"https://github.com"
	"https://github.com"
	"https://github.com"
)

var (
	httpRequestsTotal = promauto.NewCounterVec(
		prometheus.CounterOpts{
			Name: "http_requests_total",
			Help: "Total number of HTTP requests.",
		},
		[]string{"path", "status"},
	)

	validRequestID = regexp.MustCompile(`^[a-zA-Z0-9_-]{1,64}$`)
)

func healthHandler(w http.ResponseWriter, r *http.Request) {
	httpRequestsTotal.WithLabelValues("/health", "200").Inc()
	w.WriteHeader(http.StatusOK)
	_, _ = w.Write([]byte("OK\n"))
}

func errorHandler(w http.ResponseWriter, r *http.Request) {
	httpRequestsTotal.WithLabelValues("/error", "500").Inc()
	http.Error(w, "Internal Server Error", http.StatusInternalServerError)
}

func workHandler(w http.ResponseWriter, r *http.Request) {
	msParam := r.URL.Query().Get("ms")
	if msParam == "" {
		msParam = "10"
	}

	ms, err := strconv.Atoi(msParam)
	if err != nil || ms < 0 || ms > 2000 {
		httpRequestsTotal.WithLabelValues("/work", "400").Inc()
		http.Error(w, "invalid ms parameter: must be between 0 and 2000", http.StatusBadRequest)
		return
	}

	time.Sleep(time.Duration(ms) * time.Millisecond)
	httpRequestsTotal.WithLabelValues("/work", "200").Inc()
	w.WriteHeader(http.StatusOK)
	_, _ = fmt.Fprintf(w, "worked for %dms\n", ms)
}

func requestID(r *http.Request) string {
	incoming := r.Header.Get("X-Request-ID")
	if incoming != "" && validRequestID.MatchString(incoming) {
		return incoming
	}

	b := make([]byte, 16)
	if _, err := rand.Read(b); err != nil {
		return fmt.Sprintf("%032d", time.Now().UnixNano())
	}
	return hex.EncodeToString(b)
}

func recoveryMiddleware(next http.Handler, logger *slog.Logger) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		defer func() {
			if rec := recover(); rec != nil {
				logger.Error("panic recovered", "panic", rec, "request_id", requestID(r))
				http.Error(w, "Internal Server Error", http.StatusInternalServerError)
			}
		}()
		next.ServeHTTP(w, r)
	})
}

func main() {
	logger := slog.New(slog.NewJSONHandler(os.Stdout, nil))

	mux := http.NewServeMux()
	mux.HandleFunc("/health", healthHandler)
	mux.HandleFunc("/error", errorHandler)
	mux.HandleFunc("/work", workHandler)
	mux.Handle("/metrics", promhttp.Handler())

	handler := recoveryMiddleware(mux, logger)

	logger.Info("starting server", "addr", ":8080")
	if err := http.ListenAndServe(":8080", handler); err != nil {
		logger.Error("server failed", "error", err)
		os.Exit(1)
	}
}