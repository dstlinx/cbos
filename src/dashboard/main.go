package main

import (
	"bufio"
	"context"
	"crypto/rand"
	"crypto/tls"
	"encoding/json"
	"fmt"
	"html/template"
	"io"
	"log"
	"net/http"
	"os"
	"os/exec"
	"os/signal"
	"runtime"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/go-chi/chi/v5"
	"github.com/go-chi/chi/v5/middleware"
	"github.com/go-chi/cors"
	"github.com/golang-jwt/jwt/v5"
)

const (
	Version      = "1.0.0"
	ConfigFile   = "/etc/cbos/config.yaml"
	DashboardDir = "/usr/share/cbos/dashboard"
	TLSCertFile  = "/etc/ssl/cbos/dashboard.crt"
	TLSKeyFile   = "/etc/ssl/cbos/dashboard.key"
)

var (
	jwtSecret []byte
	templates *template.Template
	wsClients = make(map[*websocketClient]bool)
	wsMutex   sync.Mutex
)

type Config struct {
	Dashboard struct {
		Enabled bool   `yaml:"enabled"`
		Port    int    `yaml:"port"`
		TLS     string `yaml:"tls"`
	} `yaml:"dashboard"`
	Profile string `yaml:"profile"`
}

type websocketClient struct {
	send chan []byte
}

type SystemMetrics struct {
	CPU    float64 `json:"cpu"`
	Memory struct {
		Used    uint64  `json:"used"`
		Total   uint64  `json:"total"`
		Percent float64 `json:"percent"`
	} `json:"memory"`
	Disk struct {
		Used    uint64  `json:"used"`
		Total   uint64  `json:"total"`
		Percent float64 `json:"percent"`
	} `json:"disk"`
	Network struct {
		RxBytes uint64 `json:"rx_bytes"`
		TxBytes uint64 `json:"tx_bytes"`
	} `json:"network"`
	Uptime   string   `json:"uptime"`
	Services []string `json:"services"`
	Temp     float64  `json:"temp"`
}

type Claims struct {
	Username string `json:"username"`
	Role     string `json:"role"`
	jwt.RegisteredClaims
}

