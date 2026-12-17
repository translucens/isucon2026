package session

import (
	"bufio"
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/pem"
	"errors"
	"fmt"
	"io"
	"math/big"
	"net"
	"strings"
	"testing"
	"time"
)

func generateTestCAAndServerCert(t *testing.T) (caPEM string, serverCert tls.Certificate) {
	t.Helper()

	caKey, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	caTpl := &x509.Certificate{
		SerialNumber:          big.NewInt(1),
		Subject:               pkix.Name{CommonName: "Test Memorystore Private CA"},
		NotBefore:             time.Now().Add(-time.Hour),
		NotAfter:              time.Now().Add(time.Hour),
		KeyUsage:              x509.KeyUsageCertSign | x509.KeyUsageCRLSign,
		BasicConstraintsValid: true,
		IsCA:                  true,
	}
	caDER, err := x509.CreateCertificate(rand.Reader, caTpl, caTpl, &caKey.PublicKey, caKey)
	if err != nil {
		t.Fatal(err)
	}
	caCert, err := x509.ParseCertificate(caDER)
	if err != nil {
		t.Fatal(err)
	}

	srvKey, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	srvTpl := &x509.Certificate{
		SerialNumber: big.NewInt(2),
		Subject:      pkix.Name{CommonName: "127.0.0.1"},
		IPAddresses:  []net.IP{net.ParseIP("127.0.0.1")},
		NotBefore:    time.Now().Add(-time.Hour),
		NotAfter:     time.Now().Add(time.Hour),
		KeyUsage:     x509.KeyUsageDigitalSignature,
		ExtKeyUsage:  []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
	}
	srvDER, err := x509.CreateCertificate(rand.Reader, srvTpl, caCert, &srvKey.PublicKey, caKey)
	if err != nil {
		t.Fatal(err)
	}

	caPEM = string(pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: caDER}))
	serverCert = tls.Certificate{
		Certificate: [][]byte{srvDER, caDER},
		PrivateKey:  srvKey,
	}
	return caPEM, serverCert
}

// startMockTLSRedis responds to RESP commands with minimal responses sufficient
// for go-redis Ping() over TLS with a private CA.
func startMockTLSRedis(t *testing.T, cert tls.Certificate) string {
	t.Helper()
	ln, err := tls.Listen("tcp", "127.0.0.1:0", &tls.Config{
		MinVersion:   tls.VersionTLS12,
		Certificates: []tls.Certificate{cert},
	})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = ln.Close() })

	go func() {
		for {
			conn, err := ln.Accept()
			if err != nil {
				return
			}
			go func(c net.Conn) {
				defer c.Close()
				r := bufio.NewReader(c)
				for {
					line, err := r.ReadString('\n')
					if err != nil {
						return
					}
					if !strings.HasPrefix(line, "*") {
						continue
					}
					var count int
					if _, err := fmt.Sscanf(line, "*%d", &count); err != nil {
						return
					}
					args := make([]string, 0, count)
					for i := 0; i < count; i++ {
						hdr, err := r.ReadString('\n')
						if err != nil {
							return
						}
						var n int
						if _, err := fmt.Sscanf(hdr, "$%d", &n); err != nil {
							return
						}
						buf := make([]byte, n+2)
						if _, err := io.ReadFull(r, buf); err != nil {
							return
						}
						args = append(args, string(buf[:n]))
					}
					if len(args) == 0 {
						continue
					}
					switch strings.ToUpper(args[0]) {
					case "HELLO":
						_, _ = c.Write([]byte("-ERR unknown command 'HELLO'\r\n"))
					case "CLIENT":
						_, _ = c.Write([]byte("+OK\r\n"))
					case "PING":
						_, _ = c.Write([]byte("+PONG\r\n"))
					default:
						_, _ = c.Write([]byte("+OK\r\n"))
					}
				}
			}(conn)
		}
	}()

	return ln.Addr().String()
}

func TestNewStoreRedisTLSWithPrivateCA(t *testing.T) {
	caPEM, serverCert := generateTestCAAndServerCert(t)
	addr := startMockTLSRedis(t, serverCert)
	redisURL := "rediss://" + addr + "/0"

	t.Run("rejects private CA without REDIS_CA_CERT", func(t *testing.T) {
		t.Setenv("REDIS_CA_CERT", "")
		st, err := NewStore(redisURL, "secret")
		if err != nil {
			t.Fatalf("NewStore: %v", err)
		}
		defer st.Redis().Close()

		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
		defer cancel()
		err = st.Ping(ctx)
		if err == nil {
			t.Fatal("expected TLS handshake failure without REDIS_CA_CERT")
		}
		var unknownAuth x509.UnknownAuthorityError
		if !errors.As(err, &unknownAuth) {
			t.Fatalf("expected x509.UnknownAuthorityError, got %T: %v", err, err)
		}
	})

	t.Run("trusts private CA from REDIS_CA_CERT", func(t *testing.T) {
		t.Setenv("REDIS_CA_CERT", caPEM)
		st, err := NewStore(redisURL, "secret")
		if err != nil {
			t.Fatalf("NewStore: %v", err)
		}
		defer st.Redis().Close()

		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
		defer cancel()
		if err := st.Ping(ctx); err != nil {
			t.Fatalf("Ping with REDIS_CA_CERT failed: %v", err)
		}
	})

	t.Run("supports escaped single-line PEM in REDIS_CA_CERT", func(t *testing.T) {
		t.Setenv("REDIS_CA_CERT", strings.ReplaceAll(caPEM, "\n", `\n`))
		st, err := NewStore(redisURL, "secret")
		if err != nil {
			t.Fatalf("NewStore: %v", err)
		}
		defer st.Redis().Close()

		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
		defer cancel()
		if err := st.Ping(ctx); err != nil {
			t.Fatalf("Ping with escaped REDIS_CA_CERT failed: %v", err)
		}
	})

	t.Run("rejects invalid PEM when rediss is used", func(t *testing.T) {
		t.Setenv("REDIS_CA_CERT", "not-a-valid-pem")
		if _, err := NewStore(redisURL, "secret"); err == nil {
			t.Fatal("expected error for invalid REDIS_CA_CERT PEM")
		}
	})

	t.Run("ignores REDIS_CA_CERT for plain redis scheme", func(t *testing.T) {
		opts, err := parseRedisOptions("redis://127.0.0.1:6379/0", "not-a-valid-pem")
		if err != nil {
			t.Fatalf("unexpected error for plain redis:// URL: %v", err)
		}
		if opts.TLSConfig != nil {
			t.Fatal("expected nil TLSConfig for plain redis:// URL")
		}
	})
}
