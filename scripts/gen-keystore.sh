#!/usr/bin/env bash
# One-time local helper: create a self-signed release keystore for this fork and
# write the matching credentials to the git-ignored .app-keys/ directory.
# Nothing here is committed. Never commit .app-keys/.
set -euo pipefail
KEYTOOL="${KEYTOOL:-/c/Program Files/Eclipse Adoptium/jdk-21.0.11.10-hotspot/bin/keytool}"
DIR=".app-keys"
mkdir -p "$DIR"
umask 077
if [ ! -f "$DIR/credentials.txt" ]; then
  python - "$DIR/credentials.txt" <<'PY'
import secrets,string,sys
alpha=string.ascii_letters+string.digits
pw=''.join(secrets.choice(alpha) for _ in range(28))
open(sys.argv[1],'w',newline='\n').write("ANDROID_KEY_ALIAS=freebie-radar-release\nANDROID_KEYSTORE_PASSWORD=%s\nANDROID_KEY_PASSWORD=%s\n"%(pw,pw))
PY
fi
set -a; . "$DIR/credentials.txt"; set +a
if [ ! -f "$DIR/freebie-radar-release.jks" ]; then
  "$KEYTOOL" -genkeypair -v -keystore "$DIR/freebie-radar-release.jks" -storetype JKS \
    -alias "$ANDROID_KEY_ALIAS" -keyalg RSA -keysize 2048 -validity 10950 \
    -storepass:env ANDROID_KEYSTORE_PASSWORD -keypass:env ANDROID_KEY_PASSWORD \
    -dname "CN=FreebieRadarRelease, OU=App, O=FreebieRadar, L=Nowhere, ST=Nowhere, C=US"
fi
ls -l "$DIR"