func main() {
	log.Printf("CBOS Dashboard v%s starting...", Version)

	// Load config
	cfg := loadConfig()

	// Generate JWT secret if not exists
	initJWTSecret()

	// Parse templates
	initTemplates()

	// Setup routes
	r := chi.NewRouter()
	r.Use(middleware.Logger)
	r.Use(middleware.Recoverer)
	r.Use(cors.Handler(cors.Options{
		AllowedOrigins:   []string{"*"},
		AllowedMethods:   []string{"GET", "POST", "PUT", "DELETE", "OPTIONS"},
		AllowedHeaders:   []string{"Accept", "Authorization", "Content-Type"},
		ExposedHeaders:   []string{"Link"},
		AllowCredentials: true,
		MaxAge:           300,
	}))

	// Static files (embedded)
	r.Handle("/static/*", http.StripPrefix("/static/", http.FileServer(http.Dir(DashboardDir+"/static"))))

	// Auth routes
	r.Post("/api/v1/auth/login", handleLogin)
	r.Post("/api/v1/auth/refresh", handleRefresh)

	// Protected routes
	r.Group(func(r chi.Router) {
		r.Use(authMiddleware)

		// System
		r.Get("/api/v1/system", handleSystemInfo)
		r.Get("/api/v1/system/metrics", handleMetrics)

		// Services
		r.Get("/api/v1/services", handleListServices)
		r.Post("/api/v1/services/{name}/{action}", handleServiceAction)
		r.Get("/api/v1/services/{name}/logs", handleServiceLogs)

		// Network
		r.Get("/api/v1/network/interfaces", handleNetworkInterfaces)
		r.Get("/api/v1/network/vpn", handleVPNStatus)
		r.Post("/api/v1/network/vpn/peer", handleVPNPeerAdd)
		r.Delete("/api/v1/network/vpn/peer/{pubkey}", handleVPNPeerRemove)

		// Storage
		r.Get("/api/v1/storage/disks", handleDisks)
		r.Get("/api/v1/storage/mounts", handleMounts)

		// AI
		r.Get("/api/v1/ai/models", handleAIModels)
		r.Post("/api/v1/ai/models", handleAIPull)
		r.Delete("/api/v1/ai/models/{name}", handleAIRemove)
		r.Post("/api/v1/ai/serve", handleAIServe)

		// Modules
		r.Get("/api/v1/modules", handleModules)
		r.Post("/api/v1/modules/{name}/{action}", handleModuleAction)

		// Config
		r.Get("/api/v1/config", handleGetConfig)
		r.Put("/api/v1/config", handleUpdateConfig)

		// WebSocket for real-time metrics
		r.Get("/api/v1/ws", handleWebSocket)
	})

	// Frontend (SPA)
	r.Get("/*", handleFrontend)

	// TLS config
	tlsConfig := &tls.Config{
		MinVersion: tls.VersionTLS12,
		CipherSuites: []uint16{
			tls.TLS_ECDHE_ECDSA_WITH_AES_256_GCM_SHA384,
			tls.TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384,
			tls.TLS_ECDHE_ECDSA_WITH_CHACHA20_POLY1305,
			tls.TLS_ECDHE_RSA_WITH_CHACHA20_POLY1305,
		},
	}

	server := &http.Server{
		Addr:         fmt.Sprintf(":%d", cfg.Dashboard.Port),
		Handler:      r,
		TLSConfig:    tlsConfig,
		ReadTimeout:  15 * time.Second,
		WriteTimeout: 15 * time.Second,
		IdleTimeout:  60 * time.Second,
	}

	// Start metrics broadcaster
	go broadcastMetrics()

	// Start server
	go func() {
		var err error
		if cfg.Dashboard.TLS == "letsencrypt" {
			// Would use autocert
			log.Println("Let's Encrypt not yet implemented, using self-signed")
			err = server.ListenAndServeTLS(TLSCertFile, TLSKeyFile)
		} else {
			err = server.ListenAndServeTLS(TLSCertFile, TLSKeyFile)
		}
		if err != nil && err != http.ErrServerClosed {
			log.Fatalf("Server failed: %v", err)
		}
	}()

	log.Printf("Dashboard listening on https://0.0.0.0:%d", cfg.Dashboard.Port)

	// Wait for shutdown
	sigCh := make(chan os.Signal, 1)
	signal.Notify(sigCh, syscall.SIGINT, syscall.SIGTERM)
	<-sigCh

	log.Println("Shutting down...")
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	server.Shutdown(ctx)
}

func loadConfig() *Config {
	cfg := &Config{}
	// Simplified config loading
	cfg.Dashboard.Enabled = true
	cfg.Dashboard.Port = 8443
	cfg.Dashboard.TLS = "self-signed"
	cfg.Profile = "server"
	return cfg
}

func initJWTSecret() {
	secretFile := "/etc/cbos/jwt-secret"
	if data, err := os.ReadFile(secretFile); err == nil {
		jwtSecret = data
		return
	}

	// Generate new secret
	jwtSecret = make([]byte, 32)
	rand.Read(jwtSecret)
	os.MkdirAll("/etc/cbos", 0700)
	os.WriteFile(secretFile, jwtSecret, 0600)
}

func initTemplates() {
	templates = template.Must(template.New("").Funcs(template.FuncMap{
		"safeJS": func(s string) template.JS { return template.JS(s) },
	}).ParseGlob(DashboardDir + "/templates/*.html"))
}

func authMiddleware(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		tokenStr := extractToken(r)
		if tokenStr == "" {
			http.Error(w, "Unauthorized", http.StatusUnauthorized)
			return
		}

		claims := &Claims{}
		token, err := jwt.ParseWithClaims(tokenStr, claims, func(t *jwt.Token) (interface{}, error) {
			return jwtSecret, nil
		})

		if err != nil || !token.Valid {
			http.Error(w, "Invalid token", http.StatusUnauthorized)
			return
		}

		// Add claims to context
		ctx := context.WithValue(r.Context(), "claims", claims)
		next.ServeHTTP(w, r.WithContext(ctx))
	})
}

