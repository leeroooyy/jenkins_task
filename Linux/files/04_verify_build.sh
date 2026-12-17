#!/bin/bash
set -euo pipefail

WORK=/tmp/jenkins-build
TEST_HOME="$WORK/home"
. "$WORK/build.env"

/opt/java/current/bin/java -version

rm -rf "$TEST_HOME"
install -d -o jenkins -g jenkins -m 0750 "$TEST_HOME"
runuser -u jenkins -- env JENKINS_HOME="$TEST_HOME" /opt/java/current/bin/java -Djava.awt.headless=true \
  -jar /opt/jenkins/jenkins.war --httpPort=8080 >"$WORK/verify.out" 2>&1 &
JENKINS_PID=$!

READY=no
for i in $(seq 1 60); do
  sleep 5
  if grep -q 'Jenkins is fully up and running' "$WORK/verify.out"; then READY=yes; break; fi
  kill -0 "$JENKINS_PID" 2>/dev/null || { echo "Jenkins process exited"; break; }
  echo "Waiting for Jenkins... ($i/60)"
done
if [ "$READY" != yes ]; then
  grep -E 'SEVERE|Caused' "$WORK/verify.out" | head -n 20 || true
  tail -n 30 "$WORK/verify.out"
  echo "Jenkins did not start"
  exit 1
fi

[ -n "$(ss -Hltn 'sport = :8080')" ]
HTTP_CODE="$(curl -s -D "$WORK/headers.txt" -o /dev/null -w '%{http_code}' http://127.0.0.1:8080/login)"
X_JENKINS="$(awk -F': ' 'tolower($1) == "x-jenkins" { gsub("\r", "", $2); print $2 }' "$WORK/headers.txt")"
echo "HTTP $HTTP_CODE, X-Jenkins: $X_JENKINS"
[ "$HTTP_CODE" = "200" ]
[ "$X_JENKINS" = "$JENKINS_VERSION" ]
test -s "$TEST_HOME/secrets/initialAdminPassword"
echo "initialAdminPassword generated ($(wc -c < "$TEST_HOME/secrets/initialAdminPassword") bytes)"

pkill -TERM -u jenkins -f jenkins.war || true
for _ in $(seq 1 60); do
  pgrep -u jenkins -f jenkins.war >/dev/null || break
  sleep 1
done
rm -rf "$TEST_HOME"
[ ! -e /var/lib/jenkins/secrets ]

echo "BUILD_SUMMARY jenkins=$JENKINS_VERSION java=$JDK_RELEASE"
