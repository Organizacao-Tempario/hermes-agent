# Base image pinned by digest (tag kept for readability); Renovate opens a PR
# when upstream `latest` moves, so Hermes upgrades are reviewed and CI-tested
# instead of arriving silently on any rebuild. Roll back = previous digest.
FROM nousresearch/hermes-agent:latest@sha256:ef0650d523ee1b5ab32c779acabc446d9936869a9932591553688a62bcf0c42f

# --- Agent toolbox ----------------------------------------------------------
# jq, shellcheck, psql, redis-cli, sqlite3 (apt) + yq, hadolint, gitleaks,
# trivy, uv, railway, mongodump, mongorestore, mongosh (pinned,
# checksum-verified releases). See the script.
COPY docker/install-tools.sh /tmp/install-tools.sh
RUN sh /tmp/install-tools.sh /usr/local/bin && rm /tmp/install-tools.sh

# --- GitHub CLI -----------------------------------------------------------
# Pinned + checksum-verified. Auth state lives on the volume
# (/opt/data/.config/gh), so `gh auth login` as hermes survives redeploys.
# Installed to /opt/hermes-railway/bin, which comes after the volume's
# ~/.local/bin on the daemon's PATH so the GitHub App gh wrapper there wins.
ARG TARGETARCH
# renovate: datasource=github-releases depName=cli/cli extractVersion=^v(?<version>.*)$
ARG GH_VERSION=2.106.0
# DL4006: an empty grep result makes `sha256sum -c` fail anyway. DL3003: the
# cd is scoped to a subshell.
# hadolint ignore=DL3003,DL4006
RUN set -eu; \
    arch="${TARGETARCH:-$(dpkg --print-architecture)}"; \
    base="https://github.com/cli/cli/releases/download/v${GH_VERSION}"; \
    pkg="gh_${GH_VERSION}_linux_${arch}.tar.gz"; \
    tmp="$(mktemp -d)"; \
    mkdir -p /opt/hermes-railway/bin; \
    curl -fsSL -o "$tmp/$pkg" "$base/$pkg"; \
    curl -fsSL -o "$tmp/checksums.txt" "$base/gh_${GH_VERSION}_checksums.txt"; \
    (cd "$tmp" && grep " ${pkg}\$" checksums.txt | sha256sum -c -); \
    tar -xzf "$tmp/$pkg" -C "$tmp"; \
    install -m 0755 -o root -g root "$tmp/gh_${GH_VERSION}_linux_${arch}/bin/gh" /opt/hermes-railway/bin/gh; \
    rm -rf "$tmp"; \
    /opt/hermes-railway/bin/gh --version

# --- OpenAI Codex CLI -------------------------------------------------------
# Baked into the image (npm, pinned; Renovate opens a PR per release) under
# /opt/hermes-railway, whose bin/ the daemon puts first on PATH, so the
# Multica daemon registers a Codex runtime on every server built from this
# repo. Login state (codex login) lives on the volume in ~/.codex.
# renovate: datasource=npm depName=@openai/codex
ARG CODEX_VERSION=0.172.0
RUN npm install -g --prefix /opt/hermes-railway --no-fund --no-audit "@openai/codex@${CODEX_VERSION}" \
 && npm cache clean --force \
 && /opt/hermes-railway/bin/codex --version

# --- MongoDB MCP server ----------------------------------------------------
# Baked into the image (npm, pinned; Renovate opens a PR per release) so the
# Claude Code MCP server "mongodb" starts instantly and never depends on an
# npx cache on the volume. bin/mongodb-mcp is the launcher Claude Code runs:
# it loads the Atlas service account from ~/.config/mongodb-mcp/env on the
# volume (never baked in) and defaults to read-only. update-agent-clis
# registers it as a user-scope MCP server.
# renovate: datasource=npm depName=mongodb-mcp-server
ARG MONGODB_MCP_VERSION=3.4.0
COPY bin/mongodb-mcp /opt/hermes-railway/bin/mongodb-mcp
RUN npm install -g --prefix /opt/hermes-railway --no-fund --no-audit "mongodb-mcp-server@${MONGODB_MCP_VERSION}" \
 && npm cache clean --force \
 && chmod 0755 /opt/hermes-railway/bin/mongodb-mcp \
 && /opt/hermes-railway/bin/mongodb-mcp-server --version

# --- Multica daemon + agent CLIs -----------------------------------------
# multica and claude are NOT baked in: on every start the multica-daemon s6
# service installs/upgrades both to their latest releases in the hermes
# user's ~/.local/bin on the /opt/data volume (bin/update-agent-clis), and
# both then self-update while running (see s6-rc.d/multica-daemon/run).
COPY bin/update-agent-clis /opt/hermes-railway/update-agent-clis
COPY bin/honcho-key-sync /opt/hermes-railway/honcho-key-sync
COPY s6-rc.d/multica-daemon /etc/s6-overlay/s6-rc.d/multica-daemon
RUN chmod 0755 /opt/hermes-railway/update-agent-clis \
               /opt/hermes-railway/honcho-key-sync \
               /etc/s6-overlay/s6-rc.d/multica-daemon/run \
               /etc/s6-overlay/s6-rc.d/multica-daemon/finish \
 && touch /etc/s6-overlay/s6-rc.d/user/contents.d/multica-daemon

# --- Railway entrypoint ---------------------------------------------------
COPY start.sh /opt/hermes/railway-start.sh
RUN chmod +x /opt/hermes/railway-start.sh

CMD ["/opt/hermes/railway-start.sh"]