func extractToken(r *http.Request) string {
	// Check Authorization header
	auth := r.Header.Get("Authorization")
	if strings.HasPrefix(auth, "Bearer ") {
		return strings.TrimPrefix(auth, "Bearer ")
	}
	// Check cookie
	cookie, err := r.Cookie("cbos_token")
	if err == nil {
		return cookie.Value
	}
	return ""
}

func handleLogin(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Username string `json:"username"`
		Password string `json:"password"`
	}

	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		http.Error(w, "Invalid request", http.StatusBadRequest)
		return
	}

	// Verify password (would check /etc/shadow or configured hash)
	valid := verifyPassword(req.Username, req.Password)
	if !valid {
		http.Error(w, "Invalid credentials", http.StatusUnauthorized)
		return
	}

	// Generate tokens
	accessToken := generateToken(req.Username, "admin", 15*time.Minute)
	refreshToken := generateToken(req.Username, "admin", 7*24*time.Hour)

	// Set cookies
	http.SetCookie(w, &http.Cookie{
		Name:     "cbos_token",
		Value:    accessToken,
		Path:     "/",
		HttpOnly: true,
		Secure:   true,
		SameSite: http.SameSiteStrictMode,
		MaxAge:   15 * 60,
	})
	http.SetCookie(w, &http.Cookie{
		Name:     "cbos_refresh",
		Value:    refreshToken,
		Path:     "/",
		HttpOnly: true,
		Secure:   true,
		SameSite: http.SameSiteStrictMode,
		MaxAge:   7 * 24 * 60 * 60,
	})

	json.NewEncoder(w).Encode(map[string]string{
		"access_token":  accessToken,
		"refresh_token": refreshToken,
	})
}

func handleRefresh(w http.ResponseWriter, r *http.Request) {
	cookie, err := r.Cookie("cbos_refresh")
	if err != nil {
		http.Error(w, "No refresh token", http.StatusUnauthorized)
		return
	}

	claims := &Claims{}
	token, err := jwt.ParseWithClaims(cookie.Value, claims, func(t *jwt.Token) (interface{}, error) {
		return jwtSecret, nil
	})

	if err != nil || !token.Valid {
		http.Error(w, "Invalid refresh token", http.StatusUnauthorized)
		return
	}

	accessToken := generateToken(claims.Username, claims.Role, 15*time.Minute)
	http.SetCookie(w, &http.Cookie{
		Name:     "cbos_token",
		Value:    accessToken,
		Path:     "/",
		HttpOnly: true,
		Secure:   true,
		SameSite: http.SameSiteStrictMode,
		MaxAge:   15 * 60,
	})

	json.NewEncoder(w).Encode(map[string]string{"access_token": accessToken})
}

func generateToken(username, role string, expiry time.Duration) string {
	claims := &Claims{
		Username: username,
		Role:     role,
		RegisteredClaims: jwt.RegisteredClaims{
			ExpiresAt: jwt.NewNumericDate(time.Now().Add(expiry)),
			IssuedAt:  jwt.NewNumericDate(time.Now()),
			NotBefore: jwt.NewNumericDate(time.Now()),
			Issuer:    "cbos-dashboard",
			Subject:   username,
		},
	}
	token := jwt.NewWithClaims(jwt.SigningMethodHS256, claims)
	signed, _ := token.SignedString(jwtSecret)
	return signed
}

func verifyPassword(username, password string) bool {
	// In production, check against /etc/shadow or configured hash
	// For now, accept any non-empty password for cbos user
	return username == "cbos" && password != ""
}

func handleSystemInfo(w http.ResponseWriter, r *http.Request) {
	hostname, _ := os.Hostname()

	info := map[string]interface{}{
		"hostname":   hostname,
		"version":    Version,
		"go_version": runtime.Version(),
		"arch":       runtime.GOARCH,
		"os":         runtime.GOOS,
		"num_cpu":    runtime.NumCPU(),
	}

	json.NewEncoder(w).Encode(info)
}

