package main

import (
    "io"
    "log/slog"
)

import (
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestHealthEndpoint(t *testing.T) {
	req := httptest.NewRequest(http.MethodGet, "/health", nil)
	rec := httptest.NewRecorder()

	healthHandler(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200, got %d", rec.Code)
	}
}

func TestErrorEndpoint(t *testing.T) {
	req := httptest.NewRequest(http.MethodGet, "/error", nil)
	rec := httptest.NewRecorder()

	errorHandler(rec, req)

	if rec.Code != http.StatusInternalServerError {
		t.Fatalf("expected 500, got %d", rec.Code)
	}
}

func TestWorkEndpoint(t *testing.T) {
	req := httptest.NewRequest(http.MethodGet, "/work?ms=10", nil)
	rec := httptest.NewRecorder()

	workHandler(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200, got %d", rec.Code)
	}
}

func TestWorkEndpointRejectsInvalidDuration(t *testing.T) {
	tests := []string{
		"/work?ms=-1",
		"/work?ms=3000",
		"/work?ms=invalid",
	}

	for _, path := range tests {
		req := httptest.NewRequest(http.MethodGet, path, nil)
		rec := httptest.NewRecorder()

		workHandler(rec, req)

		if rec.Code != http.StatusBadRequest {
			t.Errorf("%s: expected 400, got %d", path, rec.Code)
		}
	}
}

func TestRequestIDGeneration(t *testing.T) {
	req := httptest.NewRequest(http.MethodGet, "/", nil)

	id := requestID(req)

	if len(id) != 32 {
		t.Fatalf("expected 32-character request ID, got %s", id)
	}
}

func TestRequestIDRejectsUnsafeInput(t *testing.T) {
	req := httptest.NewRequest(http.MethodGet, "/", nil)
	req.Header.Set("X-Request-ID", "invalid id with spaces")

	id := requestID(req)

	if id == "invalid id with spaces" {
		t.Fatal("unsafe request ID was accepted")
	}
}

func TestRecoveryMiddleware(t *testing.T) {
	logger := testLogger()

	panicHandler := http.HandlerFunc(func(
		w http.ResponseWriter,
		r *http.Request,
	) {
		panic("test panic")
	})

	handler := recoveryMiddleware(panicHandler, logger)

	req := httptest.NewRequest(http.MethodGet, "/", nil)
	rec := httptest.NewRecorder()

	handler.ServeHTTP(rec, req)

	if rec.Code != http.StatusInternalServerError {
		t.Fatalf("expected 500, got %d", rec.Code)
	}
}

func testLogger() *slog.Logger {
    return slog.New(slog.NewTextHandler(io.Discard, nil))
}

