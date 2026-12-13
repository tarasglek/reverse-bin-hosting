CADDY_BIN ?= ./build/reverse-bin-caddy
RUNTIME_CACHE_DIR ?= $(or $(XDG_CACHE_HOME),$(HOME)/.cache)/reverse-bin-hosting/runtimes
export RUNTIME_CACHE_DIR
PINACT ?= go run github.com/suzuki-shunsuke/pinact/v5/cmd/pinact@latest
NOTES_MAX_WORDS ?= 100
include packaging/runtime-versions.env

# Fixers rewrite the same files; never run targets in parallel.
.NOTPARALLEL:

.PHONY: build tests deb deb-arm64 test-guest deps-check deps-latest vulncheck release-notes apt-repo clean

# PLUGIN_SRC=DIR builds the plugin from a local checkout, as debian/rules does.
build:
	mkdir -p build
	go run github.com/caddyserver/xcaddy/cmd/xcaddy@$(XCADDY_VERSION) build $(CADDY_VERSION) --output $(CADDY_BIN) --with $(if $(PLUGIN_SRC),github.com/tarasglek/caddy-reverse-bin=$(abspath $(PLUGIN_SRC)),$(CADDY_REVERSE_BIN_PLUGIN)) --replace golang.org/x/net=golang.org/x/net@$(CADDY_XNET_VERSION)
	$(CADDY_BIN) list-modules | grep -x http.reverse_proxy.upstreams.reverse-bin

CADDY_ENV = DOMAIN_SUFFIX=example.com OPS_EMAIL=a@example.com REVERSE_BIN_PORT=1 REVERSE_BIN_HOST=127.0.0.1 \
	LOGS_BASIC_AUTH_HASH='$$2a$$14$$aKXDMgh.YAD2GQl1xl9vy.qFY3zqGqqQqfU.DUHW9tfF8q/5ZDaeK'

# Static checks: shell scripts, and the packaged Caddyfiles provisioned by
# the built Caddy (the access log redirected to a writable path).
tests: build
	# SC1007: CDPATH= cd is intended; SC1090/1091: sourced files are generated or relative.
	shellcheck -S warning -e SC1007,SC1090,SC1091 scripts/*.sh debian/preinst debian/postinst debian/postrm packaging/debian/logs-app/setup.sh
	rm -rf build/config && cp -r packaging/debian build/config
	sed -i 's|/var/lib/reverse-bin/apps/logs/caddy-logs|$(CURDIR)/build|' build/config/apps.caddy
	for f in Caddyfile.acme Caddyfile.http-only logs-app/Caddyfile; do \
		$(CADDY_ENV) $(CADDY_BIN) validate --adapter caddyfile --config build/config/$$f || exit 1; \
	done
	# Again with one sites.d drop-in per mode. In ACME mode the site gets its own
	# managed certificate, never an on-demand one gated by the ask endpoint.
	mkdir -p build/config/sites.d
	printf 'other.example.org {\n\treverse_proxy 127.0.0.1:8123\n}\n' > build/config/sites.d/x.caddy
	$(CADDY_ENV) $(CADDY_BIN) validate --adapter caddyfile --config build/config/Caddyfile.acme
	$(CADDY_ENV) $(CADDY_BIN) adapt --adapter caddyfile --config build/config/Caddyfile.acme | jq -e \
		'[.apps.tls.automation.policies[] | select(.subjects // [] | index("other.example.org"))] | length == 1 and (.[0].on_demand | not)'
	printf 'http://other.example.org {\n\tbind unix//run/reverse-bin/http.sock|0666\n\treverse_proxy 127.0.0.1:8123\n}\n' > build/config/sites.d/x.caddy
	$(CADDY_ENV) $(CADDY_BIN) validate --adapter caddyfile --config build/config/Caddyfile.http-only

deb:
	dpkg-buildpackage -us -uc -b

# The arm64 package, cross-built (crossbuild-essential-arm64,
# libncurses-dev:arm64) for test-guest.
deb-arm64:
	dpkg-buildpackage -aarm64 -us -uc -b

# Runs integration-deb.sh on the arm64 package in unkernel (Linux 7.3,
# Landlock ABI 11, as wasm on Node >= 24.20), where the host kernel is older
# or the host must not be touched, e.g. CI. Build deb-arm64 first.
UNKERNEL_VERSION = 0.3.0-261211-8c60aa6
DEB_ARM64 = ../reverse-bin_$(shell dpkg-parsechangelog -S Version)_arm64.deb
test-guest:
	rm -rf .guest && mkdir -p .guest/work
	cp $(DEB_ARM64) .guest/work/pkg.deb
	cp scripts/integration-deb.sh .guest/work/it.sh
	cp scripts/check-resocket-uproot.sh .guest/work/
	cp ci/guest-integration.mjs .guest/
	cd .guest && npm install --no-save --ignore-scripts --no-audit --no-fund unkernel@$(UNKERNEL_VERSION)
	timeout 30m node .guest/guest-integration.mjs .guest/work

# deps-latest rewrites files; deps-check fails when it did. Run it locally
# and commit the result.
deps-latest:
	./scripts/update-runtime-versions.sh
	$(PINACT) run -u

deps-check: deps-latest
	@if [ -n "$$(git status --porcelain)" ]; then git status --short; git diff; \
	echo "error: fixers changed files; commit them" >&2; exit 1; fi

# Run after make deb. Scans the Go binary we build.
vulncheck:
	./scripts/vulncheck-binaries.sh reverse-bin-caddy

# Usage: make release-notes TAG=vX.Y.Z
release-notes:
	@test -n "$(TAG)" || { echo "usage: make release-notes TAG=vX.Y.Z" >&2; exit 1; }
	@f=release-notes/$(TAG).md; [ -s "$$f" ] || { echo "error: $$f missing" >&2; exit 1; }; \
	n=$$(wc -w < "$$f"); [ "$$n" -le $(NOTES_MAX_WORDS) ] || { \
	echo "error: $$f: $$n words > $(NOTES_MAX_WORDS). Rewrite caveman: fragments, no filler. Keep what changed, breaking, GO/CVE IDs." >&2; exit 1; }

# Builds site/, the GitHub Pages apt repository, from the packages in dist/.
apt-repo:
	rm -rf site
	./scripts/build-apt-repo.sh site dist/*.deb

clean:
	rm -rf build site .guest debian/.debhelper debian/reverse-bin debian/reverse-bin-dbgsym debian/debhelper-build-stamp debian/files
	rm -f debian/*.debhelper debian/*.debhelper.log debian/*.substvars