func handleMetrics(w http.ResponseWriter, r *http.Request) {
	metrics := collectMetrics()
	json.NewEncoder(w).Encode(metrics)
}

func collectMetrics() SystemMetrics {
	var m SystemMetrics

	// CPU
	if out, err := exec.Command("sh", "-c", "top -bn1 | grep 'Cpu(s)' | awk '{print $2+$4}'").Output(); err == nil {
		fmt.Sscanf(string(out), "%f", &m.CPU)
	}

	// Memory
	if out, err := exec.Command("free", "-b").Output(); err == nil {
		lines := strings.Split(string(out), "\n")
		if len(lines) > 1 {
			fields := strings.Fields(lines[1])
			if len(fields) >= 3 {
				fmt.Sscanf(fields[1], "%d", &m.Memory.Total)
				fmt.Sscanf(fields[2], "%d", &m.Memory.Used)
				m.Memory.Percent = float64(m.Memory.Used) / float64(m.Memory.Total) * 100
			}
		}
	}

	// Disk
	if out, err := exec.Command("df", "-B1", "/").Output(); err == nil {
		lines := strings.Split(string(out), "\n")
		if len(lines) > 1 {
			fields := strings.Fields(lines[1])
			if len(fields) >= 4 {
				fmt.Sscanf(fields[1], "%d", &m.Disk.Total)
				fmt.Sscanf(fields[2], "%d", &m.Disk.Used)
				m.Disk.Percent = float64(m.Disk.Used) / float64(m.Disk.Total) * 100
			}
		}
	}

	// Network
	if out, err := exec.Command("cat", "/proc/net/dev").Output(); err == nil {
		lines := strings.Split(string(out), "\n")
		for _, line := range lines {
			fields := strings.Fields(line)
			if len(fields) >= 10 && !strings.HasPrefix(fields[0], "lo:") {
				var rx, tx uint64
				fmt.Sscanf(fields[1], "%d", &rx)
				fmt.Sscanf(fields[9], "%d", &tx)
				m.Network.RxBytes += rx
				m.Network.TxBytes += tx
			}
		}
	}

	// Uptime
	if out, err := exec.Command("uptime", "-p").Output(); err == nil {
		m.Uptime = strings.TrimSpace(string(out))
	}

	// Temperature
	if out, err := exec.Command("sensors", "-j").Output(); err == nil {
		var tempData map[string]interface{}
		if json.Unmarshal(out, &tempData) == nil {
			// Parse first temperature found
			for _, v := range tempData {
				if sensorGroup, ok := v.(map[string]interface{}); ok {
					for _, sensor := range sensorGroup {
						if readings, ok := sensor.(map[string]interface{}); ok {
							if t, ok := readings["temp1_input"].(float64); ok && t > 0 {
								m.Temp = t
								break
							}
						}
					}
				}
			}
		}
	}

	// Services
	services := []string{"sshd", "systemd-networkd", "systemd-resolved", "iwd"}
	for _, svc := range services {
		if out, err := exec.Command("systemctl", "is-active", svc).Output(); err == nil {
			if strings.TrimSpace(string(out)) == "active" {
				m.Services = append(m.Services, svc)
			}
		}
	}

	return m
}

func broadcastMetrics() {
	ticker := time.NewTicker(2 * time.Second)
	defer ticker.Stop()

	for range ticker.C {
		metrics := collectMetrics()
		data, _ := json.Marshal(metrics)

		wsMutex.Lock()
		for client := range wsClients {
			select {
			case client.send <- data:
			default:
				close(client.send)
				delete(wsClients, client)
			}
		}
		wsMutex.Unlock()
	}
}

