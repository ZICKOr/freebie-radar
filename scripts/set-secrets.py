import base64, json, os, subprocess, sys, urllib.request
import nacl.public, nacl.encoding, nacl.utils

TOKEN = os.environ["GH_TOKEN"]
OWNER_REPO = "ZICKOr/freebie-radar"
KEYS = ["ANDROID_KEYSTORE_BASE64", "ANDROID_KEYSTORE_PASSWORD", "ANDROID_KEY_ALIAS", "ANDROID_KEY_PASSWORD"]

def api(method, path, body=None):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request("https://api.github.com" + path, data=data, method=method,
        headers={"Authorization": "token " + TOKEN, "Accept": "application/vnd.github+json",
                 "X-GitHub-Api-Version": "2022-11-28", "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req) as r:
            raw = r.read().decode()
            return r.status, (json.loads(raw) if raw else {})
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode()[:400]

st, pk = api("GET", f"/repos/{OWNER_REPO}/actions/secrets/public-key")
print("public-key status", st, "key_id", pk.get("key_id"))
pub = nacl.encoding.Base64Encoder.decode(pk["key"])

creds = {}
for line in open(".app-keys/credentials.txt", encoding="utf-8"):
    i = line.find("=")
    if i > 0:
        creds[line[:i].strip()] = line[i+1:].strip()

jks = open(".app-keys/freebie-radar-release.jks", "rb").read()
values = {
    "ANDROID_KEYSTORE_BASE64": base64.b64encode(jks).decode(),
    "ANDROID_KEYSTORE_PASSWORD": creds["ANDROID_KEYSTORE_PASSWORD"],
    "ANDROID_KEY_ALIAS": creds["ANDROID_KEY_ALIAS"],
    "ANDROID_KEY_PASSWORD": creds["ANDROID_KEY_PASSWORD"],
}
box = nacl.public.SealedBox(nacl.public.PublicKey(pub))
for name in KEYS:
    sealed = box.encrypt(values[name].encode())
    st, _ = api("PUT", f"/repos/{OWNER_REPO}/actions/secrets/{name}", {"encrypted_value": base64.b64encode(sealed).decode(), "key_id": pk["key_id"]})
    print(name, "->", st, "(201 created / 204 updated)")
