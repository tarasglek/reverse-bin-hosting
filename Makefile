CADDY_BIN ?= ./build/reverse-bin-caddy
RUNTIME_CACHE_DIR ?= $(or $(XDG_CACHE_HOME),$(HOME)/.cache)/reverse-bin-hosting/runtimes
export RUNTIME_CACHE_DIR
PINACT ?= go run github.com/suzuki-shunsuke/pinact/v5/cmd/pinact@latest
NOTES_MAX_WORDS ?= 100
include packaging/runtime-versions.env

# Fixers rewrite the same files; never run targets in parallel.
.NOTPARALLEL:

.PHONY: build tests check-runtime-versions deb deps-check deps-latest vulncheck release-notes apt-repo sync-sops-recipients fetch-runtimes update-runtime-versions clean

# PLUGIN_SRC=DIR builds the plugin from a local checkout, as debian/rules does.
build:
	mkdir -p build
	xcaddy build --output $(CADDY_BIN) --with $(if $(PLUGIN_SRC),github.com/tarasglek/caddy-reverse-bin=$(abspath $(PLUGIN_SRC)),$(CADDY_REVERSE_BIN_PLUGIN))
	$(CADDY_BIN) list-modules | grep -x http.reverse_proxy.upstreams.reverse-bin

# Static checks: shell scripts, and the packaged Caddyfiles provisioned by
# the built Caddy (the access log redirected to a writable path).
tests: build
	# SC1007: CDPATH= cd is intended; SC1090/1091: sourced files are generated or relative.
	shellcheck -S warning -e SC1007,SC1090,SC1091 scripts/*.sh debian/postinst debian/postrm packaging/debian/logs-app/setup.sh
	rm -rf build/config && cp -r packaging/debian build/config
	sed -i 's|/var/lib/reverse-bin/apps/logs/caddy-logs|$(CURDIR)/build|' build/config/apps.caddy
	for f in Caddyfile.acme Caddyfile.http-only logs-app/Caddyfile; do \
		DOMAIN_SUFFIX=example.com OPS_EMAIL=a@example.com REVERSE_BIN_PORT=1 REVERSE_BIN_HOST=127.0.0.1 \
		LOGS_BASIC_AUTH_HASH='$$2a$$14$$aKXDMgh.YAD2GQl1xl9vy.qFY3zqGqqQqfU.DUHW9tfF8q/5ZDaeK' \
		$(CADDY_BIN) validate --adapter caddyfile --config build/config/$$f || exit 1; \
	done

deb: fetch-runtimes
	dpkg-buildpackage -us -uc -b

# deps-latest rewrites files; deps-check fails when it did. Run it locally
# and commit the result.
deps-latest: update-runtime-versions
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

sync-sops-recipients:
	./scripts/sync-sops-recipients.sh

fetch-runtimes:
	./scripts/fetch-runtimes.sh

update-runtime-versions:
	./scripts/update-runtime-versions.sh

check-runtime-versions:
	./scripts/update-runtime-versions.sh --check build

clean:
	rm -rf build site debian/.debhelper debian/reverse-bin debian/debhelper-build-stamp debian/files
	rm -f debian/*.debhelper debian/*.debhelper.log debian/*.substvars
