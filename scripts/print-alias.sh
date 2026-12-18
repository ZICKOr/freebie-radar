#!/usr/bin/env bash
set -euo pipefail
KEYTOOL="/c/Program Files/Eclipse Adoptium/jdk-21.0.11.10-hotspot/bin/keytool"
set -a; . .app-keys/credentials.txt; set +a
"$KEYTOOL" -list -keystore .app-keys/freebie-radar-release.jks -storepass:env ANDROID_KEYSTORE_PASSWORD
