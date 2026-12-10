
#!/bin/bash
# MSM Unify Leadership - Kubernetes Production Deployment

set -euo pipefail

IMAGE_REF="${1:-}"
COMMIT_SHA="${2:-unknown}"

NAMESPACE="msm-website"
DEPLOYMENT="website-leadership"
CONTAINER="website-leadership"
STATE_DIR="/opt/website-leadership/state"
STATE_FILE="${STATE_DIR}/deploy-state.env"

if [[ ! "$IMAGE_REF" =~ ^ghcr\.io/msquaremedia/msm-unify-leadership@sha256:[a-f0-9]{64}$ ]]; then
    echo "ERROR: Invalid image reference"
    exit 1
fi

export KUBECONFIG=/home/azureuser/.kube/config

if [ ! -r "$KUBECONFIG" ]; then
    export KUBECONFIG=/etc/kubernetes/admin.conf
fi

k() {
    /usr/bin/kubectl \
        --context=kubernetes-admin@kubernetes \
        -n "$NAMESPACE" "$@"
}

echo "===== LEADERSHIP KUBERNETES DEPLOYMENT ====="

k get deployment "$DEPLOYMENT" >/dev/null
k get service "$DEPLOYMENT" >/dev/null
k get hpa "$DEPLOYMENT" >/dev/null
k get ingress "$DEPLOYMENT" >/dev/null
k get secret ghcr-secret >/dev/null

mkdir -p "$STATE_DIR"
chmod 700 "$STATE_DIR"

exec 9>"${STATE_DIR}/deploy.lock"
flock -w 300 9

PREVIOUS_IMAGE=$(k get deployment "$DEPLOYMENT" \
    -o jsonpath='{.spec.template.spec.containers[?(@.name=="website-leadership")].image}')

test -n "$PREVIOUS_IMAGE"

echo "Previous image: $PREVIOUS_IMAGE"
echo "New image: $IMAGE_REF"

rollback() {
    trap - ERR
    set +e

    echo "Deployment failed. Restoring previous image."

    if k set image deployment/"$DEPLOYMENT" \
        "$CONTAINER=$PREVIOUS_IMAGE" &&
       k rollout status deployment/"$DEPLOYMENT" \
        --timeout=300s; then
        echo "Rollback successful"
    else
        echo "ERROR: Rollback failed"
    fi

    exit 1
}

trap rollback ERR

echo "===== STARTING ROLLING UPDATE ====="

k set image deployment/"$DEPLOYMENT" \
    "$CONTAINER=$IMAGE_REF"

k rollout status deployment/"$DEPLOYMENT" \
    --timeout=300s

echo "===== RESOLVING SERVICE ====="

SVC_IP=$(k get service "$DEPLOYMENT" \
    -o jsonpath='{.spec.clusterIP}')

test -n "$SVC_IP"

echo "Service IP: ${SVC_IP}"

echo "===== INTERNAL HEALTH CHECK ====="

HEALTHY=false

for ATTEMPT in $(seq 1 10); do

    echo "Health check attempt ${ATTEMPT}/10"

    if RESPONSE=$(curl --noproxy '*' \
        -fsS \
        --connect-timeout 3 \
        --max-time 5 \
        "http://${SVC_IP}/api/health"); then

        if printf '%s' "$RESPONSE" | python3 -c \
            'import json,sys; d=json.load(sys.stdin); sys.exit(0 if d.get("status") == "ok" and d.get("app") == "msm-unify-leadership-careers" else 1)'; then

            echo "Internal health check passed."
            HEALTHY=true
            break

        fi
    fi

    if [ "$ATTEMPT" -lt 10 ]; then
        sleep 3
    fi

done

if [ "$HEALTHY" != "true" ]; then
    echo "ERROR: Internal health check failed after 10 attempts."

    k get endpointslices \
        -l kubernetes.io/service-name=website-leadership || true

    rollback
fi

echo "===== LEADERSHIP WEBSITE CHECK ====="

WEBSITE_HEALTHY=false

for ATTEMPT in $(seq 1 10); do

    HTTP_CODE=$(curl --noproxy '*' \
        -sS \
        --connect-timeout 3 \
        --max-time 5 \
        -H "Host: www.msmunify.com" \
        -o /dev/null \
        -w '%{http_code}' \
        "http://${SVC_IP}/hirethenextleadership/" || true)

    echo "Website attempt ${ATTEMPT}/10: HTTP ${HTTP_CODE}"

    if [ "$HTTP_CODE" = "200" ]; then
        WEBSITE_HEALTHY=true
        break
    fi

    if [ "$ATTEMPT" -lt 10 ]; then
        sleep 3
    fi

done

if [ "$WEBSITE_HEALTHY" != "true" ]; then
    echo "ERROR: Leadership website health check failed."
    rollback
fi

echo "===== DEPLOYMENT STATUS ====="

k get deployment "$DEPLOYMENT"

k get pods \
    -l app.kubernetes.io/name=website-leadership \
    -o wide

k get hpa "$DEPLOYMENT"

cat > "$STATE_FILE" <<EOF
PREVIOUS_IMAGE_DIGEST="${PREVIOUS_IMAGE}"
CURRENT_IMAGE_DIGEST="${IMAGE_REF}"
DEPLOYED_COMMIT_SHA="${COMMIT_SHA}"
TIMESTAMP_UTC="$(date -u +'%Y-%m-%dT%H:%M:%SZ')"
ROLLOUT_STATUS="SUCCESS"
EOF

chmod 600 "$STATE_FILE"

trap - ERR

echo "===== LEADERSHIP DEPLOYMENT SUCCESSFUL ====="
