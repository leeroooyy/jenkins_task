#!/bin/bash
set -euo pipefail

WORK=/tmp/jenkins-build
. "$WORK/build.env"

if ! id jenkins >/dev/null 2>&1; then
  useradd --system --user-group --home-dir /var/lib/jenkins --shell /bin/bash jenkins
fi
install -d -o root    -g root    -m 0755 /opt/jenkins
install -d -o jenkins -g jenkins -m 0750 /var/lib/jenkins
install -o root -g root -m 0644 "$WORK/jenkins.war" /opt/jenkins/jenkins.war

cat > /opt/jenkins/VERSION <<VER
JENKINS_VERSION=$JENKINS_VERSION
JAVA_VERSION=$JDK_RELEASE
VER

cat > /etc/systemd/system/jenkins.service <<'UNIT'
[Unit]
Description=Jenkins (LTS)
After=network-online.target
Wants=network-online.target

[Service]
User=jenkins
Group=jenkins
Environment=JENKINS_HOME=/var/lib/jenkins
WorkingDirectory=/var/lib/jenkins
ExecStart=/opt/java/current/bin/java -Djava.awt.headless=true -jar /opt/jenkins/jenkins.war --httpPort=8080
# Jenkins коректно завершується по SIGTERM (код 143)
SuccessExitStatus=143
Restart=on-failure
RestartSec=10
TimeoutStartSec=300

[Install]
WantedBy=multi-user.target
UNIT

systemctl daemon-reload
systemctl disable jenkins.service 2>/dev/null || true

if command -v firewall-cmd >/dev/null && systemctl is-active --quiet firewalld; then
  firewall-cmd --permanent --add-port=8080/tcp
  firewall-cmd --reload
fi
if command -v ufw >/dev/null && [[ "$(ufw status)" == *"Status: active"* ]]; then
  ufw allow 8080/tcp
fi
ls -la /opt/jenkins /var/lib/jenkins
