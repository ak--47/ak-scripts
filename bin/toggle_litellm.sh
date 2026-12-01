#!/bin/bash
# desc: Reach the private LiteLLM gateway through an IAP SSH tunnel
# usage: toggle_litellm [-h|--help] [on|off|status]
# deps: gcloud
#
#   toggle_litellm          Toggle: on if the tunnel is down, off if it is up
#   toggle_litellm on       Create/start the bastion VM + IAP firewall rule, open the tunnel
#   toggle_litellm off      Close the tunnel, delete the VM and the firewall rule
#   toggle_litellm status   Show VM, firewall rule, and tunnel state

# How it works:
# - The LiteLLM gateway has a private address that only resolves inside one VPC.
#   A small VM with NO public IP sits in that VPC.
# - One firewall rule lets only Google's IAP range (35.235.240.0/20) reach the VM on tcp:22.
#   Nothing is exposed to the public internet.
# - A background ssh (via gcloud --tunnel-through-iap) forwards localhost:4000 to the gateway.
#   The ssh control socket lets "off" close it cleanly.
#
# Config:
# - All project, network, and gateway values plus your personal LiteLLM key are read from
#   config/toggle_litellm.env (gitignored). Nothing environment-specific lives in this file.
#   Copy config/toggle_litellm.env.example to config/toggle_litellm.env and fill it in.
#
# Then point clients at http://localhost:4000 with your LiteLLM key.

CONFIG_FILE="$(cd "$(dirname "${BASH_SOURCE[0]}")/../config" && pwd)/toggle_litellm.env"
IAP_RANGE="35.235.240.0/20"   # Google's published IAP source range, not environment-specific
LOCAL_PORT="${LITELLM_LOCAL_PORT:-4000}"
CTL_SOCKET="$HOME/.ssh/litellm-tunnel.sock"

# Loads infra values and the key from CONFIG_FILE. Fails if any required value is missing.
_load_config() {
    if [[ ! -f "$CONFIG_FILE" ]]; then
        echo "❌ Missing $CONFIG_FILE" >&2
        echo "   Copy config/toggle_litellm.env.example to config/toggle_litellm.env and fill it in." >&2
        return 1
    fi
    chmod 600 "$CONFIG_FILE" 2>/dev/null
    # shellcheck disable=SC1090
    source "$CONFIG_FILE"
    local v missing=""
    for v in PROJECT ZONE VM NETWORK SUBNET TAG FW_RULE REMOTE; do
        [[ -n "${!v}" ]] || missing="$missing $v"
    done
    if [[ -n "$missing" ]]; then
        echo "❌ Missing in $CONFIG_FILE:$missing" >&2
        return 1
    fi
}

_load_key() {
    if [[ -z "$LITELLM_API_KEY" ]]; then
        echo "❌ LITELLM_API_KEY not set in $CONFIG_FILE" >&2
        return 1
    fi
}

# Prints the HTTP code of an authenticated GET /v1/models through the tunnel.
_models_check() {
    curl -s -o /dev/null -m 15 -w '%{http_code}' \
        -H "Authorization: Bearer $LITELLM_API_KEY" "http://localhost:$LOCAL_PORT/v1/models"
}

_vm_status() {
    gcloud compute instances describe "$VM" --project "$PROJECT" --zone "$ZONE" \
        --format="value(status)" 2>/dev/null
}

_fw_exists() {
    gcloud compute firewall-rules describe "$FW_RULE" --project "$PROJECT" \
        --format="value(name)" >/dev/null 2>&1
}

_tunnel_up() {
    [[ -S "$CTL_SOCKET" ]] && ssh -S "$CTL_SOCKET" -O check "$VM" >/dev/null 2>&1
}

_health() {
    curl -s -o /dev/null -m 5 -w '%{http_code}' "http://localhost:$LOCAL_PORT/health/liveliness"
}

_status() {
    local vm fw tunnel
    vm=$(_vm_status); vm=${vm:-absent}
    if _fw_exists; then fw="present"; else fw="absent"; fi
    if _tunnel_up; then
        tunnel="up (localhost:$LOCAL_PORT, health $(_health)"
        if _load_key >/dev/null; then tunnel="$tunnel, models $(_models_check))"; else tunnel="$tunnel, no key)"; fi
    else
        tunnel="down"
    fi
    echo "VM $VM:            $vm"
    echo "Firewall $FW_RULE: $fw"
    echo "Tunnel:                     $tunnel"
}

