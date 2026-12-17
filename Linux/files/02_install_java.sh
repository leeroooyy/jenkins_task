#!/bin/bash
set -euo pipefail

WORK=/tmp/jenkins-build
GH_API="https://api.github.com/repos/jenkinsci/jenkins/releases?per_page=100"
mkdir -p "$WORK"

curl -fsSL --retry 5 -H "Accept: application/vnd.github+json" "$GH_API" -o "$WORK/releases.json"
JENKINS_TAG="$(jq -r '
  [ .[] | select(.draft == false and .prerelease == false)
        | select(.tag_name | test("^jenkins-[0-9]+\\.[0-9]+\\.[0-9]+$")) ]
  | sort_by(.tag_name | sub("^jenkins-"; "") | split(".") | map(tonumber))
  | last | .tag_name' "$WORK/releases.json")"
if [ -z "$JENKINS_TAG" ] || [ "$JENKINS_TAG" = "null" ]; then
  echo "Stable Jenkins release not found on GitHub"
  exit 1
fi
JENKINS_VERSION="${JENKINS_TAG#jenkins-}"
echo "Latest stable (LTS) Jenkins: $JENKINS_VERSION"

ASSET='.[] | select(.tag_name == $t) | .assets[] | select(.name == "jenkins.war")'
WAR_URL="$(jq -r --arg t "$JENKINS_TAG" "first($ASSET) | .browser_download_url" "$WORK/releases.json" 2>/dev/null || true)"
WAR_SHA="$(jq -r --arg t "$JENKINS_TAG" "first($ASSET) | .digest // empty" "$WORK/releases.json" 2>/dev/null || true)"
WAR_SHA="${WAR_SHA#sha256:}"
if [ -z "$WAR_URL" ] || [ "$WAR_URL" = "null" ]; then
  WAR_URL="https://get.jenkins.io/war-stable/${JENKINS_VERSION}/jenkins.war"
  WAR_SHA="$(curl -fsSL --retry 5 "${WAR_URL}.sha256" 2>/dev/null | awk '{print $1}' || true)"
fi
echo "Downloading $WAR_URL"
curl -fsSL --retry 5 "$WAR_URL" -o "$WORK/jenkins.war"
if [ -n "$WAR_SHA" ]; then
  echo "$WAR_SHA  $WORK/jenkins.war" | sha256sum -c -
else
  echo "WARNING: SHA256 for jenkins.war is not published, checksum skipped"
fi

rm -rf "$WORK/war"
mkdir -p "$WORK/war"
unzip -q "$WORK/jenkins.war" -d "$WORK/war"
grep -E '^(Jenkins-Version|Implementation-Version|Build-Jdk-Spec):' "$WORK/war/META-INF/MANIFEST.MF" || true

CORE_JAR="$(find "$WORK/war/WEB-INF/lib" -maxdepth 1 -name 'jenkins-core-*.jar' | sort | tail -n 1)"
[ -n "$CORE_JAR" ] || { echo "jenkins-core jar not found in war"; exit 1; }
rm -rf "$WORK/core"
mkdir -p "$WORK/core"
unzip -q -o "$CORE_JAR" 'jenkins/model/Jenkins.class' -d "$WORK/core"
read -r B1 B2 < <(od -An -j6 -N2 -tu1 "$WORK/core/jenkins/model/Jenkins.class")
CLASS_MAJOR=$(( B1 * 256 + B2 ))
JAVA_MAJOR=$(( CLASS_MAJOR - 44 ))
echo "jenkins-core: $(basename "$CORE_JAR"), class file major $CLASS_MAJOR -> requires Java $JAVA_MAJOR"
if [ "$JAVA_MAJOR" -lt 11 ] || [ "$JAVA_MAJOR" -gt 40 ]; then
  echo "Unexpected Java version: $JAVA_MAJOR"
  exit 1
fi

ADOPTIUM_URL="https://api.adoptium.net/v3/assets/latest/${JAVA_MAJOR}/hotspot?architecture=x64&image_type=jdk&os=linux&vendor=eclipse"
curl -fsSL --retry 5 "$ADOPTIUM_URL" -o "$WORK/jdk.json"
JDK_RELEASE="$(jq -r '.[0].release_name' "$WORK/jdk.json")"
JDK_LINK="$(jq -r '.[0].binary.package.link' "$WORK/jdk.json")"
JDK_SHA256="$(jq -r '.[0].binary.package.checksum' "$WORK/jdk.json")"
if [ -z "$JDK_LINK" ] || [ "$JDK_LINK" = "null" ]; then
  echo "Temurin JDK $JAVA_MAJOR for Linux x64 not found"
  exit 1
fi
echo "Temurin release: $JDK_RELEASE"

curl -fsSL --retry 5 "$JDK_LINK" -o "$WORK/jdk.tar.gz"
echo "$JDK_SHA256  $WORK/jdk.tar.gz" | sha256sum -c -

JAVA_DIR="/opt/java/temurin-${JAVA_MAJOR}"
rm -rf "$JAVA_DIR"
mkdir -p "$JAVA_DIR"
tar -xzf "$WORK/jdk.tar.gz" -C "$JAVA_DIR" --strip-components=1
ln -sfn "$JAVA_DIR" /opt/java/current
ln -sf /opt/java/current/bin/java /usr/local/bin/java
cat > /etc/profile.d/java.sh <<'PROFILE'
export JAVA_HOME=/opt/java/current
export PATH="$JAVA_HOME/bin:$PATH"
PROFILE
/opt/java/current/bin/java -version

cat > "$WORK/build.env" <<ENV
JENKINS_VERSION=$JENKINS_VERSION
JAVA_MAJOR=$JAVA_MAJOR
JDK_RELEASE=$JDK_RELEASE
ENV
