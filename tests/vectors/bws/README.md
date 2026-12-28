# BWS URL vectors

Each tab-separated row gives the server URL, the canonical base, API and identity endpoints, the provider identity, and the error. Errors leave the endpoint and identity columns empty.

The 2,000 rows were generated with Go 1.27.3 and the canonicalization and identity rules in `main:internal/kinko/bws_config.go`. The generator used `math/rand` with seed 54022 and enabled the test-only loopback option. No endpoint was contacted. The named Odin tests cover the deliberate difference in redaction when a parse error contains userinfo.