_on() {
    _load_key || return 1

    if _tunnel_up; then
        echo "✅ Tunnel already up on localhost:$LOCAL_PORT"
        return 0
    fi

    if lsof -nP -iTCP:"$LOCAL_PORT" -sTCP:LISTEN >/dev/null 2>&1; then
        echo "❌ Port $LOCAL_PORT is already in use:"
        lsof -nP -iTCP:"$LOCAL_PORT" -sTCP:LISTEN
        echo "   Free it, or run with LITELLM_LOCAL_PORT=4400 toggle_litellm on"
        return 1
    fi

    if ! _fw_exists; then
        echo "🔧 Creating firewall rule $FW_RULE (IAP range $IAP_RANGE -> tcp:22, tag $TAG)..."
        gcloud compute firewall-rules create "$FW_RULE" \
            --project "$PROJECT" --network "$NETWORK" \
            --direction INGRESS --priority 900 \
            --source-ranges "$IAP_RANGE" --allow tcp:22 \
            --target-tags "$TAG" --quiet || return 1
    fi

    local vm
    vm=$(_vm_status)
    if [[ -z "$vm" ]]; then
        echo "🔧 Creating VM $VM (e2-micro, no public IP)..."
        gcloud compute instances create "$VM" \
            --project "$PROJECT" --zone "$ZONE" \
            --machine-type e2-micro \
            --network "$NETWORK" --subnet "$SUBNET" \
            --no-address --tags "$TAG" \
            --image-family debian-12 --image-project debian-cloud --quiet || return 1
    elif [[ "$vm" != "RUNNING" ]]; then
        echo "🔧 Starting VM $VM (was $vm)..."
        gcloud compute instances start "$VM" --project "$PROJECT" --zone "$ZONE" --quiet || return 1
    fi

    # sshd needs a little while after boot; retry until the tunnel comes up.
    echo "🔌 Opening tunnel localhost:$LOCAL_PORT -> $REMOTE ..."
    mkdir -p "$(dirname "$CTL_SOCKET")"
    local attempt
    for attempt in $(seq 1 12); do
        if gcloud compute ssh "$VM" --project "$PROJECT" --zone "$ZONE" \
                --tunnel-through-iap --quiet -- \
                -f -N -M -S "$CTL_SOCKET" \
                -o ExitOnForwardFailure=yes \
                -o ServerAliveInterval=15 -o ServerAliveCountMax=3 \
                -L "$LOCAL_PORT:$REMOTE" 2>/tmp/toggle_litellm.err; then
            break
        fi
        echo "   ssh not ready yet (attempt $attempt/12), retrying in 10s..."
        sleep 10
    done

    if ! _tunnel_up; then
        echo "❌ Tunnel failed. Last ssh error:"
        cat /tmp/toggle_litellm.err
        return 1
    fi

    local code
    code=$(_health)
    if [[ "$code" != "200" ]]; then
        echo "⚠️  Tunnel is up but LiteLLM health returned $code"
        return 1
    fi

    code=$(_models_check)
    if [[ "$code" != "200" ]]; then
        echo "⚠️  Tunnel is up but GET /v1/models with your key returned $code"
        return 1
    fi

    echo "✅ LiteLLM reachable at http://localhost:$LOCAL_PORT (health 200, key accepted)"
    echo "   Set your client base URL to http://localhost:$LOCAL_PORT and use your LiteLLM key."
}

_off() {
    if _tunnel_up; then
        echo "🔌 Closing tunnel..."
        ssh -S "$CTL_SOCKET" -O exit "$VM" 2>/dev/null
    fi
    rm -f "$CTL_SOCKET"

    if [[ -n "$(_vm_status)" ]]; then
        echo "🗑️  Deleting VM $VM..."
        gcloud compute instances delete "$VM" --project "$PROJECT" --zone "$ZONE" --quiet || return 1
    fi

    if _fw_exists; then
        echo "🗑️  Deleting firewall rule $FW_RULE..."
        gcloud compute firewall-rules delete "$FW_RULE" --project "$PROJECT" --quiet || return 1
    fi

    echo "✅ LiteLLM proxy off. VM and firewall rule removed."
}

toggle_litellm() {
    case "$1" in
        -h|--help) ;;
        *) _load_config || return 1 ;;
    esac
    case "$1" in
        -h|--help)
            echo "Usage: toggle_litellm [on|off|status]"
            echo ""
            echo "No argument: on if the tunnel is down, off if it is up."
            echo "  on       Create/start bastion VM + IAP firewall rule, open tunnel on localhost:$LOCAL_PORT"
            echo "  off      Close tunnel, delete VM and firewall rule"
            echo "  status   Show current state only"
            ;;
        status) _status ;;
        on)     _on ;;
        off)    _off ;;
        "")
            if _tunnel_up; then _off; else _on; fi
            ;;
        *)
            echo "❌ Unknown mode: $1" >&2
            echo "Usage: toggle_litellm [on|off|status]" >&2
            return 2
            ;;
    esac
}

# Export function
export -f toggle_litellm

# Run directly if executed
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    toggle_litellm "$@"
fi
