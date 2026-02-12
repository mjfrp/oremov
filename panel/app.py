import os, secrets, subprocess
from fastapi import FastAPI, HTTPException, Header
from pydantic import BaseModel

app = FastAPI(title="oremov API")

ADMIN_USER = os.getenv("ADMIN_USER", "admin")
ADMIN_PASS = os.getenv("ADMIN_PASS", "change-me")
OVPN_EASYRSA = "/etc/openvpn/server/easy-rsa"
TOKENS = set()

def sh(cmd, cwd=None):
    p = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True)
    if p.returncode != 0:
        raise HTTPException(400, p.stderr.strip())
    return p.stdout

def auth(token: str | None):
    if not token or token not in TOKENS:
        raise HTTPException(401, "Unauthorized")

class Login(BaseModel):
    username: str
    password: str

class CN(BaseModel):
    cn: str

@app.get("/health")
def health():
    return {"ok": True}

@app.post("/login")
def login(req: Login):
    if req.username != ADMIN_USER or req.password != ADMIN_PASS:
        raise HTTPException(401, "Bad credentials")
    t = secrets.token_urlsafe(32)
    TOKENS.add(t)
    return {"token": t}

@app.post("/openvpn/users")
def ovpn_create(req: CN, x_token: str | None = Header(default=None)):
    auth(x_token)
    cn = req.cn.strip()
    if not cn:
        raise HTTPException(400, "bad cn")
    sh(["./easyrsa", "--batch", "build-client-full", cn, "nopass"], cwd=OVPN_EASYRSA)
    return {"ok": True, "cn": cn}

@app.post("/openvpn/users/{cn}/revoke")
def ovpn_revoke(cn: str, x_token: str | None = Header(default=None)):
    auth(x_token)
    sh(["./easyrsa", "--batch", "revoke", cn], cwd=OVPN_EASYRSA)
    sh(["./easyrsa", "--batch", "gen-crl"], cwd=OVPN_EASYRSA)
    sh(["bash", "-lc", "cp pki/crl.pem /etc/openvpn/server/pki/crl.pem"], cwd=OVPN_EASYRSA)
    return {"ok": True, "cn": cn}

@app.post("/anyconnect/users")
def ac_create(req: CN, x_token: str | None = Header(default=None)):
    auth(x_token)
    user = req.cn.strip()
    if not user:
        raise HTTPException(400, "bad user")
    pw = secrets.token_urlsafe(10)
    sh(["bash", "-lc", f"printf '%s\n%s\n' '{pw}' '{pw}' | ocpasswd -c /etc/ocserv/ocpasswd {user}"])
    return {"ok": True, "user": user, "password": pw}

