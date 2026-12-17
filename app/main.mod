package main

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"math"
	"net/http"
	"os"
	"os/signal"
	"runtime"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/prometheus/client_golang/prometheus"
	"github.com/prometheus/client_golang/prometheus/promhttp"
)

var (
	Version = "dev"

	requestsTotal = prometheus.NewCounterVec(
		prometheus.CounterOpts{
			Name: "http_requests_total",
			Help: "Total number of HTTP requests.",
		},
		[]string{"method", "path", "status"},
	)

	errorsTotal = prometheus.NewCounterVec(
		prometheus.CounterOpts{
			Name: "http_errors_total",
			Help: "Total number of HTTP 5xx errors.",
		},
		[]string{"method", "path"},
	)

	requestDuration = prometheus.NewHistogramVec(
		prometheus.HistogramOpts{
			Name:    "http_request_duration_seconds",
			Help:    "HTTP request duration in seconds.",
			Buckets: prometheus.DefBuckets,
		},
		[]string{"method", "path"},
	)

	appInfo = prometheus.NewGaugeVec(
		prometheus.GaugeOpts{
			Name: "app_info",
			Help: "Application information.",
		},
		[]string{"version"},
	)
)

func main() {
	logger := slog.New(
		slog.NewJSONHandler(os.Stdout, &slog.HandlerOptions{
			Level: slog.LevelInfo,
		}),
	)

	registry := prometheus.NewRegistry()
	registry.MustRegister(
		requestsTotal,
		errorsTotal,
		requestDuration,
		appInfo,
		prometheus.NewGoCollector(),
		prometheus.NewProcessCollector(
			prometheus.ProcessCollectorOpts{},
		),
	)

	appInfo.WithLabelValues(Version).Set(1)

	mux := http.NewServeMux()

	mux.HandleFunc("GET /", rootHandler)
	mux.HandleFunc("GET /health", healthHandler)
	mux.HandleFunc("GET /ready", healthHandler)
	mux.HandleFunc("GET /work", workHandler)
	mux.HandleFunc("GET /error", errorHandler)

	mux.Handle(
		"GET /metrics",
		promhttp.HandlerFor(
			registry,
			promhttp.HandlerOpts{},
		),
	)

	handler := loggingMiddleware(
		recoveryMiddleware(mux, logger),
		logger,
	)

	port := os.Getenv("PORT")
	if port == "" {
		port = "8080"
	}

	server := &http.Server{
		Addr:              ":" + port,
		Handler:           handler,
		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       10 * time.Second,
		WriteTimeout:      10 * time.Second,
		IdleTimeout:       60 * time.Second,
	}

	go func() {
		logger.Info(
			"application starting",
			"version", Version,
			"port", port,
		)

		if err := server.ListenAndServe(); err != nil &&
			!errors.Is(err, http.ErrServerClosed) {
			logger.Error("server failed", "error", err)
			os.Exit(1)
		}
	}()

	stop := make(chan os.Signal, 1)
	signal.Notify(stop, syscall.SIGTERM, syscall.SIGINT)
	<-stop

	logger.Info("shutdown signal received")

	ctx, cancel := context.WithTimeout(
		context.Background(),
		10*time.Second,
	)
	defer cancel()

	if err := server.Shutdown(ctx); err != nil {
		logger.Error("graceful shutdown failed", "error", err)
		_ = server.Close()
	}

	logger.Info("application stopped")
}

func rootHandler(w http.ResponseWriter, r *http.Request) {
	hostname, _ := os.Hostname()

	writeJSON(w, http.StatusOK, map[string]string{
		"application": "devops-interview-app",
		"version":     Version,
		"hostname":    hostname,
		"status":      "running",
	})
}

func healthHandler(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, http.StatusOK, map[string]string{
		"status": "healthy",
	})
}

