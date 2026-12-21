#!/bin/bash
set -e

# The dashboard is NOT started here. Since the s6-overlay switch the image
# ships its own supervised dashboard service (docker/s6-rc.d/dashboard),
# gated on HERMES_DASHBOARD and bound via HERMES_DASHBOARD_HOST/_PORT.
# Running it from CMD as well would just fight it for the port.
#
# Note it needs an auth provider: since the June 2026 hardening the gate
# engages on every non-loopback bind and --insecure / HERMES_DASHBOARD_INSECURE
# are accepted but ignored. Set HERMES_DASHBOARD_BASIC_AUTH_USERNAME plus
# _PASSWORD (bundled dashboard_auth/basic plugin) or the dashboard fails closed
# and takes the container down with it.

# Plugins live on the /opt/data volume, not in the image, so they cannot be
# updated at build time. Bring them up to date on every boot, BEFORE the
# gateway starts, so a fresh deploy never runs stale plugins until the
# gateway's own 24h auto-update (plugins.auto_apply) fires. This also re-runs
# the shared-venv sync and writes a receipt to
# /opt/data/logs/update_receipts/ (check with `hermes pm status`).
# Never fatal: a failing update (network, caution-verdict scan, uv error)
# must not keep the agent down. Opt out with HERMES_PLUGINS_UPDATE_ON_BOOT=0.
if [ "${HERMES_PLUGINS_UPDATE_ON_BOOT:-1}" != "0" ]; then
    echo "[start] plugins: checking for updates"
    timeout "${HERMES_PLUGINS_UPDATE_TIMEOUT:-300}" hermes plugins check-updates \
        || echo "[start] plugins: check-updates failed (exit $?), continuing"
    # --yes is required without a terminal. No --force: a plugin whose
    # security scan returns a caution verdict is skipped, not installed.
    timeout "${HERMES_PLUGINS_UPDATE_TIMEOUT:-300}" hermes plugins update --yes \
        || echo "[start] plugins: update failed (exit $?), continuing with installed versions"
fi

# Honcho memory provider. Since Honcho left Hermes core it is a catalog plugin
# that lives on the volume, so a fresh volume (or a redeploy onto one that
# never had it) would silently fall back to built-in memory only. When
# HONCHO_API_KEY is set, make sure the plugin is installed and selected as
# memory.provider BEFORE the gateway starts. Idempotent: an existing install is
# left alone (the update step above keeps it current). The endpoint comes from
# the HONCHO_BASE_URL Railway variable (self-hosted honcho-api, port 8000);
# workspace and AI peer default to "hermes". Optional overrides go in
# /opt/data/honcho.json (hosts.hermes.*), which wins over the env.
# Never fatal. Opt out with HERMES_HONCHO_SETUP=0 (e.g. to switch providers).
if [ -n "${HONCHO_API_KEY:-}" ] && [ "${HERMES_HONCHO_SETUP:-1}" != "0" ]; then
    if [ ! -d "${HERMES_HOME:-/opt/data}/plugins/honcho" ]; then
        echo "[start] honcho: installing memory provider plugin"
        # --yes-deps: no terminal to answer the dependency consent prompt.
        timeout "${HERMES_PLUGINS_UPDATE_TIMEOUT:-300}" hermes plugins install honcho --yes-deps --enable \
            || echo "[start] honcho: plugin install failed (exit $?), continuing with built-in memory"
    fi
    if [ -d "${HERMES_HOME:-/opt/data}/plugins/honcho" ]; then
        echo "[start] honcho: selecting as memory provider"
        hermes config set memory.provider honcho \
            || echo "[start] honcho: could not set memory.provider (exit $?), continuing"
    fi
fi

# Honcho keys: honcho-api enforces auth, so each client needs its own JWT.
# Railway holds them (HONCHO_API_KEY for Hermes core, HONCHO_CLAUDE_API_KEY
# for the Claude Code plugin); copy them into the volume's config files before
# the gateway and agents read them. Never fatal, never prints keys.
if [ "${HERMES_HONCHO_KEY_SYNC:-1}" != "0" ]; then
    /opt/hermes-railway/honcho-key-sync hermes \
        || echo "[start] honcho: key sync failed (exit $?), continuing"
fi

# Establish the default gateway profile's durable "running" intent. This only
# does real work on the first boot of a fresh volume: cont-init's profile
# reconciler auto-starts profiles whose last desired_state was "running", but a
# never-started profile is only registered, so without this the gateway would
# stay down forever. Returns immediately - the gateway runs under s6.
hermes gateway run

# CMD is /init's main program: when it exits the whole supervision tree comes
# down. Nothing left to do in the foreground, so just stay alive.
exec sleep infinity
