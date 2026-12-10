#!/bin/bash
# MSM Unify Leadership - Azure Run Command Payload

set -euo pipefail

OUTPUT_SCRIPT="${1:-/tmp/invoke_leadership_deploy.sh}"
APP_NAME="website-leadership"
DEPLOY_SCRIPT="scripts/deploy-leadership-k8s.sh"

BUNDLE_TAR=$(mktemp)

trap 'rm -f "${BUNDLE_TAR}"' EXIT

tar -czf "${BUNDLE_TAR}" "${DEPLOY_SCRIPT}"

BUNDLE_B64=$(base64 -w0 "${BUNDLE_TAR}")

cat <<EOF > "${OUTPUT_SCRIPT}"
#!/bin/bash

set -euo pipefail

IMAGE_REF="\$1"
COMMIT_SHA="\$2"

if [[ ! "\${COMMIT_SHA}" =~ ^[a-f0-9]{40}$ ]]; then
    echo "Invalid commit SHA."
    exit 1
fi

APP_NAME="${APP_NAME}"

RELEASE_ROOT="/opt/msm/releases/\${APP_NAME}/\${COMMIT_SHA}"

echo "Synchronizing release: \${RELEASE_ROOT}"

sudo install -d -m 0755 "\${RELEASE_ROOT}"

base64 -d <<'EOF_BUNDLE' | sudo tar -xzf - -C "\${RELEASE_ROOT}"
${BUNDLE_B64}
EOF_BUNDLE

echo "Executing Leadership deployment..."

sudo chmod +x "\${RELEASE_ROOT}/${DEPLOY_SCRIPT}"

sudo /bin/bash "\${RELEASE_ROOT}/${DEPLOY_SCRIPT}" \
    "\${IMAGE_REF}" "\${COMMIT_SHA}"

echo "K8S_DEPLOY_SUCCESS_MARKER"
EOF

chmod +x "${OUTPUT_SCRIPT}"

echo "Remote deployment payload generated:"
echo "${OUTPUT_SCRIPT}"