func workHandler(w http.ResponseWriter, r *http.Request) {
	ms := 100

	if value := r.URL.Query().Get("ms"); value != "" {
		parsed, err := strconv.Atoi(value)
		if err != nil || parsed < 0 || parsed > 2000 {
			writeJSON(w, http.StatusBadRequest, map[string]string{
				"error": "ms must be between 0 and 2000",
			})
			return
		}
		ms = parsed
	}

	deadline := time.Now().Add(time.Duration(ms) * time.Millisecond)

	var result float64 = 1

	for time.Now().Before(deadline) {
		result = math.Sqrt(result + 1)

		if r.Context().Err() != nil {
			return
		}
	}

	runtime.KeepAlive(result)

	writeJSON(w, http.StatusOK, map[string]interface{}{
		"message":    "CPU workload completed",
		"requested":  ms,
		"result":     result,
		"version":    Version,
	})
}

func errorHandler(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, http.StatusInternalServerError, map[string]string{
		"error":   "intentional test error",
		"message": "This endpoint deliberately returns HTTP 500",
	})
}

func writeJSON(
	w http.ResponseWriter,
	status int,
	data interface{},
) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(data)
}

type responseWriter struct {
	http.ResponseWriter
	status int
}

func (rw *responseWriter) WriteHeader(status int) {
	if rw.status != 0 {
		return
	}

	rw.status = status
	rw.ResponseWriter.WriteHeader(status)
}

func (rw *responseWriter) Write(data []byte) (int, error) {
	if rw.status == 0 {
		rw.WriteHeader(http.StatusOK)
	}

	return rw.ResponseWriter.Write(data)
}

func newRequestID() string {
	var id [16]byte

	if _, err := rand.Read(id[:]); err != nil {
		return "unknown"
	}

	return hex.EncodeToString(id[:])
}

func requestID(r *http.Request) string {
	id := r.Header.Get("X-Request-ID")

	if len(id) > 64 || strings.TrimSpace(id) == "" {
		return newRequestID()
	}

	for _, c := range id {
		if !((c >= 'a' && c <= 'z') ||
			(c >= 'A' && c <= 'Z') ||
			(c >= '0' && c <= '9') ||
			c == '-' || c == '_' || c == '.') {
			return newRequestID()
		}
	}

	return id
}

func loggingMiddleware(
	next http.Handler,
	logger *slog.Logger,
) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		start := time.Now()
		id := requestID(r)

		w.Header().Set("X-Request-ID", id)

		rw := &responseWriter{ResponseWriter: w}

		path := metricPath(r.URL.Path)

		defer func() {
			if rw.status == 0 {
				rw.status = http.StatusOK
			}

			duration := time.Since(start)

			requestsTotal.WithLabelValues(
				r.Method,
				path,
				strconv.Itoa(rw.status),
			).Inc()

			requestDuration.WithLabelValues(
				r.Method,
				path,
			).Observe(duration.Seconds())

			if rw.status >= 500 {
				errorsTotal.WithLabelValues(
					r.Method,
					path,
				).Inc()
			}

			logger.Info(
				"http request",
				"request_id", id,
				"method", r.Method,
				"path", path,
				"status", rw.status,
				"duration_ms", duration.Milliseconds(),
				"version", Version,
			)
		}()

		next.ServeHTTP(rw, r)
	})
}

func recoveryMiddleware(
	next http.Handler,
	logger *slog.Logger,
) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		defer func() {
			if recovered := recover(); recovered != nil {
				logger.Error(
					"panic recovered",
					"request_id", r.Header.Get("X-Request-ID"),
					"error", fmt.Sprint(recovered),
				)

				writeJSON(w, http.StatusInternalServerError,
					map[string]string{
						"error": "internal server error",
					})
			}
		}()

		next.ServeHTTP(w, r)
	})
}

func metricPath(path string) string {
	switch path {
	case "/", "/health", "/ready", "/work", "/error", "/metrics":
		return path
	default:
		return "/other"
	}
}