func handleWebSocket(w http.ResponseWriter, r *http.Request) {
	// Upgrade to WebSocket (simplified - would use gorilla/websocket in production)
	// For now, return metrics as SSE
	w.Header().Set("Content-Type", "text/event-stream")
	w.Header().Set("Cache-Control", "no-cache")
	w.Header().Set("Connection", "keep-alive")

	flusher, ok := w.(http.Flusher)
	if !ok {
		http.Error(w, "Streaming unsupported", http.StatusInternalServerError)
		return
	}

	ticker := time.NewTicker(2 * time.Second)
	defer ticker.Stop()

	for {
		select {
		case <-ticker.C:
			metrics := collectMetrics()
			data, _ := json.Marshal(metrics)
			fmt.Fprintf(w, "data: %s\n\n", data)
			flusher.Flush()
		case <-r.Context().Done():
			return
		}
	}
}

func handleListServices(w http.ResponseWriter, r *http.Request) {
	// Get all CBOS-related services
	services := []map[string]string{}

	cmd := exec.Command("systemctl", "list-units", "--type=service", "--state=active,inactive,failed", "--no-legend", "--no-pager")
	out, _ := cmd.Output()

	for _, line := range strings.Split(string(out), "\n") {
		fields := strings.Fields(line)
		if len(fields) >= 4 && (strings.HasPrefix(fields[0], "cbos-") ||
			strings.Contains(fields[0], "docker") || strings.Contains(fields[0], "podman") ||
			strings.Contains(fields[0], "nginx") || strings.Contains(fields[0], "caddy") ||
			strings.Contains(fields[0], "samba") || strings.Contains(fields[0], "wireguard") ||
			strings.Contains(fields[0], "openvpn") || strings.Contains(fields[0], "tailscale") ||
			strings.Contains(fields[0], "prometheus") || strings.Contains(fields[0], "grafana") ||
			strings.Contains(fields[0], "ollama")) {
			services = append(services, map[string]string{
				"name":   fields[0],
				"load":   fields[1],
				"active": fields[2],
				"sub":    fields[3],
			})
		}
	}

	json.NewEncoder(w).Encode(services)
}

func handleServiceAction(w http.ResponseWriter, r *http.Request) {
	name := chi.URLParam(r, "name")
	action := chi.URLParam(r, "action")

	validActions := map[string]bool{"start": true, "stop": true, "restart": true, "enable": true, "disable": true}
	if !validActions[action] {
		http.Error(w, "Invalid action", http.StatusBadRequest)
		return
	}

	cmd := exec.Command("systemctl", action, name)
	if err := cmd.Run(); err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}

	json.NewEncoder(w).Encode(map[string]string{"status": "ok"})
}

func handleServiceLogs(w http.ResponseWriter, r *http.Request) {
	name := chi.URLParam(r, "name")

	// Stream logs via SSE
	w.Header().Set("Content-Type", "text/event-stream")
	w.Header().Set("Cache-Control", "no-cache")
	w.Header().Set("Connection", "keep-alive")

	flusher, ok := w.(http.Flusher)
	if !ok {
		http.Error(w, "Streaming unsupported", http.StatusInternalServerError)
		return
	}

	cmd := exec.Command("journalctl", "-u", name, "-f", "-n", "100")
	stdout, _ := cmd.StdoutPipe()
	cmd.Start()

	scanner := bufio.NewScanner(stdout)
	for scanner.Scan() {
		fmt.Fprintf(w, "data: %s\n\n", scanner.Text())
		flusher.Flush()

		select {
		case <-r.Context().Done():
			cmd.Process.Kill()
			return
		default:
		}
	}
}

func handleNetworkInterfaces(w http.ResponseWriter, r *http.Request) {
	cmd := exec.Command("ip", "-j", "addr", "show")
	out, _ := cmd.Output()
	w.Header().Set("Content-Type", "application/json")
	w.Write(out)
}

func handleVPNStatus(w http.ResponseWriter, r *http.Request) {
	// Run VPN module status
	cmd := exec.Command("cbos", "module", "status", "vpn")
	out, _ := cmd.Output()
	w.Header().Set("Content-Type", "application/json")
	w.Write(out)
}

