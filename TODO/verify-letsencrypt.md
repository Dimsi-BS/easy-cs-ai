# nginx certificates: Let's Encrypt itself

**nginx certificates: Let's Encrypt itself**: `provided` and `letsencrypt` against Pebble (a test ACME server) are unit-tested and run on a VM by `certificates.sh` (65 passed, 0 failed on 2026-12-12); the staging or production ACME server, a real domain and a renewal on a real expiry date have not been run ([decision](../docs/decision-nginx-certificates.md)).
