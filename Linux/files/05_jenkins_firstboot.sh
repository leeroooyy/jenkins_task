#!/bin/bash
set -euo pipefail

CREDS_DIR=/root/Jenkins_creds
CREDS="$CREDS_DIR/credentials.txt"
JENKINS_HOME=/var/lib/jenkins
if [ -f "$CREDS" ]; then
  exit 0
fi
install -d -m 0700 "$CREDS_DIR"

systemctl enable --now jenkins

for _ in $(seq 1 60); do
  [ -s "$JENKINS_HOME/secrets/initialAdminPassword" ] && break
  sleep 5
done
if [ ! -s "$JENKINS_HOME/secrets/initialAdminPassword" ]; then
  journalctl -u jenkins -n 50 --no-pager || true
  echo "Jenkins initialAdminPassword not found"
  exit 1
fi
ADMIN_PASS="$(tr -d '\r\n' < "$JENKINS_HOME/secrets/initialAdminPassword")"

IMDS_TOKEN="$(curl -sf -m 5 -X PUT http://169.254.169.254/latest/api/token -H 'X-aws-ec2-metadata-token-ttl-seconds: 60' || true)"
PUBLIC_IP="$(curl -sf -m 5 -H "X-aws-ec2-metadata-token: $IMDS_TOKEN" http://169.254.169.254/latest/meta-data/public-ipv4 || true)"
[[ "$PUBLIC_IP" =~ ^[0-9]+(\.[0-9]+){3}$ ]] || PUBLIC_IP=""

umask 077
{
  echo "# Jenkins — креди цієї ВМ (згенеровані Jenkins при першому запуску)"
  echo "JENKINS_URL=http://${PUBLIC_IP:-<public-ip>}:8080/"
  echo "ADMIN_USER=admin"
  echo "INITIAL_ADMIN_PASSWORD=${ADMIN_PASS}"
  cat /opt/jenkins/VERSION
} > "$CREDS"
chmod 600 "$CREDS"
ls -la "$CREDS_DIR"