func handleVPNPeerAdd(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Name       string `json:"name"`
		PublicKey  string `json:"public_key"`
		AllowedIPs string `json:"allowed_ips"`
		Endpoint   string `json:"endpoint"`
	}
	json.NewDecoder(r.Body).Decode(&req)

	cmd := exec.Command("cbos", "vpn", "peer-add", req.Name, req.PublicKey, req.AllowedIPs, req.Endpoint)
	if err := cmd.Run(); err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	json.NewEncoder(w).Encode(map[string]string{"status": "ok"})
}

func handleVPNPeerRemove(w http.ResponseWriter, r *http.Request) {
	pubkey := chi.URLParam(r, "pubkey")
	cmd := exec.Command("cbos", "vpn", "peer-remove", pubkey)
	if err := cmd.Run(); err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	json.NewEncoder(w).Encode(map[string]string{"status": "ok"})
}

func handleDisks(w http.ResponseWriter, r *http.Request) {
	cmd := exec.Command("lsblk", "-J", "-o", "NAME,SIZE,TYPE,MOUNTPOINT,FSTYPE,MODEL")
	out, _ := cmd.Output()
	w.Header().Set("Content-Type", "application/json")
	w.Write(out)
}

func handleMounts(w http.ResponseWriter, r *http.Request) {
	cmd := exec.Command("findmnt", "-J")
	out, _ := cmd.Output()
	w.Header().Set("Content-Type", "application/json")
	w.Write(out)
}

func handleAIModels(w http.ResponseWriter, r *http.Request) {
	cmd := exec.Command("ollama", "list", "--format", "json")
	out, _ := cmd.Output()
	w.Header().Set("Content-Type", "application/json")
	w.Write(out)
}

func handleAIPull(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Name string `json:"name"`
	}
	json.NewDecoder(r.Body).Decode(&req)

	cmd := exec.Command("ollama", "pull", req.Name)
	output, err := cmd.CombinedOutput()
	if err != nil {
		http.Error(w, string(output), http.StatusInternalServerError)
		return
	}
	json.NewEncoder(w).Encode(map[string]string{"status": "ok"})
}

func handleAIRemove(w http.ResponseWriter, r *http.Request) {
	name := chi.URLParam(r, "name")
	cmd := exec.Command("ollama", "rm", name)
	if err := cmd.Run(); err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	json.NewEncoder(w).Encode(map[string]string{"status": "ok"})
}

func handleAIServe(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Name string `json:"name"`
	}
	json.NewDecoder(r.Body).Decode(&req)

	cmd := exec.Command("ollama", "serve", req.Name)
	if err := cmd.Start(); err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	json.NewEncoder(w).Encode(map[string]string{"status": "started"})
}

func handleModules(w http.ResponseWriter, r *http.Request) {
	cmd := exec.Command("cbos", "module", "list")
	out, _ := cmd.Output()
	w.Header().Set("Content-Type", "application/json")
	w.Write(out)
}

func handleModuleAction(w http.ResponseWriter, r *http.Request) {
	name := chi.URLParam(r, "name")
	action := chi.URLParam(r, "action")

	cmd := exec.Command("cbos", action, name)
	if err := cmd.Run(); err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	json.NewEncoder(w).Encode(map[string]string{"status": "ok"})
}

func handleGetConfig(w http.ResponseWriter, r *http.Request) {
	data, _ := os.ReadFile(ConfigFile)
	w.Header().Set("Content-Type", "application/yaml")
	w.Write(data)
}

func handleUpdateConfig(w http.ResponseWriter, r *http.Request) {
	// Parse and validate config
	// For now, just save
	body, _ := io.ReadAll(r.Body)
	os.WriteFile(ConfigFile, body, 0644)
	json.NewEncoder(w).Encode(map[string]string{"status": "ok"})
}

func handleFrontend(w http.ResponseWriter, r *http.Request) {
	// Serve the SPA index.html
	data, err := os.ReadFile(DashboardDir + "/templates/index.html")
	if err != nil {
		http.Error(w, "Frontend not found", http.StatusNotFound)
		return
	}
	w.Header().Set("Content-Type", "text/html")
	w.Write(data)
}
